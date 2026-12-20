//
//  OpenChamberClient.swift
//  Openchamber
//
//  One OpenChamber server, as this droplet uses it: the bearer token
//  OpenChamber Desktop already holds for it, a 60-second URL token for the
//  global event WebSocket, and OpenCode's own `/api/session/...` routes, which
//  OpenChamber proxies as is.
//

import Foundation
import os

enum OpenChamberError: Error, Equatable, LocalizedError {
    case unauthorized
    case http(Int)
    case invalidResponse
    case questionChanged
    case silent

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "OpenChamber rejected the token OpenChamber Desktop has for this server."
        case let .http(status): return "OpenChamber answered \(status)."
        case .invalidResponse: return "OpenChamber sent something this droplet cannot read."
        case .questionChanged: return "This question is no longer pending."
        case .silent: return "OpenChamber's event stream went silent, not even a heartbeat."
        }
    }
}

/// A server OpenChamber Desktop on this Mac already talks to.
struct ChamberServer: Equatable, Sendable, Identifiable {
    static let localID = "local"

    let id: String
    let label: String
    /// Direct addresses, tried in order: Desktop's API address, then its UI one.
    var directURLs: [URL]
    /// The relay transport, for when no direct address answers.
    let relay: RelayConfig?
    /// Empty for this Mac when Desktop keeps its window's token in memory:
    /// the feed issues one with the UI password (`OpenChamberClient.issueToken`).
    var token: String
    /// Headers OpenChamber Desktop sends to this host, for example an access proxy's.
    let headers: [String: String]
    /// The record's id in Desktop's `nodes.json` when this is a machine of this
    /// Mac's hub (OpenChamber 2.9's Machines): Desktop's own server lists its
    /// sessions under `/nodes/<id>/…`, so its main window can open them.
    var nodeID: String? = nil

    var isLocal: Bool { id == Self.localID }
    var isMachine: Bool { nodeID != nil }
    /// A way in of the droplet's own: this Mac, or a window's address or relay
    /// with its token. A machine without one shows only what the hub brings.
    var canConnect: Bool { isLocal || !token.isEmpty && (!directURLs.isEmpty || relay != nil) }
}

/// How one connection reaches its server.
enum Route: Sendable {
    case direct(URL)
    case relay(RelayTunnel)

    var description: String {
        switch self {
        case let .direct(url): return url.origin
        case .relay: return "Through OpenChamber's relay"
        }
    }
}

/// The `openchamber://` links OpenChamber Desktop opens.
enum DesktopLinks {
    static let bundleID = "dev.openchamber.desktop"

    /// `openchamber://session/<id>?host=<id>`. Desktop after 2.5.0 opens it on
    /// the instance it names, in place or in that instance's own window
    /// (openchamber/openchamber#5366); `local` is Desktop's own server.
    static func session(_ id: String, host: String?) -> URL? {
        var link = URLComponents()
        link.scheme = "openchamber"
        link.host = "session"
        link.path = "/" + id
        if let host { link.queryItems = [URLQueryItem(name: "host", value: host)] }
        return link.url
    }

    /// The link for a session of `server`. A machine's session names Desktop's
    /// own server, whose hub lists it: naming the machine's host opens a
    /// window of its own, since the main window's runtime is `local`.
    static func session(_ id: String, on server: ChamberServer?) -> URL? {
        session(id, host: server?.isMachine == true ? ChamberServer.localID : server?.id)
    }

    /// `openchamber://focus`: brings Desktop's main window to the front.
    static let focus = URL(string: "openchamber://focus")

    /// `openchamber://host/<id>`: switches Desktop's main window to that instance.
    static func host(_ id: String) -> URL? {
        var link = URLComponents()
        link.scheme = "openchamber"
        link.host = "host"
        link.path = "/" + id
        return link.url
    }

    /// Whether a Desktop of this version reads `?host=`: every release after 2.5.0.
    static func namesHosts(version: String) -> Bool {
        version.compare("2.5.0", options: .numeric) == .orderedDescending
    }
}

/// What the droplet reads from OpenChamber's UI stream (`/api/openchamber/events`).
enum UIEvent: Equatable, Sendable {
    /// The stream's id, which a request for PR states names.
    case ready(connectionID: String)
    /// `status` is `running`, `queued`, `sent` or `error`.
    case scheduledTaskRan(projectID: String, taskID: String, status: String, sessionID: String?)
    case pulls([PullStatus])
    case laterPages(sessionID: String, pages: [PendingForm])

    init?(sseData: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(sseData.utf8)) as? [String: Any],
              let properties = object["properties"] as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "openchamber:event-stream-ready":
            guard let id = properties["connectionId"] as? String else { return nil }
            self = .ready(connectionID: id)
        case "openchamber:scheduled-task-ran":
            guard let project = properties["projectId"] as? String, let task = properties["taskId"] as? String,
                  let status = properties["status"] as? String else { return nil }
            self = .scheduledTaskRan(projectID: project, taskID: task, status: status, sessionID: properties["sessionId"] as? String)
        case "openchamber:tracked-items.changed":
            self = .pulls((properties["states"] as? [[String: Any]] ?? []).compactMap(PullStatus.init))
        case "openchamber:render-later.updated":
            guard let id = properties["sessionID"] as? String, let rows = properties["pages"] as? [[String: Any]] else { return nil }
            self = .laterPages(sessionID: id, pages: PendingForm.laterPages(rows).filter { $0.sessionID == id })
        default:
            return nil
        }
    }
}

/// A GitHub pull request a session is linked to.
struct PullRef: Hashable, Sendable {
    let owner: String
    let repo: String
    let number: Int

    var key: String { "\(owner)/\(repo)#\(number)" }

    init(owner: String, repo: String, number: Int) {
        self.owner = owner
        self.repo = repo
        self.number = number
    }

    /// `https://github.com/<owner>/<repo>/pull/<number>`.
    init?(url: String) {
        guard let url = URL(string: url), url.host?.hasSuffix("github.com") == true else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[2] == "pull", let number = Int(parts[3]) else { return nil }
        self.init(owner: parts[0], repo: parts[1], number: number)
    }
}

/// A tracked pull's state as OpenChamber last read it from GitHub.
struct PullStatus: Equatable, Sendable {
    enum Checks: String, Sendable { case failure, pending, success, unknown }

    let pull: PullRef
    /// `open`, `closed` or `merged`.
    let state: String
    let title: String?
    /// Nil once the pull is closed or merged.
    let checks: Checks?

    init?(_ record: [String: Any]) {
        guard let item = record["item"] as? [String: Any], item["kind"] as? String == "pull",
              let owner = item["owner"] as? String, let repo = item["repo"] as? String, let number = item["number"] as? Int,
              let summary = record["state"] as? [String: Any], let state = summary["state"] as? String else { return nil }
        pull = PullRef(owner: owner, repo: repo, number: number)
        self.state = state
        title = summary["title"] as? String
        checks = ((summary["checks"] as? [String: Any])?["state"] as? String).flatMap(Checks.init)
    }
}

/// OpenChamber Desktop's own list of servers and tokens.
///
/// shortcut: reads Desktop's private settings file, which is fine for one
/// person's Mac and would not pass Store review; a Store build would pair each
/// server instead.
enum DesktopServers {
    static var settingsFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/openchamber/settings.json")
    }

    static func load(from file: URL = settingsFile) -> [ChamberServer] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let nodes = file.deletingLastPathComponent().appending(path: "nodes")
        return parse(
            data,
            machines: try? Data(contentsOf: nodes.appending(path: "nodes.json")),
            credentials: try? Data(contentsOf: nodes.appending(path: "credentials.json"))
        )
    }

    /// The TCP ports a process and its children listen on, from `lsof`. Desktop
    /// writes its server's port to the settings file only when it starts, so the
    /// file can name a port nobody serves: a development build shares the file,
    /// writes its own port and quits, and the running Desktop never writes again.
    /// Desktop 2.10 serves from a child, "OpenChamber Server"; older ones from
    /// the app itself. Grandchildren (extensions, OpenCode) are left out.
    ///
    /// Runs on a queue of its own, off Swift's cooperative threads, and kills
    /// lsof's process group after five seconds, so a stuck lsof never holds a
    /// thread until Droppy relaunches.
    static func listeningPorts(of pid: Int32) async -> [Int] {
        await withCheckedContinuation { continuation in
            lsofQueue.async { continuation.resume(returning: runLsof(pid)) }
        }
    }

    private static let lsofQueue = DispatchQueue(label: "openchamber.lsof")

    private static func runLsof(_ pid: Int32) -> [Int] {
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        let pids = ([pid] + childPIDs(of: pid)).map(String.init).joined(separator: ",")
        lsof.arguments = ["-nP", "-a", "-p", pids, "-iTCP", "-sTCP:LISTEN", "-Fn"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        lsof.terminationHandler = { _ in exited.signal() }
        guard (try? lsof.run()) != nil else { return [] }
        // Process makes the child its group's leader, so -pid reaches anything lsof forked too.
        let group = lsof.processIdentifier
        let deadline = DispatchWorkItem { kill(-group, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: deadline)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        deadline.cancel()
        return listeningPorts(lsofOutput: String(decoding: output, as: UTF8.self))
    }

    /// A process's direct children, from the kernel: `pgrep -P` leaves out
    /// Desktop 2.10's server.
    static func childPIDs(of pid: Int32) -> [Int32] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return Array(buffer.prefix(Int(max(0, min(count, Int32(buffer.count))))))
    }

    /// `n*:57123`, `n127.0.0.1:62510`, `n[::1]:8080`: lsof's `-Fn` name lines.
    static func listeningPorts(lsofOutput: String) -> [Int] {
        lsofOutput.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("n"), let colon = line.lastIndex(of: ":") else { return nil }
            return Int(line[line.index(after: colon)...])
        }
    }

    /// The files also hold the UI password and other settings: only the
    /// fields a server needs leave this function.
    static func parse(_ data: Data, machines: Data? = nil, credentials: Data? = nil) -> [ChamberServer] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var servers: [ChamberServer] = []

        // Desktop 2.8 stopped storing its window's token (it lives in memory
        // now), so a UI password alone still makes this Mac a server.
        let token = root["desktopLocalClientToken"] as? String ?? ""
        if !token.isEmpty || !(uiPassword(in: root) ?? "").isEmpty {
            let port = (root["desktopLocalPort"] as? NSNumber)?.intValue ?? 4097
            servers.append(ChamberServer(
                id: ChamberServer.localID,
                label: "This Mac",
                directURLs: [URL(string: "http://127.0.0.1:\(port)")!],
                relay: nil,
                token: token,
                headers: [:]
            ))
        }

        for host in hosts(machines: machines, credentials: credentials) ?? root["desktopHosts"] as? [[String: Any]] ?? [] {
            guard let id = host["id"] as? String else { continue }
            let token = host["clientToken"] as? String ?? ""
            var direct: [URL] = []
            for address in [host["apiUrl"], host["url"]].compactMap({ $0 as? String }) {
                guard let url = URL(string: address), url.scheme == "http" || url.scheme == "https",
                      !direct.contains(url) else { continue }
                direct.append(url)
            }
            let server = ChamberServer(
                id: id,
                label: host["label"] as? String ?? direct.first?.host() ?? id,
                directURLs: direct,
                relay: (host["relay"] as? [String: Any]).flatMap(RelayConfig.init),
                token: token,
                headers: host["requestHeaders"] as? [String: String] ?? [:],
                nodeID: host["nodeID"] as? String
            )
            // A machine shows without a way in of its own while this Mac's hub brings its sessions.
            guard server.canConnect || server.isMachine && servers.contains(where: \.isLocal) else { continue }
            servers.append(server)
        }
        return servers
    }

    /// Desktop's remote hosts since 2.9, which moved them to `nodes/nodes.json`
    /// (a record per machine, with the ways a window reaches it) and their
    /// tokens to `nodes/credentials.json`. It never writes `desktopHosts`
    /// again, so the ids left there go stale and Desktop opens no link that
    /// names one. Nil before 2.9.
    private static func hosts(machines: Data?, credentials: Data?) -> [[String: Any]]? {
        func object(_ data: Data?) -> [String: Any]? {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        guard let nodes = object(machines)?["nodes"] as? [[String: Any]] else { return nil }
        let secrets = object(credentials) ?? [:]
        return nodes.compactMap { node in
            guard let nodeID = node["id"] as? String else { return nil }
            // The hub half: the hub merges the sessions of these records only (registry.list()).
            let isMachine = [node["clientId"], node["serverId"]].allSatisfy { !(($0 as? String) ?? "").isEmpty }
            // One way in per machine; an SSH one answers only while Desktop holds its tunnel.
            let windows = node["windows"] as? [[String: Any]] ?? []
            var host = windows.first(where: { $0["ssh"] == nil }) ?? windows.first ?? [:]
            let hostID = host["hostId"] as? String
            // A machine with no window keeps its record's id: links to it name This Mac anyway.
            guard let id = hostID ?? (isMachine ? nodeID : nil) else { return nil }
            host["id"] = id
            host["label"] = node["name"]
            if isMachine { host["nodeID"] = nodeID }
            let mine = hostID.flatMap { ((secrets[nodeID] as? [String: Any])?["windows"] as? [String: Any])?[$0] as? [String: Any] }
            return host.merging(mine ?? [:]) { _, secret in secret }
        }
    }

    /// The password Desktop's own server asks browsers and phones for.
    static func uiPassword(from file: URL = settingsFile) -> String? {
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return uiPassword(in: root)
    }

    private static func uiPassword(in root: [String: Any]) -> String? {
        (root["desktopUiPassword"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A model as the server's catalog lists it.
struct CatalogModel: Equatable, Sendable {
    let name: String
    /// The context window and the output limit, in tokens; 0 when unknown.
    var context = 0
    var output = 0

    /// How full the window is at `tokens`, as OpenChamber shows it: against
    /// the window less the room it keeps for output, which is at most 32k.
    func contextShare(of tokens: Int) -> Double? {
        guard context > 0 else { return nil }
        let reserve = min(output > 0 ? output : 32_000, 32_000, context)
        return min(1, Double(tokens) / Double(max(context - reserve, 1)))
    }
}

/// The lines and files a turn changed.
struct TurnDiff: Equatable, Sendable, Codable {
    var files = 0
    var additions = 0
    var deletions = 0
    /// The files' names, for saying what an undo puts back.
    var names: [String] = []

    var isEmpty: Bool { files == 0 }

    init(files: Int = 0, additions: Int = 0, deletions: Int = 0, names: [String] = []) {
        self.files = files
        self.additions = additions
        self.deletions = deletions
        self.names = names
    }

    /// One `FileDiffInfo` per file, as `session.diff` returns them.
    init(files: [[String: Any]]) {
        self.files = files.count
        additions = files.compactMap { ($0["additions"] as? NSNumber)?.intValue }.reduce(0, +)
        deletions = files.compactMap { ($0["deletions"] as? NSNumber)?.intValue }.reduce(0, +)
        names = files.compactMap { ($0["file"] as? String).map { ($0 as NSString).lastPathComponent } }
    }
}

/// Fetched only while reading a turn. Patches never enter the saved daily totals.
struct FileChange: Sendable, Equatable {
    let path: String
    let additions: Int
    let deletions: Int
    let patch: String
    let truncated: Bool

    init(_ file: [String: Any]) throws {
        guard let path = file["file"] as? String, !path.isEmpty else { throw OpenChamberError.invalidResponse }
        self.path = path
        additions = file["additions"] as? Int ?? 0
        deletions = file["deletions"] as? Int ?? 0
        let source = file["patch"] as? String ?? ""
        let preview = source.prefix(32_768)
        patch = String(preview)
        truncated = preview.endIndex != source.endIndex || file["more"] as? Bool == true
    }
}

struct QuotaWindow: Equatable, Sendable, Identifiable {
    var id: String { "\(model ?? "").\(name)" }
    /// OpenChamber's key for the window: `5h`, `7d`, `extra_usage`, …
    let name: String
    /// Set for a window that limits one model, such as Claude's weekly Fable limit.
    var model: String? = nil
    let usedPercent: Double?
    let windowSeconds: Double?
    let resetAt: Date?
    /// What a window without a percentage shows instead, such as a credit balance.
    var valueLabel: String? = nil

    /// Where usage would be by now if it were spread evenly over the window,
    /// and when it runs out at the rate so far, if that comes before the reset.
    /// Nil without a length and a reset, and in a window's first 3%, where a
    /// rate says nothing yet (CodexBar's threshold).
    func pace(at now: Date) -> UsagePace? {
        guard let used = usedPercent, let length = windowSeconds, length > 0, let resetAt else { return nil }
        let elapsed = length - resetAt.timeIntervalSince(now)
        let fraction = min(1, elapsed / length)
        guard fraction >= 0.03 else { return nil }
        guard used < 100 else { return UsagePace(expected: fraction * 100, runsOut: now) }
        let runsOut = used > 0 ? now.addingTimeInterval((100 - used) * elapsed / used) : nil
        return UsagePace(expected: fraction * 100, runsOut: runsOut.flatMap { $0 < resetAt ? $0 : nil })
    }
}

struct UsagePace: Equatable, Sendable {
    /// Percent of the window used if usage were even, 0 through 100.
    let expected: Double
    /// Set when the window runs dry before it resets.
    let runsOut: Date?
}

struct ProviderQuota: Equatable, Sendable, Identifiable {
    /// Unique across servers.
    let id: String
    /// OpenChamber's provider id, which picks the icon and colour.
    let provider: String
    let name: String
    let plan: String?
    /// The machine label; omitted for a lone local server.
    var server: String? = nil
    /// The id of the server it was read from, with `server`.
    var serverID: String? = nil
    /// Account-wide windows first, shortest first, then each model's.
    let windows: [QuotaWindow]

    /// The window closest to running out.
    var tightest: QuotaWindow? { windows.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) } }
    /// What is left of the tightest window, the number Agents puts under its ring.
    var percentLeft: Double? {
        windows.compactMap(\.usedPercent).max().map { max(0, 100 - $0) }
    }

    /// What goes under the ring: "93% left", or a plan's own word for it
    /// ("Unlimited") when no window has a percentage.
    var caption: String {
        if let left = percentLeft { return "\(Int(left.rounded()))% left" }
        return windows.compactMap(\.valueLabel).first ?? "–"
    }

    /// The pace of the window the ring shows.
    func pace(at now: Date) -> UsagePace? { tightest?.pace(at: now) }

    /// Copilot's add-on can mirror its plan. Equal numbers alone don't identify an account.
    static func distinct(_ quotas: [ProviderQuota]) -> [ProviderQuota] {
        quotas.filter { quota in
            quota.provider != "github-copilot-addon" || !quotas.contains {
                $0.provider == "github-copilot" && $0.server == quota.server && $0.windows == quota.windows
            }
        }
    }
}

/// One frame of the global event stream, already lifted out of JSON.
enum EventFrame: Sendable {
    /// The server is streaming. `replayReset` means the cursor we sent was
    /// gone, so anything missed has to come from a fresh seed.
    case ready(replayReset: Bool)
    case event(ActivityEvent?, eventID: String?)
    /// This Mac's hub joined, lost or re-read a machine's stream, or settled
    /// what its sessions wait on: statuses and lists have to be read again.
    /// `at` is when it came in: a read that started after it answers it.
    case resync(eventID: String?, at: Date)
}

actor OpenChamberClient {
    nonisolated let server: ChamberServer
    nonisolated let route: Route
    private let session: URLSession

    init(server: ChamberServer, route: Route) {
        self.server = server
        self.route = route
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    /// A URLSession keeps its sockets until it is told to let go, and every
    /// reconnect makes a client.
    deinit { session.finishTasksAndInvalidate() }

    /// `GET /health` answers without auth, so this is how the droplet waits
    /// for a server to come up without spending a token on it.
    static func isReachable(_ baseURL: URL) async -> Bool {
        var request = URLRequest(url: baseURL.appending(path: "health"))
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return body["status"] as? String == "ok"
    }

    /// Trades the UI password for a 7-day client token, the way the phone app
    /// signs in. `dedupeKey` makes each new one replace the droplet's last in
    /// OpenChamber's device list. Ephemeral, so the session cookie it also sets
    /// stays out of Droppy's cookie jar.
    static func issueToken(at baseURL: URL, password: String) async throws -> String {
        var request = URLRequest(url: baseURL.appending(path: "auth/session"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "password": password, "trustDevice": true, "issueClientToken": true,
            "clientLabel": "Droppy", "clientKind": "droppy", "dedupeKey": "droppy-openchamber-droplet",
        ])
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw OpenChamberError.unauthorized }
        guard status == 200 else { throw OpenChamberError.http(status) }
        guard let token = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["clientToken"] as? String,
              !token.isEmpty else { throw OpenChamberError.invalidResponse }
        return token
    }

    // MARK: Activity

    /// Leaves out what a server that is a hub (OpenChamber 2.9's Machines)
    /// merges in from its machines. This Mac's hub keeps them: it is the one
    /// feed of its machines' sessions here.
    private var scope: [URLQueryItem] { server.isLocal ? [] : [URLQueryItem(name: "origin", value: "own")] }

    /// A hub shows a machine's folders as `/nodes/<machine>/<path>`.
    private static func isOnMachine(_ directory: String) -> Bool { directory.hasPrefix("/nodes/") }

    func seed() async throws -> ActivityEvent {
        guard let body = try await json("GET", "api/sessions/status", query: scope) as? [String: Any] else { throw OpenChamberError.invalidResponse }
        return ActivityWire.seed(from: body, now: Date())
    }

    /// The most recent sessions across every project, for titles and parents,
    /// and the machines of this Mac's hub as it sees them. The hub gives its
    /// machines at most half a page, so it is asked for two.
    func recentSessions() async throws -> (sessions: [SessionInfo], machines: [MachineMark]) {
        let limit = URLQueryItem(name: "limit", value: server.isLocal ? "200" : "100")
        return Self.sessionList(from: try await json("GET", "api/session", query: [limit] + scope))
    }

    static func sessionList(from body: Any?) -> (sessions: [SessionInfo], machines: [MachineMark]) {
        let body = body as? [String: Any]
        return ((body?["data"] as? [[String: Any]] ?? []).compactMap(ActivityWire.session(from:)),
                (body?["nodes"] as? [[String: Any]] ?? []).compactMap(MachineMark.init))
    }

    /// This Mac's hub's machines as its Settings list them: when each was last
    /// seen and why it last could not be reached, which the session list leaves out.
    func machines() async throws -> [MachineMark] {
        let body = try await json("GET", "api/openchamber/nodes") as? [String: Any]
        return (body?["nodes"] as? [[String: Any]] ?? []).compactMap(MachineMark.init)
    }

    func session(id: String, directory: String? = nil) async throws -> SessionInfo? {
        let body = try await json("GET", "api/session/\(id.urlPathEncoded)", directory: directory) as? [String: Any]
        guard let info = (body?["data"] as? [String: Any]).flatMap(ActivityWire.session(from:)) else { return nil }
        return !server.isLocal && Self.isOnMachine(info.directory) ? nil : info
    }

    /// The catalog's models (`Opus 5.5` and its window), keyed `provider/model`
    /// the way a session records its model. `GET /api/model` is read through a
    /// project; asked without one, OpenCode would start a location of its own.
    func models(directory: String) async throws -> [String: CatalogModel] {
        Self.models(from: try await json("GET", "api/model", directory: directory))
    }

    static func models(from body: Any?) -> [String: CatalogModel] {
        ((body as? [String: Any])?["data"] as? [[String: Any]] ?? []).reduce(into: [:]) { models, model in
            guard let provider = model["providerID"] as? String, let id = model["id"] as? String,
                  let name = model["name"] as? String, !name.isEmpty else { return }
            let limit = model["limit"] as? [String: Any]
            models["\(provider)/\(id)"] = CatalogModel(
                name: name,
                context: (limit?["context"] as? NSNumber)?.intValue ?? 0,
                output: (limit?["output"] as? NSNumber)?.intValue ?? 0
            )
        }
    }

    /// What a turn changed: `GET /api/session/:id/diff?from=` the user message
    /// that started it, which OpenCode answers with every file since.
    func turnDiff(sessionID: String, from promptID: String, directory: String?) async throws -> TurnDiff {
        try await TurnDiff(files: diffFiles(sessionID: sessionID, from: promptID, directory: directory))
    }

    func changes(sessionID: String, from promptID: String, directory: String?) async throws -> (TurnDiff, [FileChange]) {
        let files = try await diffFiles(sessionID: sessionID, from: promptID, directory: directory)
        return (TurnDiff(files: files), try files.map(FileChange.init))
    }

    private func diffFiles(sessionID: String, from promptID: String, directory: String?) async throws -> [[String: Any]] {
        let body = try await json("GET", "api/session/\(sessionID.urlPathEncoded)/diff",
                                  query: [URLQueryItem(name: "from", value: promptID)], directory: directory)
        guard let files = (body as? [String: Any])?["data"] as? [[String: Any]] else { throw OpenChamberError.invalidResponse }
        return files
    }

    /// The latest message the user sent the session, which its current or
    /// last turn answers: its id and what it said.
    func lastPrompt(sessionID: String, directory: String?) async throws -> (id: String, text: String)? {
        let body = try await json("GET", "api/session/\(sessionID.urlPathEncoded)/message",
                                  query: [URLQueryItem(name: "limit", value: "1"), URLQueryItem(name: "order", value: "desc"),
                                          URLQueryItem(name: "type", value: "user")], directory: directory)
        guard let message = ((body as? [String: Any])?["data"] as? [[String: Any]])?.first,
              let id = message["id"] as? String, let text = message["text"] as? String else { return nil }
        return (id, text)
    }

    private func messagePage(sessionID: String, directory: String?, assistantOnly: Bool = false,
                             cursor: String? = nil) async throws -> (messages: [[String: Any]], next: String?) {
        var query = [URLQueryItem(name: "limit", value: "50"),
                     cursor.map { URLQueryItem(name: "cursor", value: $0) } ?? URLQueryItem(name: "order", value: "desc")]
        if assistantOnly { query.append(URLQueryItem(name: "type", value: "assistant")) }
        let body = try await json("GET", "api/session/\(sessionID.urlPathEncoded)/message", query: query, directory: directory) as? [String: Any]
        guard let messages = body?["data"] as? [[String: Any]] else { throw OpenChamberError.invalidResponse }
        return (messages, (body?["cursor"] as? [String: Any])?["next"] as? String)
    }

    /// A long turn's prompt may be beyond the first page of messages.
    func turn(sessionID: String, directory: String?) async throws -> RecoveredTurn {
        let messages = try await messagePage(sessionID: sessionID, directory: directory).messages
        var turn = ActivityWire.turn(from: messages, sessionID: sessionID)
        if turn.promptID == nil, let (id, text) = try await lastPrompt(sessionID: sessionID, directory: directory) {
            turn.promptID = id
            turn.prompt = text
        }
        return turn
    }

    /// Project names by id, which name OpenCode's worktrees; a machine's
    /// through this Mac's hub when `directory` is one of its folders.
    func projects(directory: String? = nil) async throws -> [String: String] {
        let body = try await json("GET", "api/project", directory: directory)
        return ActivityWire.projectNames(from: body as? [[String: Any]] ?? (body as? [String: Any])?["data"] as? [[String: Any]] ?? [])
    }

    /// The branch a project is on, from `GET /api/vcs`; nil outside git.
    func branch(directory: String) async throws -> String? {
        let body = try await json("GET", "api/vcs", directory: directory) as? [String: Any]
        return ((body?["data"] as? [String: Any])?["branch"] as? [String: Any])?["current"] as? String
    }

    func laterPages() async throws -> [PendingForm] {
        let body = try await json("GET", "api/openchamber/render/later") as? [String: Any]
        guard let rows = body?["pages"] as? [[String: Any]] else { throw OpenChamberError.invalidResponse }
        return PendingForm.laterPages(rows)
    }

    func renderedPage(_ page: PendingForm, recentOnly: Bool = false) async throws -> PendingForm? {
        // shortcut: cap deferred history at 200 messages until the server lists question titles.
        var cursor: String?
        for _ in 0..<(page.source == .later && !recentOnly ? 4 : 1) {
            try Task.checkCancellation()
            let (messages, next) = try await messagePage(sessionID: page.sessionID, directory: page.directory,
                                                         assistantOnly: true, cursor: cursor)
            if let form = page.rendered(in: messages) { return form }
            guard let next, !next.isEmpty, next != cursor, !messages.isEmpty else { break }
            cursor = next
        }
        return nil
    }

    func answer(_ form: PendingForm, with answers: QuestionAnswers) async throws {
        guard form.canAnswer, answers.ready(for: form) else { throw OpenChamberError.invalidResponse }
        let path = "api/session/\(form.sessionID.urlPathEncoded)"
        switch form.source {
        case .form:
            _ = try await json("POST", "\(path)/form/\(form.id.urlPathEncoded)/reply", directory: form.directory,
                               body: ["answer": answers.formValues(form)])
        case .page, .later:
            if let runID = form.workflowID, let field = form.fields.first {
                _ = try await json("POST", "api/openchamber/workflows/\(runID.urlPathEncoded)/answer",
                                   directory: form.directory, body: answers.workflowBody(field))
            } else {
                _ = try await json("POST", "api/openchamber/render/answer", directory: form.directory, body: answers.pageBody(form))
            }
        case .reply, .lead:
            if form.source == .lead {
                guard let current = try await session(id: form.sessionID)?.links.question,
                      current.id == form.id, current.fields == form.fields else { throw OpenChamberError.questionChanged }
            } else {
                // Unlike a form reply, a synthetic input would resume even a newer turn.
                let messages = try await messagePage(sessionID: form.sessionID, directory: form.directory).messages
                guard ActivityWire.turn(from: messages, sessionID: form.sessionID).replyForm?.id == form.id else {
                    throw OpenChamberError.questionChanged
                }
            }
            let keys = form.fields.compactMap { field -> String? in
                guard let at = field.leadRevision, !answers.values(for: field).isEmpty else { return nil }
                return "\(field.key)@\(at)"
            }
            func record(_ change: String) async throws {
                guard !keys.isEmpty else { return }
                let input: [String: Any] = ["sessionId": form.sessionID, change: keys]
                _ = try await json("POST", "api/openchamber/control", directory: form.directory,
                                   body: ["action": "lead.answer", "input": input])
            }
            try await record("add")
            do {
                _ = try await json("POST", "\(path)/synthetic", directory: form.directory, body: answers.syntheticBody(form))
            } catch {
                try? await record("remove")
                throw error
            }
        }
    }

    /// Sends the session a message. `queue` waits for a running turn to end
    /// instead of steering it; `files` are `file://` URIs on the server's disk.
    func prompt(sessionID: String, text: String, files: [URL] = [], queue: Bool, directory: String?) async throws {
        var body: [String: Any] = ["text": text]
        if !files.isEmpty { body["files"] = files.map { ["uri": $0.absoluteString, "name": $0.lastPathComponent] } }
        if queue { body["delivery"] = "queue" }
        _ = try await json("POST", "api/session/\(sessionID.urlPathEncoded)/prompt", directory: directory, body: body)
    }

    /// The workflow runs started from these projects (`GET /api/openchamber/workflows`
    /// lists by directory, at most 100 of them).
    func workflows(directories: [String]) async throws -> [WorkflowRun] {
        guard !directories.isEmpty else { return [] }
        let query = directories.prefix(100).map { URLQueryItem(name: "directory", value: $0) }
        let body = try await json("GET", "api/openchamber/workflows", query: query) as? [String: Any]
        return (body?["runs"] as? [[String: Any]] ?? []).compactMap(ActivityWire.workflowRun)
    }

    /// `approve`, `decline` or `stop` a workflow run; the body is ignored.
    /// `directory` sends it through this Mac's hub to the machine that runs it.
    func workflow(_ runID: String, _ action: String, directory: String? = nil) async throws {
        _ = try await json("POST", "api/openchamber/workflows/\(runID.urlPathEncoded)/\(action)", directory: directory)
    }

    /// A new session in `directory`, on the server's default agent and model.
    func createSession(directory: String) async throws -> SessionInfo? {
        let body = try await json("POST", "api/session", directory: directory, body: ["location": ["directory": directory]]) as? [String: Any]
        return ((body?["data"] as? [String: Any]) ?? body).flatMap(ActivityWire.session(from:))
    }

    /// Hides `messageID` and everything after it and rolls their file changes
    /// back. The next prompt makes it final; ``clearRevert`` brings it all back.
    func stageRevert(sessionID: String, to messageID: String, directory: String?) async throws {
        _ = try await json("POST", "api/session/\(sessionID.urlPathEncoded)/revert/stage", directory: directory,
                           body: ["messageID": messageID, "files": true])
    }

    func clearRevert(sessionID: String, directory: String?) async throws {
        _ = try await json("DELETE", "api/session/\(sessionID.urlPathEncoded)/revert", directory: directory)
    }

    /// The permission mode OpenChamber holds for a session: `ask`, `safety` or
    /// `auto`, nil when none was set and it follows its parent or `ask`.
    func autoAcceptMode(sessionID: String, directory: String?) async throws -> String? {
        try Self.permissionMode(in: await json("GET", "api/permission-auto-accept", directory: Self.autoAcceptScope(directory).header),
                                sessionID: sessionID)
    }

    func setAutoAccept(sessionID: String, mode: String, directory: String?) async throws {
        let scope = Self.autoAcceptScope(directory)
        let result = try await json("PUT", "api/permission-auto-accept/sessions/\(sessionID.urlPathEncoded)",
                                    directory: scope.header, body: ["mode": mode, "directory": scope.body])
        _ = try Self.permissionMode(in: result, sessionID: sessionID, expecting: mode)
    }

    /// The hub forwards auto-approval by the header alone and leaves the body
    /// as it is, so a machine's session names its own folder there.
    static func autoAcceptScope(_ directory: String?) -> (header: String?, body: String) {
        guard let directory, let machine = MachinePath.split(directory) else { return (nil, directory ?? "") }
        return (directory, machine.path)
    }

    static func permissionMode(in response: Any?, sessionID: String, expecting requested: String? = nil) throws -> String? {
        guard let modes = (response as? [String: Any])?["modes"] as? [String: String] else { throw OpenChamberError.invalidResponse }
        // A policy can override the requested mode even on a successful PUT.
        if let requested, modes[sessionID] != requested { throw OpenChamberError.invalidResponse }
        guard let mode = modes[sessionID] else { return nil }
        guard ["ask", "safety", "auto"].contains(mode) else { throw OpenChamberError.invalidResponse }
        return mode
    }

    /// One answer from the server's small model, through a project it has open.
    func generate(prompt: String, directory: String) async throws -> String? {
        let body = try await json("POST", "api/experimental/generate", directory: directory, body: ["prompt": prompt]) as? [String: Any]
        return (body?["text"] as? String) ?? ((body?["data"] as? [String: Any])?["text"] as? String)
    }

    /// `decision` is OpenCode's `once`, `always` or `reject`.
    func reply(to permission: PendingPermission, decision: String) async throws {
        _ = try await json(
            "POST",
            "api/session/\(permission.sessionID.urlPathEncoded)/permission/\(permission.id.urlPathEncoded)/reply",
            directory: permission.directory,
            body: ["decision": decision]
        )
    }

    func interrupt(sessionID: String, directory: String?) async throws {
        _ = try await json("POST", "api/session/\(sessionID.urlPathEncoded)/interrupt", directory: directory)
    }

    // MARK: Usage

    /// `directory` is `MachinePath.settings` for a machine of this Mac's hub.
    func quotaProviderIDs(directory: String? = nil) async throws -> [String] {
        let body = try await json("GET", "api/quota/providers", directory: directory) as? [String: Any]
        return (body?["providers"] as? [Any] ?? []).compactMap { item in
            if let id = item as? String { return id }
            let record = item as? [String: Any]
            return record?["id"] as? String ?? record?["providerId"] as? String
        }
    }

    func quota(providerID: String, directory: String? = nil) async throws -> ProviderQuota? {
        let body = try await json("GET", "api/quota/\(providerID.urlPathEncoded)", directory: directory) as? [String: Any]
        return body.flatMap { Self.quota(from: $0, providerID: providerID) }
    }

    /// One provider's `GET /api/quota/:id` body, with its per-model windows.
    static func quota(from body: [String: Any], providerID: String) -> ProviderQuota? {
        guard body["ok"] as? Bool == true, let usage = body["usage"] as? [String: Any] else { return nil }
        func windows(_ record: Any?, model: String?) -> [QuotaWindow] {
            ((record as? [String: [String: Any]]) ?? [:])
                .map { name, window in
                    QuotaWindow(
                        name: name,
                        model: model,
                        usedPercent: (window["usedPercent"] as? NSNumber)?.doubleValue,
                        windowSeconds: (window["windowSeconds"] as? NSNumber)?.doubleValue,
                        resetAt: ActivityWire.date(fromMilliseconds: window["resetAt"]),
                        valueLabel: window["valueLabel"] as? String
                    )
                }
                .sorted { ($0.windowSeconds ?? .infinity, $0.name) < ($1.windowSeconds ?? .infinity, $1.name) }
        }
        var all = windows(usage["windows"], model: nil)
        for (model, record) in ((usage["models"] as? [String: [String: Any]]) ?? [:]).sorted(by: { $0.key < $1.key }) {
            all += windows(record["windows"], model: model)
        }
        guard !all.isEmpty else { return nil }
        return ProviderQuota(
            id: providerID,
            provider: providerID,
            name: body["providerName"] as? String ?? providerID,
            plan: body["planLabel"] as? String,
            windows: all
        )
    }

    // MARK: Event stream

    /// The global event WebSocket. The upgrade does not read the bearer
    /// header, so each connection mints a 60-second URL token first.
    func events(after lastEventID: String?) async throws -> AsyncThrowingStream<EventFrame, Error> {
        guard let minted = try await json("POST", "auth/url-token") as? [String: Any],
              let urlToken = minted["token"] as? String else { throw OpenChamberError.invalidResponse }
        let query = [URLQueryItem(name: "oc_url_token", value: urlToken)]
            + (lastEventID.map { [URLQueryItem(name: "lastEventId", value: $0)] } ?? [])

        let baseURL: URL
        switch route {
        case let .relay(tunnel):
            // The host opens the socket on its own loopback, with its own origin.
            var components = URLComponents()
            components.queryItems = query
            return Self.frames(from: try await tunnel.webSocket(path: "/api/global/event/ws", query: components.percentEncodedQuery ?? ""),
                               keepsMachines: server.isLocal)
        case let .direct(url):
            baseURL = url
        }

        var components = URLComponents(url: baseURL.appending(path: "api/global/event/ws"), resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        components.queryItems = query

        // The upgrade is refused without an Origin matching the server's own
        // host (`isRequestOriginAllowed`), and URLSession sends none.
        var request = URLRequest(url: components.url!)
        for (name, value) in server.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(baseURL.origin, forHTTPHeaderField: "Origin")
        let task = session.webSocketTask(with: request)
        // A tool's output rides in its success event; the default 1 MB cap
        // would drop the connection on one large read.
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()

        let texts = AsyncThrowingStream<String, Error> { continuation in
            let reader = Task {
                do {
                    while !Task.isCancelled {
                        if case let .string(text) = try await task.receive() { continuation.yield(text) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                task.cancel(with: .goingAway, reason: nil)
            }
        }
        return Self.frames(from: texts, keepsMachines: server.isLocal)
    }

    /// OpenChamber's own UI stream, `GET /api/openchamber/events` (SSE): the
    /// only place it sends scheduled-task runs and tracked PR states. Nil on a
    /// relay route, whose tunnel carries requests and WebSockets but no
    /// streamed response.
    func uiEvents() async throws -> AsyncThrowingStream<UIEvent, Error>? {
        guard case let .direct(baseURL) = route else { return nil }
        var request = URLRequest(url: baseURL.appending(path: "api/openchamber/events"))
        for (name, value) in server.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // The REST session gives up after 10 idle seconds; the stream's heartbeat is every 25.
        let streamSession = URLSession(configuration: .ephemeral)
        let (bytes, response) = try await streamSession.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            streamSession.invalidateAndCancel()
            throw OpenChamberError.invalidResponse
        }
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    // OpenChamber writes each event as one `data:` line of JSON.
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        if let event = UIEvent(sseData: String(line.dropFirst(5))) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                streamSession.invalidateAndCancel()
            }
        }
    }

    /// Asks for the states of these pulls on the UI stream `connectionID`
    /// belongs to; the set replaces the last one. Answers with what is known now.
    func trackPulls(_ pulls: [PullRef], connectionID: String) async throws -> [PullStatus] {
        let items: [[String: Any]] = pulls.map { ["provider": "github", "kind": "pull", "owner": $0.owner, "repo": $0.repo, "number": $0.number] }
        let body = try await json("POST", "api/tracked-items/interest", body: ["connectionId": connectionID, "items": items, "visible": true]) as? [String: Any]
        return (body?["states"] as? [[String: Any]] ?? []).compactMap(PullStatus.init)
    }

    /// The pull requests linked to a session (`session.link`), from its metadata.
    func linkedPulls(sessionID: String, directory: String) async throws -> [PullRef] {
        let body = try await json("GET", "api/openchamber/sessions/\(sessionID.urlPathEncoded)/metadata",
                                  query: [URLQueryItem(name: "directory", value: directory)]) as? [String: Any]
        let openchamber = (body?["metadata"] as? [String: Any])?["openchamber"] as? [String: Any]
        let links = openchamber?["linked_issues"] as? [[String: Any]] ?? []
        return links.filter { $0["kind"] as? String == "pull" }.compactMap { ($0["url"] as? String).flatMap(PullRef.init(url:)) }
    }

    /// A project's scheduled tasks by id, with their names.
    func scheduledTaskNames(projectID: String) async throws -> [String: String] {
        let body = try await json("GET", "api/projects/\(projectID.urlPathEncoded)/scheduled-tasks") as? [String: Any]
        var names: [String: String] = [:]
        for task in body?["tasks"] as? [[String: Any]] ?? [] {
            if let id = task["id"] as? String, let name = task["name"] as? String { names[id] = name }
        }
        return names
    }

    /// OpenChamber puts a heartbeat on the socket every 15 seconds. A socket
    /// whose server went away without closing it, a WSL reboot say, never
    /// errors and `receive()` waits on it forever, so silence this long ends it.
    static let silenceLimit: Duration = .seconds(60)

    static func frames(from texts: AsyncThrowingStream<String, Error>, silenceLimit: Duration = silenceLimit,
                       keepsMachines: Bool = false) -> AsyncThrowingStream<EventFrame, Error> {
        AsyncThrowingStream { continuation in
            let lastHeard = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
            let reader = Task {
                do {
                    for try await text in texts {
                        lastHeard.withLock { $0 = .now }
                        if let frame = frame(from: text, keepsMachines: keepsMachines) { continuation.yield(frame) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let watchdog = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: silenceLimit / 4)
                    if ContinuousClock.now - lastHeard.withLock({ $0 }) > silenceLimit {
                        continuation.finish(throwing: OpenChamberError.silent)
                    }
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                watchdog.cancel()
            }
        }
    }

    /// `keepsMachines`: this Mac's hub, whose machines' events are the droplet's
    /// only word on them. Any other hub's are left to their own feeds.
    static func frame(from text: String, keepsMachines: Bool = false) -> EventFrame? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "ready":
            return .ready(replayReset: object["replayReset"] as? Bool ?? false)
        case "event":
            let eventID = object["eventId"] as? String
            let type = (object["payload"] as? [String: Any])?["type"] as? String
            if keepsMachines, type == "openchamber:node-stream" || type == "openchamber:session-statuses-ready" {
                return .resync(eventID: eventID, at: Date())
            }
            let payload = !keepsMachines && isOnMachine(object["directory"] as? String ?? "") ? nil : object["payload"] as? [String: Any]
            let event = payload.flatMap { ActivityWire.event(from: $0, now: Date()) }
            guard event != nil || eventID != nil else { return nil }
            return .event(event, eventID: eventID)
        default:
            return nil
        }
    }

    // MARK: HTTP

    private func json(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        directory: String? = nil,
        body: [String: Any]? = nil
    ) async throws -> Any? {
        var headers = [
            "Authorization": "Bearer \(server.token)",
            "Accept": "application/json",
        ]
        if let directory {
            // OpenCode scopes a request to a project through this header, and
            // rejects non-ASCII header values unless they are percent-encoded.
            headers["x-opencode-directory"] = directory.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? directory
        }
        let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        if payload != nil { headers["Content-Type"] = "application/json" }

        let status: Int
        let data: Data
        switch route {
        case let .relay(tunnel):
            var components = URLComponents()
            if !query.isEmpty { components.queryItems = query }
            (status, data) = try await tunnel.request(
                method: method, path: "/" + path, query: components.percentEncodedQuery ?? "", headers: headers, body: payload
            )
        case let .direct(baseURL):
            var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
            if !query.isEmpty { components.queryItems = query }
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            for (name, value) in server.headers.merging(headers, uniquingKeysWith: { $1 }) {
                request.setValue(value, forHTTPHeaderField: name)
            }
            request.httpBody = payload
            let (body, response) = try await session.data(for: request)
            guard let code = (response as? HTTPURLResponse)?.statusCode else { throw OpenChamberError.invalidResponse }
            (status, data) = (code, body)
        }
        if status == 401 { throw OpenChamberError.unauthorized }
        guard (200..<300).contains(status) else { throw OpenChamberError.http(status) }
        return data.isEmpty ? nil : try JSONSerialization.jsonObject(with: data)
    }
}

private extension String {
    var urlPathEncoded: String { addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? self }
}

extension URL {
    /// `http://127.0.0.1:4097`: scheme, host and port, as a browser's Origin header.
    var origin: String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host()
        components.port = port
        return components.string ?? absoluteString
    }
}
