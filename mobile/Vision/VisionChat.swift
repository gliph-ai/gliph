//  One channel or DM, in a window of its own.
//
//  The stream is the phone's (StreamView), so a line reads the same on every
//  Gliph there is. The header and the line you type on are in the window, not
//  floating off it: a topic wraps and a draft grows, and an ornament does
//  neither.

import SwiftUI

struct VisionChat: View {
    let ref: ChatRef
    @EnvironmentObject private var store: Store
    @Environment(\.theme) private var t
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var phase
    /// Kept with the window: a relaunch brings the half-written line back.
    @SceneStorage("draft") private var draft = ""
    /// The line this window is answering. Here and not in the core, which
    /// holds one reply for one channel: two windows can each be mid-answer.
    @State private var reply = ""
    @FocusState private var typing: Bool
    /// The channels that have a window, so a question the core asks is shown
    /// by the window it was asked from (Dialogs).
    @MainActor static var open = Set<String>()

    /// nil while another team is on screen: the core holds one team at a time.
    private var channel: Channel? {
        store.servers.active == ref.host ? store.channel(ref.cid) : nil
    }

    var body: some View {
        if let c = channel {
            // ponytail: decoded on every store change, once per open window.
            // Cache per channel sequence if a dozen windows make it show.
            let rows = store.rows(in: c.id)
            VStack(spacing: 0) {
                header(c)
                Divider()
                // The core's notices are the active channel's: the window a
                // command was typed in, and no other.
                StreamView(rows: rows, notices: store.snap.active == c.id ? store.snap.notices : [],
                           system: store.snap.system,
                           online: store.snap.online, solo: store.snap.solo, nearby: false,
                           me: store.snap.user?.id ?? "", channel: c.id,
                           onMention: { bring($0) },
                           onFile: { store.saveFile(id: $0, name: $1) },
                           onReply: { reply = $0; typing = true },
                           onDismissSystem: { store.dismissSystem($0) })
            }
            .safeAreaInset(edge: .bottom) { composer(c, answering: rows.first { $0.id == reply }) }
            .modifier(Dialogs(on: store.snap.active == c.id))
            .onAppear { Self.open.insert(c.id) }
            .onDisappear { Self.open.remove(c.id) }
            // Read is "in front of you": a window in the background, or one
            // of another team, marks nothing.
            .onChange(of: rows.last?.id, initial: true) { _, _ in if phase == .active { store.read(c.id) } }
            .onChange(of: phase) { _, new in if new == .active { store.read(c.id) } }
        } else {
            elsewhere
        }
    }

    private func header(_ c: Channel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(c.is_dm ? c.name : "#\(c.name)").font(.title.monospaced().weight(.bold))
            if !c.is_dm {
                Text("[\(c.members.count)]" + (c.modes.isEmpty ? "" : " [+\(c.modes.replacingOccurrences(of: "+", with: ""))]"))
                    .font(.title3.monospaced()).foregroundStyle(.secondary)
            }
            Text(c.topic).font(.title3).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            if !c.is_dm {
                Menu {
                    ForEach(c.members) { m in
                        Button("\(m.nick) · \(m.status)") {
                            openWindow(id: "person", value: PersonRef(host: ref.host, userId: m.user_id,
                                                                     nick: m.nick, kind: m.kind))
                        }
                    }
                } label: {
                    Label("People here", systemImage: "person.2")
                }
                .labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 14)
    }

    private func composer(_ c: Channel, answering: EventRow?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Slash commands, from the server's own list (the core's palette).
            if typing, draft.hasPrefix("/"), !store.palette.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(store.palette.prefix(8)) { cmd in
                            Button { draft = "/\(cmd.name) " } label: {
                                HStack(spacing: 12) {
                                    Text(cmd.usage.isEmpty ? "/\(cmd.name)" : cmd.usage)
                                        .font(.body.monospaced().weight(.semibold))
                                    Text(cmd.desc).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                // 60pt: what eyes and a pinch can pick out.
                                .frame(minHeight: 60).padding(.horizontal, 14)
                                .contentShape(.hoverEffect, .rect(cornerRadius: 14))
                            }
                            .buttonStyle(.plain).hoverEffect()
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            if let answering {
                HStack(spacing: 12) {
                    Text("replying to <\(answering.actor)> \(answering.readable)").font(.callout.monospaced())
                        .foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Cancel reply", systemImage: "xmark") { reply = "" }.labelStyle(.iconOnly)
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                TextField(c.is_dm ? "Message \(c.name)" : "Message #\(c.name)", text: $draft, axis: .vertical)
                    .font(.title3.monospaced())
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($typing)
                    .onSubmit { send(c) }
                Button("Send", systemImage: "arrow.up") { send(c) }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .tint(t.accent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .onChange(of: draft) { _, new in store.updatePalette(typing ? new : "") }
        // The palette is one list for the whole app: the window you move to
        // asks again for its own line.
        .onChange(of: typing) { _, now in if now { store.updatePalette(draft) } }
    }

    private func send(_ c: Channel) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.submit(text, in: c.id, replyTo: reply)
        draft = ""
        reply = ""
        typing = true
    }

    /// A tap on a nick in the stream: that person comes into the room.
    private func bring(_ nick: String) {
        guard let m = store.people.first(where: { $0.nick == nick }) else { return }
        openWindow(id: "person", value: PersonRef(host: ref.host, userId: m.user_id, nick: m.nick, kind: m.kind))
    }

    private var elsewhere: some View {
        let team = store.servers.list.first { $0.host == ref.host }
        return ContentUnavailableView {
            Label(team.map { $0.name.isEmpty ? $0.shortHost : $0.name } ?? "Another team", systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text(team == nil ? "You are signed out of this window's team." : "This window belongs to another team.")
        } actions: {
            if let team { Button("Switch to \(team.name.isEmpty ? team.shortHost : team.name)") { store.switchTo(team.host) } }
        }
    }
}
