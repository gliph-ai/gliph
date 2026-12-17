/** The room's HTTP: boards and voice notes of one channel. Both rooms use it,
 *  the one in the browser (room.ts) and the game (game.ts). */

import type { RoomCtx } from "../client.ts";
import type { Stored } from "./boardSaver";

export type VoiceNote = {
  id: string;
  room: string;
  duration_ms: number;
  created_at: string;
  author_id: string;
  author_name: string;
  audio_url: string;
};

export const fmtAge = (iso: string) => {
  const mins = Math.floor((Date.now() - new Date(iso).getTime()) / 60000);
  if (mins < 1) return "now";
  if (mins < 60) return `${mins}m`;
  const hours = Math.floor(mins / 60);
  if (hours < 24) return `${hours}h`;
  return `${Math.floor(hours / 24)}d`;
};

export function roomApi(ctx: RoomCtx, channel: string) {
  const call = (path: string, opts: RequestInit = {}) =>
    fetch(ctx.api(path), { ...opts, headers: { Authorization: `Bearer ${ctx.token()}`, ...(opts.headers ?? {}) } });
  const ok = async (path: string, opts?: RequestInit) => {
    const res = await call(path, opts);
    if (!res.ok) throw new Error(`room api ${res.status}`);
    return res;
  };
  const board = (kind: string) => `/api/room/board?channel=${encodeURIComponent(channel)}&kind=${encodeURIComponent(kind)}`;
  return {
    board: async (kind: string): Promise<Stored> => (await (await ok(board(kind))).json()).board,
    async saveBoard(kind: string, data: unknown, rev: number): Promise<{ rev: number } | { theirs: Stored }> {
      const body = JSON.stringify({ data, rev });
      const res = await call(board(kind), {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body,
        // Outlives the page when it closes; browsers refuse that above 64 KB.
        keepalive: new TextEncoder().encode(body).length < 60_000,
      });
      if (!res.ok && res.status !== 409) throw new Error(`room api ${res.status}`);
      const b: Stored = (await res.json()).board;
      return res.ok ? { rev: b.rev } : { theirs: b };
    },
    notes: async (room: string): Promise<VoiceNote[]> =>
      (await (await ok(`/api/room/notes?channel=${encodeURIComponent(channel)}&room=${encodeURIComponent(room)}`)).json())?.voice_notes ?? [],
    async postNote(room: string, clip: { blob: Blob; durationMs: number; filename: string }): Promise<VoiceNote | undefined> {
      const form = new FormData();
      form.set("channel", channel);
      form.set("room", room);
      form.set("duration_ms", String(Math.round(clip.durationMs)));
      form.set("file", clip.blob, clip.filename);
      return (await (await ok("/api/room/notes", { method: "POST", body: form })).json())?.voice_note;
    },
    audio: async (id: string) => (await ok(`/api/room/notes/${encodeURIComponent(id)}/audio`)).blob(),
    deleteNote: (id: string) => ok(`/api/room/notes/${encodeURIComponent(id)}`, { method: "DELETE" }),
  };
}
