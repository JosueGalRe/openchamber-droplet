import Foundation
import Testing
@testable import Openchamber

/// Talks to this Mac's running OpenChamber Desktop, the hub, and through it to
/// its first machine. Creates one throwaway session there on a free model,
/// prompts it once, stops that turn while it runs and archives it. Off unless asked for:
///
///     OPENCHAMBER_LIVE_HUB=1 OPENCHAMBER_HUB_TOKEN=<client token> swift test --filter liveHub
///
/// `OPENCHAMBER_HUB_DIR` picks the machine folder (default: its home).
@Test(.enabled(if: ProcessInfo.processInfo.environment["OPENCHAMBER_LIVE_HUB"] == "1"), .timeLimit(.minutes(5)))
func liveHubBringsAMachinesSessionOnceAndRoutesActionsToIt() async throws {
    let env = ProcessInfo.processInfo.environment
    let servers = DesktopServers.load()
    var mac = try #require(servers.first { $0.isLocal }, "no This Mac in Desktop's settings")
    mac.token = try #require(env["OPENCHAMBER_HUB_TOKEN"], "OPENCHAMBER_HUB_TOKEN is not set")
    let machine = try #require(servers.first { $0.isMachine }, "no machine in Desktop's nodes.json")
    let node = try #require(machine.nodeID)
    let url = try #require(mac.directURLs.first)
    let hub = OpenChamberClient(server: mac, route: .direct(url))

    // The list: each session once, the machine marked, its sessions under its id.
    let (sessions, marks) = try await hub.recentSessions()
    #expect(Set(sessions.map(\.id)).count == sessions.count)
    let mark = try #require(marks.first { $0.nodeID == node })
    print("hub → \(sessions.count) sessions, \(sessions.filter { MachinePath.split($0.directory)?.nodeID == node }.count) on \(machine.label); mark \(mark)")
    #expect(mark.connection == .live)
    let recent = try #require(sessions.first { MachinePath.split($0.directory)?.nodeID == node }, "the machine lists no session")
    let home = "/" + MachinePath.split(recent.directory)!.path.split(separator: "/").prefix(2).joined(separator: "/")
    let folder = MachinePath.key(nodeID: node, path: env["OPENCHAMBER_HUB_DIR"] ?? home)

    // The machine's catalog and usage, through the hub.
    let models = try await hub.models(directory: folder)
    let model = try #require(["opencode/deepseek-v4.1-flash-free"].first(where: { models[$0] != nil })
        ?? models.keys.sorted().first { $0.hasPrefix("opencode/") && $0.hasSuffix("-free") }, "no free model on the machine")
    let projects = try await hub.projects(directory: folder)
    let quotas = try await hub.quotaProviderIDs(directory: MachinePath.settings(node))
    print("\(machine.label) → \(models.count) models, \(projects.count) projects, \(quotas.count) usage providers; using \(model)")

    guard let created = try await hub.createSession(directory: folder) else {
        Issue.record("the hub created no session")
        return
    }
    let id = created.id
    print("throwaway session \(id) in \(created.directory)")
    do {
        #expect(created.directory == folder)
        let parts = model.split(separator: "/", maxSplits: 1).map(String.init)
        _ = try await raw(mac, url, "POST", "api/session/\(id)/model", directory: folder,
                          body: ["model": ["providerID": parts[0], "id": parts[1]]])

        // Listed once, with the machine's folder, and the machine runs it. The
        // hub re-reads a machine's list a moment after it changes.
        var listed: [SessionInfo] = []
        for _ in 0..<30 where listed.isEmpty {
            try await Task.sleep(for: .milliseconds(500))
            listed = try await hub.recentSessions().sessions.filter { $0.id == id }
        }
        #expect(listed.count == 1)
        #expect(listed.first?.directory == folder)
        var state = ActivityState()
        state.apply(.sessionsListed(listed))
        let places = SessionPlaces(servers: servers, states: [ChamberServer.localID: state])
        #expect(places.speaker(of: id) == ChamberServer.localID)
        #expect(places.runner(of: id) == machine.id)

        // Auto-approval lands on the machine, not on the hub.
        try await hub.setAutoAccept(sessionID: id, mode: "safety", directory: folder)
        #expect(try await hub.autoAcceptMode(sessionID: id, directory: folder) == "safety")
        #expect(try await hub.autoAcceptMode(sessionID: id, directory: nil) == nil)
        try await hub.setAutoAccept(sessionID: id, mode: "ask", directory: folder)

        // A prompt through the hub, its turn heard running on the hub's
        // stream, and stopped through the hub while it runs.
        let heard = Heard()
        let listener = Task {
            for try await frame in try await hub.events(after: nil) {
                switch frame {
                case .ready: await heard.ready()
                case let .event(event?, _) where event.sessionID == id: await heard.add(event)
                default: break
                }
                if await heard.end != nil { return }
            }
        }
        try await heard.waitUntilReady()
        try await hub.prompt(sessionID: id, text: "Write every number from 1 to 3000, one per line, and nothing else. Do not use any tools.",
                             queue: false, directory: folder)
        let running = await heard.waitUntilBusy(seconds: 60)
        #expect(running, "the turn was never heard running")
        guard running else { throw OpenChamberError.silent }
        try await hub.interrupt(sessionID: id, directory: folder)
        let end = await heard.waitUntilEnded(seconds: 60)
        listener.cancel()
        print("heard on the hub's stream: \(await heard.events.map(Heard.name))")
        #expect(end == .interrupted)
        let seed = try await hub.seed()
        if case let .seeded(busy, permissions, _, _, complete) = seed {
            print("seed → \(busy.count) busy, \(permissions.count) permissions, complete \(complete)")
            #expect(busy[id] == nil)
        }

        // The machine's own connection: pages and workflows only.
        if machine.canConnect, let direct = machine.directURLs.first, await OpenChamberClient.isReachable(direct) {
            let link = OpenChamberClient(server: machine, route: .direct(direct))
            guard case let .seeded(_, _, _, pages, _) = try await link.seed() else { throw OpenChamberError.invalidResponse }
            let own = try await link.recentSessions()
            #expect(own.machines.isEmpty)
            #expect(own.sessions.allSatisfy { MachinePath.split($0.directory) == nil })
            let runs = try await link.workflows(directories: Array(Set(own.sessions.map(\.directory))))
            print("\(machine.label) own connection → \(pages.count) pages, \(runs.count) workflow runs, \(own.sessions.count) sessions")
        } else {
            print("\(machine.label) own connection skipped: canConnect \(machine.canConnect), addresses \(machine.directURLs.map(\.origin)), relay \(machine.relay != nil)")
        }
    } catch {
        Issue.record(error)
    }
    _ = try await raw(mac, url, "PATCH", "api/session/\(id)", directory: folder, body: ["archived": true])
    let archived = try await hub.session(id: id)
    #expect(archived?.isArchived == true)
    print("archived \(id): \(archived?.isArchived == true)")
}

private actor Heard {
    private(set) var events: [ActivityEvent] = []
    private var isReady = false

    func ready() { isReady = true }
    func add(_ event: ActivityEvent) { events.append(event) }

    var busy: Bool {
        events.contains {
            if case .executionStarted = $0 { return true }
            if case .statusChanged(_, true, _) = $0 { return true }
            return false
        }
    }

    /// How the turn ended, from its own end event; an idle status says nothing of how.
    var end: ExecutionOutcome? {
        events.lazy.compactMap { if case let .executionEnded(_, outcome, _, _) = $0 { outcome } else { nil } }.first
    }

    func waitUntilReady() async throws {
        for _ in 0..<100 where !isReady { try await Task.sleep(for: .milliseconds(100)) }
        guard isReady else { throw OpenChamberError.silent }
    }

    func waitUntilBusy(seconds: Int) async -> Bool {
        for _ in 0..<(seconds * 4) where !busy && end == nil { try? await Task.sleep(for: .milliseconds(250)) }
        return busy && end == nil
    }

    func waitUntilEnded(seconds: Int) async -> ExecutionOutcome? {
        for _ in 0..<(seconds * 4) where end == nil { try? await Task.sleep(for: .milliseconds(250)) }
        return end
    }

    nonisolated static func name(_ event: ActivityEvent) -> String {
        String(describing: event).prefix { $0 != "(" }.description
    }
}

/// A call the client has no method for, with the same auth and folder header.
private func raw(_ server: ChamberServer, _ base: URL, _ method: String, _ path: String, directory: String, body: [String: Any]) async throws -> Any? {
    var request = URLRequest(url: base.appending(path: path))
    request.httpMethod = method
    request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(directory.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "x-opencode-directory")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw OpenChamberError.http(status) }
    return data.isEmpty ? nil : try JSONSerialization.jsonObject(with: data)
}
