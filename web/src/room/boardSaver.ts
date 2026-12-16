/** The report when a save is not tried again. */
export const GAVE_UP = "could not save the board";

/** Saves one whiteboard. Edits wait a moment so typing is one request; closing
 *  the board, leaving the room and leaving the page save what is waiting. */
export class BoardSaver {
  private unsaved: unknown;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private tries = 0;
  // One request at a time, so an older save never lands after a newer one.
  private sending: Promise<void> | null = null;
  // Open to change: a room opened again takes over the saver of the last one,
  // so there is never a second one retrying older work.
  get: () => Promise<unknown>;
  put: (data: unknown) => Promise<unknown>;
  report: (problem: string | null) => void;
  private delay: number;
  private retryMs: number;

  /** report(null) means saved; otherwise it is what to tell the person. */
  constructor(
    get: () => Promise<unknown>, put: (data: unknown) => Promise<unknown>, delay: number,
    report: (problem: string | null) => void, retryMs = 5000,
  ) {
    this.get = get;
    this.put = put;
    this.delay = delay;
    this.report = report;
    this.retryMs = retryMs;
  }

  /** The stored board. Throws when it cannot be read: the caller must not let
   *  anyone edit then, or the edit would replace the team's board. */
  async load(): Promise<unknown> {
    await this.flush();
    return this.unsaved !== undefined ? this.unsaved : this.get();
  }

  push(data: unknown) {
    this.unsaved = data;
    this.tries = 0;
    this.wait(this.delay);
  }

  flush(): Promise<void> {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    // With nothing under way the request goes out now, in this very call: the
    // page or the session may be gone a moment later.
    // ponytail: an edit made while another save is under way waits for it, and
    // is lost if the whole page closes in that moment. Sending both at once
    // could store the older one last; board revisions would lift this.
    const p = (this.sending ? this.sending.then(() => this.send()) : this.send())
      .finally(() => { if (this.sending === p) this.sending = null; });
    return (this.sending = p);
  }

  /** Nothing left to save. */
  get idle() { return this.unsaved === undefined; }

  private wait(ms: number) {
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.flush(), ms);
  }

  private async send() {
    const data = this.unsaved;
    if (data === undefined) return;
    try {
      await this.put(data);
      this.tries = 0;
      if (this.unsaved !== data) return; // edited meanwhile: its own save follows
      this.unsaved = undefined;
      this.report(null);
    } catch (err) {
      if (this.timer) return; // a newer edit is about to try anyway
      // ponytail: last writer wins, so a late retry could undo a teammate's
      // work; stop after half a minute. Board revisions would lift that.
      if (++this.tries > 6 || / 4\d\d$/.test(String(err))) return this.report(GAVE_UP);
      this.report("not saved yet, trying again");
      this.wait(this.retryMs);
    }
  }
}
