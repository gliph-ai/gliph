//  The channel list: the one window Gliph opens with.
//
//  Teams are the system's tab bar on its leading edge. Below it, the channels
//  (each opens a chat window) and the people (each can be brought into the
//  room). Unread counts wear mIRC's brackets here as everywhere.

import SwiftUI

struct VisionTeams: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        // One team needs no bar to switch on.
        if store.servers.list.count > 1 {
            TabView(selection: Binding(get: { store.servers.active },
                                       set: { if $0 != store.servers.active { store.switchTo($0) } })) {
                ForEach(store.servers.list) { team in
                    Tab(team.name.isEmpty ? team.shortHost : team.name,
                        systemImage: symbol(team), value: team.host) {
                        VisionChannels()
                    }
                    .badge(team.host == store.servers.active ? 0 : team.unread)
                }
            }
        } else {
            VisionChannels()
        }
    }

    /// The team's first letter in a circle: the tab bar shows a symbol, and the
    /// name beside it when you look.
    private func symbol(_ team: ServerEntry) -> String {
        let first = (team.name.isEmpty ? team.shortHost : team.name).lowercased().first { ("a"..."z").contains($0) }
        return first.map { "\($0).circle.fill" } ?? "number.circle.fill"
    }
}

struct VisionChannels: View {
    @EnvironmentObject private var store: Store
    @Environment(\.theme) private var t
    @Environment(\.openWindow) private var openWindow
    @State private var adding = false
    /// A DM asked for that the server has not listed yet.
    @State private var wanted: String?

    private var host: String { store.servers.active }

    var body: some View {
        NavigationStack {
            List {
                Section("Channels") {
                    ForEach(store.snap.channels.filter { !$0.is_dm }) { c in
                        Button { openWindow(id: "chat", value: ChatRef(host: host, cid: c.id)) } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("#\(c.name)").font(.title3.monospaced().weight(.semibold))
                                    if !c.topic.isEmpty {
                                        Text(c.topic).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if c.encrypted {
                                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                                        .accessibilityLabel("encrypted")
                                }
                                bracket(c.unread)
                            }
                        }
                    }
                }
                Section("People") {
                    ForEach(store.people) { m in person(m) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("gliph").font(.system(size: 34, weight: .heavy, design: .serif))
                        .foregroundStyle(t.accentChrome)
                }
                // Who you are here and whether the line is up: under the
                // window, out of the list's way.
                ToolbarItem(placement: .bottomOrnament) {
                    HStack(spacing: 14) {
                        Text("\(store.snap.user?.nick ?? "") @ \(store.activeServer?.name ?? store.snap.server_name)")
                        Text(store.snap.online ? "online" : "reconnecting")
                            .foregroundStyle(store.snap.online ? t.join : t.gold)
                    }
                    .font(.callout.monospaced())
                    .padding(.horizontal, 10)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add a team", systemImage: "plus") { adding = true }
                        Button("Sign out of this team", systemImage: "rectangle.portrait.and.arrow.right",
                               role: .destructive) { store.signOut() }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
        }
        .sheet(isPresented: $adding) { ServersView(open: $adding) }
        .onChange(of: store.snap.channels.count) { _, _ in
            if let nick = wanted, let dm = store.dm(with: nick) {
                wanted = nil
                openWindow(id: "chat", value: ChatRef(host: host, cid: dm.id))
            }
        }
    }

    /// A person: their face, where they are, and two ways to them. The row
    /// brings them into the room; the button opens the DM as a window.
    private func person(_ m: Member) -> some View {
        HStack(spacing: 14) {
            Button {
                openWindow(id: "person", value: PersonRef(host: host, userId: m.user_id, nick: m.nick, kind: m.kind))
            } label: {
                HStack(spacing: 14) {
                    VoxelFace(model: .of(store, seed: m.user_id, look: m.look, kind: m.kind), size: 48)
                        .opacity(m.online || m.kind == "agent" ? 1 : 0.45)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.nick).font(.title3.monospaced().weight(.semibold))
                        Text(m.status).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    bracket(store.dm(with: m.nick)?.unread ?? 0)
                }
            }
            .accessibilityHint("Brings \(m.nick) into the room")
            Button("Message \(m.nick)", systemImage: "bubble.left") { message(m.nick) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    private func message(_ nick: String) {
        if let dm = store.dm(with: nick) {
            openWindow(id: "chat", value: ChatRef(host: host, cid: dm.id))
        } else {
            wanted = nick
            store.submit("/msg \(nick)")
        }
    }

    @ViewBuilder
    private func bracket(_ n: Int64) -> some View {
        if n > 0 {
            Text("[\(n > 99 ? "99+" : String(n))]")
                .font(.title3.monospaced().weight(.heavy)).foregroundStyle(t.accent)
                .accessibilityLabel("\(n) unread")
        }
    }
}
