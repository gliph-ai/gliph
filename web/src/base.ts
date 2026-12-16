/** Where this page's team lives under its host: "/ops" for a team of an org at
 *  acme.gliph.sh/ops, "" for a team that owns its whole host. The shard says
 *  so with a cookie scoped to the team's path (server/shard.go), so a page
 *  outside the team never reads it. */
export const pageBase: string = (() => {
  const m = /(?:^|;\s*)gliph_base=(\/[a-z0-9-]{1,40})(?:;|$)/.exec(typeof document === "undefined" ? "" : document.cookie);
  return m?.[1] ?? "";
})();

/** The server this page was served by: its origin, plus the team's path. */
export const pageServer = (): string =>
  location.protocol === "http:" || location.protocol === "https:" ? location.origin + pageBase : "";
