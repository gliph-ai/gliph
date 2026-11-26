// Error reporting (server/errors.go). The server hands out its DSN; with none
// (dev, a self-host without one) the SDK is never even loaded.
//
// The DSN comes from the build's pinned server, not from whichever server the
// user is on: a crash in this client is a bug for the people who ship it. An
// unpinned build (a self-hoster's own) finds no DSN and reports nothing.
//
// Nothing that can hold a secret leaves the device: console and click breadcrumbs
// can hold decrypted or personal text, and a query string can hold an invite code.
import { clientVersion, pinnedServer } from "./client";

// ponytail: any, so one helper serves the SDK's several URL field types.
const noQuery = (u: any) => (typeof u === "string" ? u.split("?")[0] : u);

// Awaited before the client boots, so a failed core load is reported, but it
// never holds boot up for more than two seconds.
let ready: Promise<void> | undefined;
let sdk: typeof import("@sentry/browser") | undefined;
export const initErrors = (): Promise<void> =>
  Promise.race([(ready ??= start()), new Promise<void>((r) => setTimeout(r, 2000))]);

/** Report an error that may have happened before the SDK finished starting.
 *  Best effort: the caller waits ten seconds at most. */
export async function reportError(e: unknown): Promise<void> {
  void ready?.then(() => sdk?.captureException(e));
  await Promise.race([ready, new Promise<void>((r) => setTimeout(r, 10_000))]);
}

async function start(): Promise<void> {
  try {
    const res = await fetch(pinnedServer + "/api/errors/dsn");
    const { dsn, environment } = (await res.json()) as { dsn?: string; environment?: string };
    if (!dsn) return;
    const Sentry = (sdk = await import("@sentry/browser"));
    Sentry.init({
      dsn,
      release: "gliph@" + clientVersion,
      environment: environment || "production",
      integrations: [Sentry.browserTracingIntegration()],
      tracesSampleRate: 0.1,
      // Pushleft takes transactions and drops streamed spans (SDK 11's default).
      traceLifecycle: "static",
      dataCollection: { urlQueryParams: false },
      beforeBreadcrumb: (b) => {
        // ui.* carries element attributes, and a title can hold a member's away message.
        if (b.category === "console" || b.category?.startsWith("ui.")) return null;
        if (b.data) for (const k of ["url", "from", "to"]) b.data[k] = noQuery(b.data[k]);
        return b;
      },
      beforeSend: (e) => {
        if (e.request) e.request.url = noQuery(e.request.url);
        return e;
      },
      beforeSendTransaction: (e) => {
        if (e.request) e.request.url = noQuery(e.request.url);
        for (const s of e.spans ?? []) {
          s.description = noQuery(s.description);
          if (s.data) for (const k of ["url", "http.url"]) s.data[k] = noQuery(s.data[k]);
          if (s.data) delete s.data["http.query"];
        }
        return e;
      },
    });
  } catch {
    // An older server, or offline: no reporting, and nothing else changes.
  }
}
