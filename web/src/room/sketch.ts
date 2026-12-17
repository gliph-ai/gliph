/** The sketch board: embedded draw.io (diagrams.net). The diagram's XML is the
 *  board, and its autosave events become saves. */

import type { BoardSaver } from "./boardSaver";

const ORIGIN = "https://embed.diagrams.net";
const URL_ = `${ORIGIN}/?embed=1&proto=json&spin=1&ui=min&noSaveBtn=1`;
export const LOAD_FAILED = "could not load the board. Close it and open it again";

/** Puts the editor in `body`. `say` shows a line in the head of the board, or
 *  clears it. Answers how to take it down, and how to show another drawing. */
export function openSketch(body: HTMLElement, saver: () => BoardSaver, say: (t: string | null) => void, exit: () => void) {
  body.innerHTML = `<iframe class="drawFrame" src="${URL_}" title="draw.io sketch board"></iframe>`;
  say("Loading the sketch board…");
  const frame = body.querySelector("iframe")!;
  const xmlOf = (data: unknown) => {
    const xml = (data as { xml?: string } | undefined)?.xml ?? "";
    if (typeof xml !== "string") throw new Error("not a drawing");
    return xml;
  };
  const first = saver().load().then(xmlOf);
  first.catch(() => { if (frame.isConnected) { frame.remove(); say(LOAD_FAILED); } });
  const post = (m: object) => frame.contentWindow?.postMessage(JSON.stringify(m), ORIGIN);
  const show = (xml: string) => post({ action: "load", autosave: 1, xml });
  const save = (xml: unknown) => { if (typeof xml === "string") saver().push({ xml }); };
  const onMsg = (e: MessageEvent) => {
    if (e.origin !== ORIGIN || e.source !== frame.contentWindow || typeof e.data !== "string") return;
    let msg;
    try { msg = JSON.parse(e.data); } catch { return; }
    if (msg.event === "init") {
      first.then((xml) => {
        if (!frame.isConnected) return; // closed while it loaded
        show(xml);
        say(null);
      }, () => { /* said above, and the editor is gone */ });
    } else if (msg.event === "autosave") save(msg.xml);
    else if (msg.event === "save") { save(msg.xml); post({ action: "status", modified: false }); }
    else if (msg.event === "exit") exit();
  };
  window.addEventListener("message", onMsg);
  return {
    show: (data: unknown) => show(xmlOf(data)),
    close: () => {
      window.removeEventListener("message", onMsg);
      saver().close();
    },
  };
}
