//
//  Machines.swift
//  Openchamber
//
//  This Mac's hub, OpenChamber 2.9's Machines: Desktop's own server lists,
//  streams and forwards its machines' sessions under `/nodes/<machine id>/<path>`.
//  The droplet hears a machine's sessions once, through the hub, and every
//  action on one names that folder so the hub sends it to the machine.
//

import Foundation

/// A hub's name for a folder on one of its machines.
enum MachinePath {
    /// `/nodes/f3b16232c208/home/me/app` → (`f3b16232c208`, `/home/me/app`); a
    /// Windows machine's `/nodes/<id>/C:/app` → `C:/app`. Nil for any other folder.
    static func split(_ directory: String) -> (nodeID: String, path: String)? {
        guard let match = directory.wholeMatch(of: /\/nodes\/([0-9a-f]{12})(\/.*)?/) else { return nil }
        let rest = match.2.map(String.init) ?? ""
        guard rest.count > 1 else { return (String(match.1), "/") }
        let drive = rest.dropFirst()
        return (String(match.1), drive.wholeMatch(of: /[A-Za-z]:(\/.*)?/) != nil ? String(drive) : rest)
    }

    static func key(nodeID: String, path: String) -> String {
        if path == "/" { return "/nodes/\(nodeID)" }
        return "/nodes/\(nodeID)" + (path.hasPrefix("/") ? path : "/" + path)
    }

    /// What the hub reads a machine's usage through, as Desktop does (`quotaDirectory`).
    static func settings(_ nodeID: String) -> String { "/nodes/\(nodeID)@settings" }
}

/// A machine as the hub sees it, from the `nodes` of its session list's first page.
struct MachineMark: Equatable, Sendable {
    let nodeID: String
    let name: String
    /// `checking`, `online`, `unreachable`, `needs_update` or `refused`.
    let reach: String
    /// How the hub reaches it, `direct`, `ssh` or `relay`; nil until a route answers.
    let route: String?
    /// The hub's copy of its session list: `complete`, `partial`, `stale` or `unknown`.
    let list: String

    init?(_ record: [String: Any]) {
        guard let id = record["id"] as? String else { return nil }
        nodeID = id
        name = record["name"] as? String ?? id
        reach = record["reach"] as? String ?? "checking"
        route = record["route"] as? String
        list = record["state"] as? String ?? "unknown"
    }

    var connection: OpenchamberDroplet.Connection {
        switch reach {
        case "online": .live
        case "checking": .connecting
        case "refused": .failed("The machine refused This Mac's hub.")
        case "needs_update": .failed("The machine needs a newer OpenChamber to join This Mac's hub.")
        default: .offline
        }
    }

    /// For settings: how the sessions get here.
    var routeDescription: String {
        route == "relay" ? "Through OpenChamber's relay, via This Mac" : "Via This Mac"
    }
}

/// Which server speaks for a session and which one runs it. While This Mac is
/// a server, a machine's sessions are the hub's to list and act on, and the
/// machine's own connection lists none.
struct SessionPlaces {
    let servers: [ChamberServer]
    /// What each server lists, by its id.
    let states: [String: ActivityState]

    /// Whether This Mac's hub speaks for this server's sessions.
    func viaHub(_ serverID: String) -> Bool {
        servers.contains(where: \.isLocal) && servers.contains { $0.id == serverID && $0.isMachine }
    }

    /// The server an action on the session goes to: the one that lists it.
    func speaker(of id: String) -> String? {
        servers.first { server in
            guard !viaHub(server.id), let state = states[server.id] else { return false }
            return state.activity[id] != nil || state.sessions[id] != nil
                || state.permissions.contains { $0.sessionID == id }
                || state.forms.contains { $0.sessionID == id }
                || state.pages.contains { $0.sessionID == id }
        }?.id
    }

    /// The server the session runs on, for its label, its catalog and its
    /// usage: a machine's own for a session the hub lists under `/nodes/`.
    /// Nil while only an event without a folder named it, which could be any machine's.
    func runner(of id: String) -> String? {
        speaker(of: id).flatMap { runner(of: id, listedBy: $0) }
    }

    /// Whether a path on this Mac means anything to the session: only when its
    /// listing says it runs here, never on an event alone.
    func isOnThisMac(_ id: String) -> Bool { runner(of: id) == ChamberServer.localID }

    private func runner(of id: String, listedBy speaker: String) -> String? {
        guard speaker == ChamberServer.localID else { return speaker }
        guard let directory = states[speaker]?.sessions[id]?.directory else { return nil }
        guard let node = MachinePath.split(directory)?.nodeID else { return speaker }
        return servers.first { $0.nodeID == node }?.id
    }

    /// The folder an action on the session names, so the hub forwards it to
    /// the machine that holds it: the request's own, else the session's.
    func directory(of id: String, given: String?) -> String? {
        given ?? speaker(of: id).flatMap { states[$0]?.sessions[id]?.directory }
    }

    /// The servers whose sessions are busy among those `speaker` lists.
    func busyRunners(listedBy speaker: String) -> Set<String> {
        Set((states[speaker]?.busySessionIDs ?? []).map { runner(of: $0, listedBy: speaker) ?? speaker })
    }

    func isBusy(_ serverID: String) -> Bool {
        busyRunners(listedBy: viaHub(serverID) ? ChamberServer.localID : serverID).contains(serverID)
    }
}
