import { ask } from "../ask.ts";

/** Asked when a teammate saved a board first. True keeps this person's version;
 *  null when they closed the question without an answer. */
export const keepMine = (board: string): Promise<boolean | null> => ask(
  `Someone else changed the board "${board}"`,
  "You both edited it at the same time. Keep yours and replace theirs, or take theirs and lose your last change.",
  "keep mine", "take theirs",
);
