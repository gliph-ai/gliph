//  Direct DM transfers, absent.
//
//  P2P.swift runs them over WebRTC, and the WebRTC build Gliph uses has no
//  visionOS slice. These are the same names with nothing behind them, so
//  Store.swift compiles unchanged and an offer says why it did not go.
//  ponytail: delete this file when a visionOS WebRTC build exists.

import Foundation

struct RTCIceServer {}

struct P2PInfo {
    let id: String
    let channel: String
    var peer: String
    let name: String
    let size: Int
    let send: Bool
}

struct P2PHost {
    var send: ([String: Any]) -> Void
    var confirm: (P2PInfo, @escaping (Bool) -> Void) -> Void
    var ice: () async -> [RTCIceServer]
    var notice: (String, String) -> Void
    var done: (P2PInfo, Data?) -> Void
}

final class P2P {
    private let host: P2PHost
    init(host: P2PHost) { self.host = host }

    func offer(channel: String, peer: String, name: String, bytes: Data) {
        host.notice("direct transfers are not on Apple Vision Pro yet", "error")
    }
    /// An offer is left alone, not turned down: the server sends it to every
    /// device of the person, and a "no" from here would cancel the transfer
    /// their iPhone is about to accept.
    func handle(_ t: String, _ d: [String: Any]) {}
    static func iceServers(_ json: Any?) -> [RTCIceServer] { [] }
}
