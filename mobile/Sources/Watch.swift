//  A live connection to a team you are not looking at (web/src/watch.ts).
//
//  Every team tab keeps its own socket while the app is in front, so a DM, a
//  mention or a highlight in another team alerts as it happens, and its tab's
//  count is live. Each watcher is a second core: the same rules decide what
//  alerts and what counts as unread, and bodies are decrypted on this phone.
//
//  A watcher only listens. It writes nothing but its own team's cache: the
//  server registry and the session belong to the Store, and a signing key it
//  sets up goes to the Store to keep.

import Foundation

@MainActor
final class Watcher {
    let host: String
    let token: String
    private let core = Core()
    private let cacheKey: String
    private var socket: URLSessionWebSocketTask?
    private var lastSeen = Date()
    private var retry = 0
    private var stopped = false
    private(set) var unread: Int64 = 0

    var onAlert: (_ id: String, _ channel: String, _ room: String, _ nick: String, _ text: String,
                  _ isDM: Bool, _ event: String) -> Void = { _, _, _, _, _, _, _ in }
    var onUnread: (Int64) -> Void = { _ in }
    /// The team ended the session (401): its tab needs signing in again.
    var onEnded: () -> Void = {}
    var onDevice: (String) -> Void = { _ in }

    init(host: String, token: String) {
        self.host = host
        self.token = token
        cacheKey = core.cacheKeyFor(server: host)
    }

    /// device: this install's device key blob, as the Store has it.
    /// group: the teams one gliph account entered, which share a signing key.
    /// eager: started by a push wake, so what is waiting is the news and alerts.
    private var eager = false

    func start(device: String, group: String, eager: Bool = false) {
        self.eager = eager
        core.setKeyGroup(json: group)
        let session = (try? JSONSerialization.data(withJSONObject: ["token": token, "server": host]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        core.restore(session: session, cache: UserDefaults.standard.string(forKey: cacheKey) ?? "",
                     device: device)
        connect()
    }

    /// A signing key another connection set up. Its effects are that one's to keep.
    func merge(_ blob: String) {
        if !stopped { _ = core.mergeDevice(blob: blob) }
    }

    func stop() {
        stopped = true
        socket?.cancel()
        socket = nil
    }

    /// A push or a return to the foreground: catch up.
    func wake() {
        if socket == nil { connect() } else { run(core.wake()) }
    }

    /// From the Store's 5 s ticker: a silent socket, or a dial that never
    /// answered, is dead and redials.
    func tick() {
        guard let task = socket else { return }
        if Date().timeIntervalSince(lastSeen) > 15 {
            task.cancel()
            dropped()
            return
        }
        task.sendPing { err in
            Task { @MainActor in
                guard self.socket === task else { return }
                if err == nil { self.lastSeen = Date() } else { self.dropped() }
            }
        }
    }

    private func connect() {
        guard !stopped, var comps = URLComponents(string: host + "/ws") else { return }
        comps.scheme = comps.scheme == "https" ? "wss" : "ws"
        comps.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = comps.url else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        lastSeen = Date()
        task.resume()
        run(core.connected(platform: "iPhone", nowMs: now()))
        // Catch-up first, then live: what was waiting does not alert again.
        // After a push wake it is what the push was about, so it does.
        if eager { eager = false; core.goLive() } else { Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, !self.stopped, self.socket === task else { return }
            self.core.goLive()
        } }
        receive(on: task)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task, !self.stopped else { return }
                switch result {
                case .success(let message):
                    self.lastSeen = Date()
                    self.retry = 0
                    if case .string(let json) = message {
                        self.run(self.core.handleFrame(json: json, nowMs: now()))
                    }
                    self.receive(on: task)
                case .failure:
                    if (task.response as? HTTPURLResponse)?.statusCode == 401 {
                        self.stop()
                        self.onEnded()
                    } else {
                        self.dropped()
                    }
                }
            }
        }
    }

    private func dropped() {
        guard !stopped else { return }
        socket = nil
        // Not live until the next connection's catch-up has landed.
        run(core.disconnected(nowMs: now()))
        retry = min(retry + 1, 6)
        let delay = Double(500 * (1 << retry)) / 1000
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !self.stopped, self.socket == nil else { return }
            self.connect()
        }
    }

    private func run(_ json: String) {
        var changed = false
        for effect in Effect.list(json) {
            switch effect {
            case .send(let frame):
                socket?.send(.string(frame)) { _ in }
            case .persist(let key, let value, let secret):
                // Its own cache. The device record (a signing key this
                // connection set up) goes to the Store, which keeps it.
                if secret, key == "gliph.device" { onDevice(value) }
                else if !secret, key == cacheKey { UserDefaults.standard.set(value, forKey: key) }
            case .alert(let id, let channel, let nick, let text, let isDM, let event):
                let snap = decode(Snapshot.self, from: core.snapshot(), or: Snapshot())
                let room = snap.channels.first { $0.id == channel }?.name ?? ""
                onAlert(id, channel, room, nick, text, isDM, event)
            case .changed:
                changed = true
            default:
                break // a watcher only listens
            }
        }
        if changed {
            let n = decode(Snapshot.self, from: core.snapshot(), or: Snapshot()).unread_total
            if n != unread {
                unread = n
                onUnread(n)
            }
        }
    }
}
