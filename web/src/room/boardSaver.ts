export const NOT_SAVED = "not saved yet. Your next change tries again";
export const LOST = "could not save your last change";

/** A board as the server has it. `rev` counts its saves, 0 for a board nobody saved yet. */
export type Stored = { rev: number; data: unknown };

type Options = {
  get: () => Promise<Stored>;
  /** The saved revision, or the team's board when it has moved on. */
  put: (data: unknown, rev: number) => Promise<{ rev: number } | { theirs: Stored }>;
  delay: number;
  /** null means saved; otherwise it is what to tell the person. */
  report: (problem: string | null) => void;
  /** Someone else saved first: true keeps this person's board, null is no answer. */
  mine: () => Promise<boolean | null>;
  /** They took the team's board: show it. */
  show: (data: unknown) => void;
};

/** Saves one whiteboard. Edits wait a moment so typing is one request, and
 *  closing the board saves what is waiting.
 *
 *  A save names the revision it changes. When a teammate saved in between, the
 *  server refuses it and the person chooses whose board stays. A save that
 *  failed any other way goes again with the next edit, never later by itself. */
export class BoardSaver {
  private rev = 0;
  private loads = 0;
  private unsaved: unknown;
  private timer: ReturnType<typeof setTimeout> | null = null;
  // One request at a time, so an older save never lands after a newer one.
  private sending: Promise<void> | null = null;

  private o: Options;

  constructor(o: Options) { this.o = o; }

  /** The stored board, after any save still under way. Throws when it cannot
   *  be read: the caller must not let anyone edit then, or the edit would
   *  replace the team's board. */
  async load(): Promise<unknown> {
    const n = ++this.loads;
    await this.flush();
    const b = await this.o.get();
    if (n !== this.loads) throw new Error("opened again meanwhile");
    if (!Number.isInteger(b?.rev)) throw new Error("a board without a revision");
    this.rev = b.rev;
    return b.data;
  }

  push(data: unknown) {
    this.unsaved = data;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.flush(), this.o.delay);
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
      this.o.report(LOST);
    });
  }

  private async send(): Promise<void> {
    const data = this.unsaved;
    if (data === undefined) return;
    try {
      const r = await this.o.put(data, this.rev);
      if ("theirs" in r) {
        const mine = await this.o.mine();
        if (mine === null) return this.o.report(NOT_SAVED); // the next edit asks again
        this.rev = r.theirs.rev;
        if (mine) return this.send();
        this.unsaved = undefined;
        this.o.show(r.theirs.data);
        this.o.report(null);
        return;
      }
      this.rev = r.rev;
      if (this.unsaved !== data) return; // edited meanwhile: its own save follows
      this.unsaved = undefined;
      this.o.report(null);
    } catch {
      this.o.report(NOT_SAVED);
    }
  }
}
