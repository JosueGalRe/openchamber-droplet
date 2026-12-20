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

/// A machine as the hub sees it, from the `nodes` of its session list's first
/// page, with what the hub's list of machines (`GET /api/openchamber/nodes`) adds.
struct MachineMark: Equatable, Sendable {
    let nodeID: String
    let name: String
    /// `checking`, `online`, `unreachable`, `needs_update` or `refused`.
    let reach: String
    /// How the hub reaches it, `direct`, `ssh` or `relay`; nil until a route answers.
    let route: String?
    /// The hub's copy of its session list: `complete`, `partial`, `stale` or `unknown`.
    let list: String
    /// How many sessions may work there at once, and how many more can; nil while the hub cannot ask.
    let slots: Slots?
    /// When the hub last heard from it, and why it last could not: only the list of machines says.
    var lastSeen: Date?
    var error: String?

    struct Slots: Equatable, Sendable {
        let total: Int
        let free: Int
    }

    init?(_ record: [String: Any]) {
        guard let id = record["id"] as? String else { return nil }
        nodeID = id
        name = record["name"] as? String ?? id
        reach = record["reach"] as? String ?? "checking"
        route = record["route"] as? String
        list = record["state"] as? String ?? "unknown"
        let slots = record["slots"] as? [String: Any]
        if let total = (slots?["total"] as? NSNumber)?.intValue, let free = (slots?["free"] as? NSNumber)?.intValue {
            self.slots = Slots(total: total, free: free)
        } else {
            self.slots = nil
        }
        lastSeen = (record["lastSeenAt"] as? String).flatMap {
            (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date($0, strategy: .iso8601))
        }
        error = (record["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The session list's mark, with when the machine was last seen and why
    /// it was not from the hub's list of machines, when that read answered.
    func adding(_ details: MachineMark?) -> MachineMark {
        guard let details else { return self }
        var mark = self
        mark.lastSeen = details.lastSeen
        mark.error = details.error
        return mark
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
        switch route {
        case "relay": "Through OpenChamber's relay, via This Mac"
        case "ssh": "Over SSH, via This Mac"
        case "direct": "Directly, via This Mac"
        default: "Via This Mac"
        }
    }
}

/// What the droplet says about a machine of This Mac's hub: the hub's word on
/// it, never the droplet's own connection to it.
enum MachineStatus: Equatable, Sendable {
    /// This Mac's hub is not live, so nothing is known.
    case hubDown
    case checking
    case online(MachineMark.Slots?)
    /// Answering, but the hub's copy of its session list may be behind.
    case staleList
    case unreachable(lastSeen: Date?)
    case refused
    case needsUpdate

    init(mark: MachineMark?, hubIsLive: Bool) {
        guard hubIsLive else {
            self = .hubDown
            return
        }
        switch mark?.reach {
        case nil, "checking": self = .checking
        // A partial list is the hub's usual first page; only Desktop's stale gets a word.
        case "online": self = mark?.list == "stale" ? .staleList : .online(mark?.slots)
        case "refused": self = .refused
        case "needs_update": self = .needsUpdate
        default: self = .unreachable(lastSeen: mark?.lastSeen)
        }
    }

    /// The hub cannot hear the machine: its sessions show what it last saw.
    var isUnheard: Bool {
        switch self {
        case .unreachable, .refused, .needsUpdate: true
        case .hubDown, .checking, .online, .staleList: false
        }
    }

    /// What its sessions show may be behind.
    var isOutOfDate: Bool { isUnheard || self == .staleList }

    /// A few words beside its name: `2 free`, `Not reachable · seen 2h ago`;
    /// without `now`, never how long ago.
    func summary(now: Date?) -> String {
        switch self {
        case .hubDown: "Waiting for This Mac"
        case .checking: "Checking…"
        case let .online(slots):
            slots.map { $0.free > 0 ? "\($0.free) free" : "All \($0.total) busy" } ?? "Online"
        case .staleList: "List out of date"
        case let .unreachable(lastSeen):
            ["Not reachable", lastSeen.flatMap { seen in now.map { Self.seen(seen, now: $0) } }].compactMap { $0 }.joined(separator: " · ")
        case .refused: "Access refused"
        case .needsUpdate: "Needs an update"
        }
    }

    /// The state in a word or two, for a row with no room for `summary`.
    var word: String {
        switch self {
        case .hubDown: "Waiting"
        case .online: summary(now: nil)
        case .checking: "Checking…"
        case .staleList: "Out of date"
        case .unreachable: "Offline"
        case .refused: "Refused"
        case .needsUpdate: "Needs update"
        }
    }

    /// One sentence, OpenChamber Desktop's own words where it has them.
    func sentence(machine: String) -> String {
        switch self {
        case .hubDown: "This Mac's OpenChamber isn't answering, so nothing is known about \(machine)."
        case .checking: "This Mac's OpenChamber is checking \(machine)."
        case let .online(slots):
            slots.map { "\($0.free) of \($0.total) agent slots on \(machine) are free." } ?? "\(machine) is online."
        case .staleList: "\(machine)'s session list may be out of date."
        case .unreachable: "\(machine) isn't answering. Its sessions show as they were last seen."
        case .refused: "\(machine) refused This Mac's OpenChamber. Add it again in Settings → Machines."
        case .needsUpdate: "\(machine) needs a newer OpenChamber. Update it, then its sessions show here."
        }
    }

    /// `seen just now`, `seen 5m ago`, `seen 2h ago`, `seen 3d ago`.
    static func seen(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "seen just now" }
        if minutes < 60 { return "seen \(minutes)m ago" }
        if minutes < 1440 { return "seen \(minutes / 60)h ago" }
        return "seen \(minutes / 1440)d ago"
    }
}

/// Where a session runs, for its detail and VoiceOver, when there is more
/// than one place it could.
struct SessionOrigin: Equatable {
    let machine: String
    /// How This Mac's hub sees the machine, for one of its machines.
    let status: MachineStatus?

    /// What VoiceOver says after the session's title where the row does not
    /// name its machine; a stale mark says the rest.
    var spoken: String { "On \(machine)" }

    /// A word for a session at work or asking something when the hub cannot
    /// vouch for what it shows; none for a session at rest.
    func staleNote(isActive: Bool) -> String? {
        guard isActive, let status, status.isOutOfDate else { return nil }
        return status.sentence(machine: machine)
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
                || state.laterPages.contains { $0.sessionID == id }
        }?.id
    }

    /// The hub lists a machine's sessions, but only the machine holds its waiting pages.
    func destination(for form: PendingForm) -> (serverID: String, directory: String?)? {
        let folder = directory(of: form.sessionID, given: form.directory)
        guard form.isPage else {
            return speaker(of: form.sessionID).map { ($0, folder) }
        }
        for server in servers {
            guard let state = states[server.id],
                  (state.pages + state.laterPages).matching(form) != nil else { continue }
            if viaHub(server.id), let folder, let machine = MachinePath.split(folder) {
                return (server.id, server.nodeID == machine.nodeID ? machine.path : nil)
            }
            return (server.id, folder)
        }
        return nil
    }

    /// The server the session runs on, for its label, its catalog and its
    /// usage: a machine's own for a session the hub lists under `/nodes/`.
    /// Nil while only an event without a folder named it, which could be any machine's.
    func runner(of id: String) -> String? {
        speaker(of: id).flatMap { runner(of: id, listedBy: $0) }
    }

    /// Where the session runs, when there is more than one server to tell
    /// apart: the runner's name, and how the hub sees it when it is a machine.
    func origin(of id: String, statuses: [String: MachineStatus]) -> SessionOrigin? {
        guard servers.count > 1, let runner = runner(of: id), let server = servers.first(where: { $0.id == runner }) else { return nil }
        return SessionOrigin(machine: server.label, status: statuses[runner])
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
