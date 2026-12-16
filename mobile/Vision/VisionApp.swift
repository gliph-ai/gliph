//  Gliph for Apple Vision Pro.
//
//  The same store and the same core as the iPhone app, laid out for a room
//  instead of a screen: the channel list is one window, every channel and DM
//  opens in a window of its own, and a person you bring into the room stands
//  there as a small voxel character you can walk around.
//
//  What stays from the phone is the stream itself (StreamView): monospace,
//  [hh:mm], <nick>, *** joins. What changes is everything around it, which is
//  the system's: glass, a tab bar for teams, window bars to move things by.

import SwiftUI

/// A chat window: one channel or DM of one team.
struct ChatRef: Codable, Hashable {
    var host: String
    var cid: String
}

/// A person standing in the room.
struct PersonRef: Codable, Hashable {
    var host: String
    var userId: String
    var nick: String
    var kind: String
}

@main
struct GliphVisionApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Gliph", id: "channels") {
            VisionRoot().modifier(Shared(store: store, delegate: delegate, main: true))
        }
        .defaultSize(width: 480, height: 780)

        WindowGroup(id: "chat", for: ChatRef.self) { $ref in
            if let ref { VisionChat(ref: ref).modifier(Shared(store: store, delegate: delegate)) }
        }
        .defaultSize(width: 900, height: 700)
        .defaultLaunchBehavior(.suppressed)
        // Beside the channel list when it is open; where the system likes otherwise.
        .defaultWindowPlacement { _, context in
            beside(context, .trailing)
        }

        WindowGroup(id: "person", for: PersonRef.self) { $ref in
            if let ref { VisionPerson(ref: ref).modifier(Shared(store: store, delegate: delegate)) }
        }
        .windowStyle(.volumetric)
        .defaultSize(width: 0.24, height: 0.4, depth: 0.24, in: .meters)
        .defaultLaunchBehavior(.suppressed)
        // People on the other side of the list from the chats, so a person
        // you bring in does not land on top of what you were reading.
        .defaultWindowPlacement { _, context in
            beside(context, .leading)
        }
    }

    /// Next to the channel list when it is open; where the system likes
    /// otherwise. Only where a window first appears: after that it is yours.
    private func beside(_ context: WindowPlacementContext, _ side: HorizontalEdge) -> WindowPlacement {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GLIPH_DEMO_FRONT"] != nil { return WindowPlacement(.none) }
        #endif
        // Outwards from the list: the next chat goes beyond the last chat, the
        // next person beyond the last person, so nothing lands on its twin.
        let own = side == .leading ? "person" : "chat"
        guard let by = context.windows.last(where: { $0.id == own })
                ?? context.windows.first(where: { $0.id == "channels" }) else { return WindowPlacement(.none) }
        return WindowPlacement(side == .leading ? .leading(by) : .trailing(by))
    }
}

/// What every window needs: the store, the colours that read on glass, and
/// the connection's life cycle. Any window may be the first one back after a
/// relaunch, and any may be the last one open, so none of them owns it.
private struct Shared: ViewModifier {
    @ObservedObject var store: Store
    let delegate: AppDelegate
    var main = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openWindow) private var openWindow
    @State private var id = UUID()
    private static var started = false
    /// The windows that are not in the background.
    private static var live = Set<UUID>()

    func body(content: Content) -> some View {
        content
            .modifier(Dialogs(on: main ? !VisionChat.open.contains(store.snap.active) : nil))
            .environmentObject(store)
            // Glass is dark more often than not, and the creme theme's ink
            // disappears on it. Midnight's colours hold on both.
            .environment(\.theme, .glass)
            .task {
                guard !Self.started else { return }
                Self.started = true
                delegate.store = store
                // Several channels are on screen at once, so no single one is
                // "being looked at": each window marks its own (Store.read).
                store.foreground = false
                #if DEBUG
                await Demo.signIn(store)
                #endif
                if store.signedIn {
                    store.connect()
                    await Push.register(store)
                }
                #if DEBUG
                await Demo.open(store, openWindow)
                #endif
            }
            .onChange(of: phase, initial: true) { _, new in
                let was = Self.live.isEmpty
                if new == .background { Self.live.remove(id) } else { Self.live.insert(id) }
                guard store.signedIn, was != Self.live.isEmpty else { return }
                if Self.live.isEmpty { store.sleep() } else { store.wake() }
            }
            .onDisappear {
                Self.live.remove(id)
                if Self.live.isEmpty, store.signedIn { store.sleep() }
            }
            // A notification tap: the conversation gets its window.
            .onChange(of: store.notified) { _, _ in
                guard let cid = store.notified else { return }
                store.notified = nil
                openWindow(id: "chat", value: ChatRef(host: store.servers.active, cid: cid))
            }
    }
}

extension Theme {
    /// Midnight's colours for names and marks, and the system's own ink for
    /// the words: on glass only `primary` and `secondary` stay legible as the
    /// room behind them changes.
    static let glass: Theme = {
        let m = Theme.midnight
        return Theme(name: "midnight",
                     chrome: m.chrome, chromeText: .primary, chromeDim: .secondary,
                     bg: m.bg, surface: m.surface, surface2: m.surface2, rail: m.rail,
                     text: .primary, text2: .primary, muted: .secondary, border: m.border, border2: m.border2,
                     accent: m.accent, link: m.link, join: m.join, action: m.action, mode: m.mode,
                     agent: m.agent, gold: m.gold, azure: m.azure, teal: m.teal, olive: m.olive, magenta: m.magenta)
    }()
}

/// What the core asks, and the editors a command opens, shown by one window:
/// the chat a command was typed in, or the channel list when that chat has no
/// window. `on` nil: this window never shows them.
struct Dialogs: ViewModifier {
    let on: Bool?
    @EnvironmentObject private var store: Store
    @Environment(\.theme) private var t
    @State private var text = ""

    func body(content: Content) -> some View {
        if let on {
            content
                .sheet(item: Binding(get: { on ? store.compose : nil }, set: { store.compose = $0 })) { c in
                    ComposeSheet(compose: c).environmentObject(store).environment(\.theme, t)
                }
                // Every button answers, a cancel included: that is what stops
                // a confirm turning into a delete.
                .alert(store.ask?.message ?? "", isPresented: .constant(on && store.ask != nil), presenting: store.ask) { ask in
                    if ask.wantsText {
                        TextField("", text: $text)
                        Button("OK") { store.answer(true, text); text = "" }
                        Button("Cancel", role: .cancel) { store.answer(false); text = "" }
                    } else if let yes = ask.accept {
                        Button(yes) { store.answer(true) }
                        Button("Decline", role: .cancel) { store.answer(false) }
                    } else {
                        Button("Yes", role: .destructive) { store.answer(true) }
                        Button("No", role: .cancel) { store.answer(false) }
                    }
                }
        } else {
            content
        }
    }
}

struct VisionRoot: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        if store.signedIn {
            VisionTeams()
        } else {
            AuthView()
        }
    }
}

extension Member {
    /// One word for a list row or a name tag.
    var status: String {
        if kind == "agent" { return "agent" }
        if let away, !away.isEmpty { return "away" }
        return online ? "online" : "offline"
    }
}

extension Store {
    /// Everyone in this team's channels but you, once each: online first.
    var people: [Member] {
        var seen = Set<String>([snap.user?.id ?? ""])
        return snap.channels.flatMap(\.members)
            .filter { seen.insert($0.user_id).inserted }
            .sorted { ($0.online ? 0 : 1, $0.nick.lowercased()) < ($1.online ? 0 : 1, $1.nick.lowercased()) }
    }
    func dm(with nick: String) -> Channel? {
        snap.channels.first { $0.is_dm && $0.name == nick }
    }
}

#if DEBUG
/// A simulator run with no hands: `GLIPH_DEMO_LOGIN=server|nick|password` signs
/// in, and `GLIPH_DEMO_OPEN=#dev,#design,@dana` opens those windows, so the
/// room can be looked at and photographed without typing in a headset.
@MainActor
enum Demo {
    private static let env = ProcessInfo.processInfo.environment

    static func signIn(_ store: Store) async {
        guard !store.signedIn, let p = env["GLIPH_DEMO_LOGIN"]?.split(separator: "|").map(String.init),
              p.count == 3 else { return }
        try? await store.signIn(server: p[0], nick: p[1], password: p[2])
    }

    static func open(_ store: Store, _ openWindow: OpenWindowAction) async {
        guard let want = env["GLIPH_DEMO_OPEN"], !want.isEmpty else { return }
        let host = store.servers.active
        for name in want.split(separator: ",").map(String.init) {
            // Channels and people arrive over the first frames after the
            // socket opens: wait for each name, ten seconds at most.
            for _ in 0..<40 {
                if name.hasPrefix("@"), let m = store.people.first(where: { "@" + $0.nick == name }) {
                    openWindow(id: "person", value: PersonRef(host: host, userId: m.user_id, nick: m.nick, kind: m.kind))
                    break
                } else if let c = store.snap.channels.first(where: { "#" + $0.name == name }) {
                    openWindow(id: "chat", value: ChatRef(host: host, cid: c.id))
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
    }
}
#endif
