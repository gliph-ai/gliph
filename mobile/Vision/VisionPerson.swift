//  A person, standing in the room.
//
//  A volume holds their voxel character (Voxels.swift). You move them by the
//  volume's own bar, as you move any window, and walk around them: they turn
//  to face the side you are on. What they last said to you shows beside them:
//  a DM, or a channel line that mentions you. Tap a DM and it opens right
//  there, with the full history one button further; tap a mention and its
//  channel opens.

import RealityKit
import SwiftUI

struct VisionPerson: View {
    let ref: PersonRef
    @EnvironmentObject private var store: Store
    @Environment(\.theme) private var t
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
    @State private var open = ProcessInfo.processInfo.environment["GLIPH_DEMO_TALK"] != nil
    #else
    @State private var open = false
    #endif
    @State private var draft = ""
    @State private var facing = simd_quatf(angle: 0, axis: [0, 1, 0])
    /// What was last shown, for when their team is not the one on screen:
    /// the core holds one team at a time, and a person does not vanish from
    /// the room because you looked at another.
    @State private var kept = Shown()
    @FocusState private var typing: Bool

    /// Everything the volume draws, as one value.
    private struct Shown: Equatable {
        var nick = ""
        var look = ""
        var status = ""
        var online = false
        var unread: Int64 = 0
        /// What they last said to you and you have not read: a DM, or a
        /// channel line that mentions you. `channel` is set for the mention.
        var line: EventRow?
        var channel: Channel?
    }

    private var here: Bool { store.servers.active == ref.host }
    private var member: Member? { here ? store.people.first { $0.user_id == ref.userId } : nil }
    /// Their name now: a person who was renamed keeps their place in the room.
    private var nick: String { member?.nick ?? (kept.nick.isEmpty ? ref.nick : kept.nick) }
    private var dm: Channel? { here ? store.dm(with: nick) : nil }

    private var live: Shown {
        var s = Shown(nick: nick, look: member?.look ?? "", status: member?.status ?? "gone",
                      online: member?.online ?? false, unread: dm?.unread ?? 0)
        // Theirs, not the last line in the DM (that one may be yours), and
        // past the read mark: unread also counts files, which are not lines.
        var said: [(Channel?, EventRow)] = []
        if let dm, let row = lines.last(where: { $0.actor == nick && Int64($0.seq) > dm.seq - dm.unread }) {
            said.append((nil, row))
        }
        said += store.snap.channels.filter { !$0.is_dm && $0.unread > 0 }
            .compactMap { c in mention(in: c).map { (c, $0) } }
        // The newest one, whichever it is and whichever channel it is in.
        if let (c, row) = said.max(by: { $0.1.at < $1.1.at }) {
            s.line = row
            s.channel = c
            s.unread = max(s.unread, 1)
        }
        return s
    }
    /// Their newest unread line in a channel that is aimed at you.
    /// ponytail: decodes each unread channel's rows per store change, once per
    /// person in the room. Have the core count mentions per author if a
    /// roomful of people makes it show.
    private func mention(in c: Channel) -> EventRow? {
        // Unread is a span of sequence numbers, not a number of rows: quiet
        // events take numbers and draw nothing.
        store.rows(in: c.id).last { $0.actor == nick && $0.mention && Int64($0.seq) > c.seq - c.unread }
    }

    var body: some View {
        let s = here ? live : kept
        let team = store.servers.list.first { $0.host == ref.host }
        let dim = ref.kind != "agent" && !s.online
        RealityView { content in
            content.add(figure(s.look))
        } update: { content in
            // The look names the entity, so a change of clothes builds them again.
            if let old = content.entities.first, old.name != "person:" + s.look {
                content.remove(old)
                content.add(figure(s.look))
            }
            guard let body = content.entities.first else { return }
            body.orientation = facing
            body.components.set(OpacityComponent(opacity: dim ? 0.45 : 1))
        }
        .gesture(TapGesture().targetedToAnyEntity().onEnded { _ in tap(s) })
        // Walk round them and they turn to the side you are on.
        .onVolumeViewpointChange { _, new in
            let q = new.squareAzimuth.orientation.quaternion
            facing = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
        }
        .ornament(attachmentAnchor: .scene(.bottomFront), contentAlignment: .top) {
            tag(s, team: here ? nil : team.map { $0.name.isEmpty ? $0.shortHost : $0.name } ?? "signed out")
        }
        // Up and to the right of their head, growing away from them, the
        // way a speech bubble does: never over the face.
        .ornament(visibility: (open && here) || s.line != nil ? .visible : .hidden,
                  attachmentAnchor: .scene(.topTrailingFront), contentAlignment: .bottomLeading) {
            if open, here { talk } else { bubble(s) }
        }
        .onChange(of: live, initial: true) { _, now in if here { kept = now } }
    }

    /// A tap on them, their name or their bubble. Another team's person takes
    /// you to their team first; a mention opens the channel it was said in.
    private func tap(_ s: Shown) {
        guard here else { return store.switchTo(ref.host) }
        if let c = s.channel, !open {
            openWindow(id: "chat", value: ChatRef(host: ref.host, cid: c.id))
        } else {
            open.toggle()
        }
    }

    private func figure(_ look: String) -> Entity {
        let body = VoxelModel.of(store, seed: ref.userId, look: look, kind: ref.kind).entity(height: 0.3)
        body.name = "person:" + look
        // The volume's origin is its centre; they stand on its floor.
        body.position = [0, -0.19, 0]
        body.components.set(InputTargetComponent())
        body.components.set(CollisionComponent(shapes: [.generateBox(size: [0.2, 0.3, 0.14]).offsetBy(translation: [0, 0.15, 0])]))
        body.components.set(HoverEffectComponent())
        return body
    }

    /// Who this is, in words: a dimmed figure across the room says little.
    /// It is also the button: a tap on a voxel is not something VoiceOver or
    /// a keyboard can do.
    private func tag(_ s: Shown, team: String?) -> some View {
        Button { tap(s) } label: {
            HStack(spacing: 10) {
                Text(s.nick.isEmpty ? ref.nick : s.nick).font(.title3.monospaced().weight(.bold))
                Text(team.map { "in \($0)" } ?? s.status).foregroundStyle(.secondary)
                if s.unread > 0 {
                    Text("[\(s.unread)]").font(.title3.monospaced().weight(.heavy)).foregroundStyle(t.accent)
                }
            }
            .padding(.horizontal, 8)
        }
        .glassBackgroundEffect()
        .accessibilityLabel("\(nick), \(team.map { "in \($0)" } ?? s.status)\(s.unread > 0 ? ", \(s.unread) unread" : "")")
        .accessibilityHint(!here ? "Switches to their team" : open ? "Closes the conversation"
                           : s.channel == nil ? "Opens the conversation" : "Opens the channel")
    }

    private var lines: [EventRow] {
        dm.map { store.rows(in: $0.id).filter { $0.kind == "message" || $0.kind == "action" } } ?? []
    }

    /// What they said, waiting. Reading it is opening it. A channel mention
    /// says which channel, and opens that.
    private func bubble(_ s: Shown) -> some View {
        Button { tap(s) } label: {
            VStack(alignment: .leading, spacing: 4) {
                (Text(s.channel.map { "#\($0.name) " } ?? "").foregroundColor(.secondary)
                 + Text(s.line?.kind == "action" ? "* \(s.nick)" : "<\(s.nick)>").foregroundColor(t.nick(s.nick)))
                    .font(.body.monospaced().weight(.bold))
                Text(s.line?.readable ?? "").font(.body.monospaced()).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: 320, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .buttonBorderShape(.roundedRectangle(radius: 24))
        .accessibilityHint(s.channel == nil ? "Opens the conversation" : "Opens the channel")
    }

    /// The DM, beside its person: the last few lines and somewhere to answer.
    private var talk: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(nick).font(.title3.monospaced().weight(.bold))
                Spacer()
                if let dm {
                    Button("Open as a window", systemImage: "macwindow") {
                        openWindow(id: "chat", value: ChatRef(host: ref.host, cid: dm.id))
                        open = false
                    }
                    .labelStyle(.iconOnly)
                }
                Button("Close", systemImage: "xmark") { open = false }.labelStyle(.iconOnly)
            }
            ForEach(lines.suffix(6)) { e in
                // The stream's own line: [hh:mm] <nick> said, * nick did.
                (Text("[\(e.at.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))] ").foregroundColor(.secondary)
                 + Text(e.kind == "action" ? "* \(e.actor) " : "<\(e.actor)> ").foregroundColor(t.nick(e.actor)).bold()
                 + Text(e.readable))
                    .font(.body.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                TextField("Message \(nick)", text: $draft, axis: .vertical)
                    .font(.body.monospaced()).lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($typing)
                    .onSubmit(send)
                Button("Send", systemImage: "arrow.up", action: send)
                    .labelStyle(.iconOnly).buttonBorderShape(.circle).tint(t.accent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !here)
            }
        }
        .frame(width: 460)
        .padding(22)
        .glassBackgroundEffect()
        .onAppear { if let dm { store.read(dm.id) } }
        .onChange(of: lines.count) { _, _ in if let dm { store.read(dm.id) } }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, here else { return }
        // No DM yet: /msg opens one and says the line in it.
        if let dm { store.submit(text, in: dm.id) } else { store.submit("/msg \(nick) \(text)") }
        draft = ""
    }
}
