//  A person, standing in the room.
//
//  A volume holds their voxel character (Voxels.swift). You move them by the
//  volume's own bar, as you move any window, and walk around them: they turn
//  to face the side you are on. What they last said to you shows beside them;
//  tap it, or them, and the DM opens right there. The full history is one
//  button further, in a chat window.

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
    @FocusState private var typing: Bool

    private var here: Bool { store.servers.active == ref.host }
    private var member: Member? { here ? store.people.first { $0.user_id == ref.userId } : nil }
    /// Their name now: a person who was renamed keeps their place in the room.
    private var nick: String { member?.nick ?? ref.nick }
    private var dm: Channel? { here ? store.dm(with: nick) : nil }
    private var dim: Bool { ref.kind != "agent" && !(member?.online ?? false) }

    var body: some View {
        let unread = dm?.unread ?? 0
        RealityView { content in
            let body = VoxelModel.of(store, seed: ref.userId, kind: ref.kind).entity(height: 0.3)
            body.name = "person"
            // The volume's origin is its centre; they stand on its floor.
            body.position = [0, -0.19, 0]
            body.components.set(InputTargetComponent())
            body.components.set(CollisionComponent(shapes: [.generateBox(size: [0.2, 0.3, 0.14]).offsetBy(translation: [0, 0.15, 0])]))
            body.components.set(HoverEffectComponent())
            content.add(body)
        } update: { content in
            guard let body = content.entities.first(where: { $0.name == "person" }) else { return }
            body.orientation = facing
            body.components.set(OpacityComponent(opacity: dim ? 0.45 : 1))
        }
        .gesture(TapGesture().targetedToAnyEntity().onEnded { _ in open.toggle() })
        // Walk round them and they turn to the side you are on.
        .onVolumeViewpointChange { _, new in
            let q = new.squareAzimuth.orientation.quaternion
            facing = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
        }
        .ornament(attachmentAnchor: .scene(.bottomFront), contentAlignment: .top) { tag(unread) }
        // Up and to the right of their head, growing away from them, the
        // way a speech bubble does: never over the face.
        .ornament(visibility: open || unread > 0 ? .visible : .hidden,
                  attachmentAnchor: .scene(.topTrailingFront), contentAlignment: .bottomLeading) {
            if open { talk } else { bubble }
        }
    }

    /// Who this is, in words: a dimmed figure across the room says little.
    /// It is also the button: a tap on a voxel is not something VoiceOver or
    /// a keyboard can do.
    private func tag(_ unread: Int64) -> some View {
        Button { open.toggle() } label: {
            HStack(spacing: 10) {
                Text(nick).font(.title3.monospaced().weight(.bold))
                Text(member?.status ?? (here ? "gone" : "another team")).foregroundStyle(.secondary)
                if unread > 0 {
                    Text("[\(unread)]").font(.title3.monospaced().weight(.heavy)).foregroundStyle(t.accent)
                }
            }
            .padding(.horizontal, 8)
        }
        .glassBackgroundEffect()
        .accessibilityLabel("\(nick), \(member?.status ?? "not in this team")\(unread > 0 ? ", \(unread) unread" : "")")
        .accessibilityHint(open ? "Closes the conversation" : "Opens the conversation")
    }

    private var lines: [EventRow] {
        dm.map { store.rows(in: $0.id).filter { $0.kind == "message" || $0.kind == "action" } } ?? []
    }

    /// What they said, waiting. Reading it is opening it.
    private var bubble: some View {
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 4) {
                // Theirs, not the last line in the DM: that one may be yours.
                let said = lines.last { $0.actor == nick }
                Text(said?.kind == "action" ? "* \(nick)" : "<\(nick)>")
                    .font(.body.monospaced().weight(.bold)).foregroundStyle(t.nick(nick))
                Text(said?.readable ?? "").font(.body.monospaced()).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: 320, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .buttonBorderShape(.roundedRectangle(radius: 24))
        .accessibilityHint("Opens the conversation")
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
