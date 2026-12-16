export const NOT_SAVED = "not saved yet. Your next change tries again";
export const LOST = "could not save your last change";

/** Saves one whiteboard. Edits wait a moment so typing is one request, and
 *  closing the board saves what is waiting.
 *
 *  ponytail: the last writer wins between two people, so a save that failed is
 *  never tried again later on its own: it could undo a teammate's newer work.
 *  Board revisions (docs/plans/room0-godot.md) would lift that. */
export class BoardSaver {
  private unsaved: unknown;
  private timer: ReturnType<typeof setTimeout> | null = null;
  // One request at a time, so an older save never lands after a newer one.
  private sending: Promise<void> | null = null;
  private get: () => Promise<unknown>;
  private put: (data: unknown) => Promise<unknown>;
  private delay: number;
  private report: (problem: string | null) => void;

  /** report(null) means saved; otherwise it is what to tell the person. */
  constructor(
    get: () => Promise<unknown>, put: (data: unknown) => Promise<unknown>,
    delay: number, report: (problem: string | null) => void,
  ) {
    this.get = get;
    this.put = put;
    this.delay = delay;
    this.report = report;
  }

  /** The stored board, after any save still under way. Throws when it cannot
   *  be read: the caller must not let anyone edit then, or the edit would
   *  replace the team's board. */
  async load(): Promise<unknown> {
    await this.flush();
    return this.get();
  }

  push(data: unknown) {
    this.unsaved = data;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.flush(), this.delay);
  }

  flush(): Promise<void> {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    // With nothing under way the request goes out now, in this very call: the
    // page or the session may be gone a moment later.
    const p = (this.sending ? this.sending.then(() => this.send()) : this.send())
      .finally(() => { if (this.sending === p) this.sending = null; });
    return (this.sending = p);
  }

  /** The board closes: one last save, and the person hears if it failed. */
  close() {
    void this.flush().then(() => {
      if (this.unsaved === undefined) return;
      this.unsaved = undefined;
      this.report(LOST);
    });
  }

  private async send() {
    const data = this.unsaved;
    if (data === undefined) return;
    try {
      await this.put(data);
      if (this.unsaved !== data) return; // edited meanwhile: its own save follows
      this.unsaved = undefined;
      this.report(null);
    } catch {
      this.report(NOT_SAVED);
    }
  }
}
