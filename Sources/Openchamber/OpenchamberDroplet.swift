//
//  OpenchamberDroplet.swift
//  Openchamber
//

import AppKit
import Combine
import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(OpenchamberPrincipal)
public final class OpenchamberPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { OpenchamberDroplet() }
}

/// OpenChamber's sessions, approvals and plan usage, in the notch, from every
/// server OpenChamber Desktop on this Mac is set up for.
@MainActor
public final class OpenchamberDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in the bundle's Info.plist and `id` in
    /// droplet.json. The loader refuses the bundle if the three disagree.
    public nonisolated static let id: DropletID = "openchamber"

    enum Connection: Equatable {
        /// OpenChamber Desktop's settings were not found, or list no server.
        case noServers
        case offline
        case connecting
        case live
        case failed(String)
    }

    /// One server's slice of everything the droplet shows.
    struct ServerState: Equatable {
        var activity = ActivityState()
        var connection: Connection = .connecting
        var usage: [ProviderQuota] = []
        var usageFetchedAt: Date?
        /// How the current connection reaches the server, for settings.
        var route: String?
        /// The catalog's models, keyed `provider/model`.
        var models: [String: CatalogModel] = [:]
        /// The id of the UI stream open to this server, which PR states are asked for on.
        var uiConnectionID: String?
        /// How this Mac's hub sees a machine whose sessions it lists.
        var mark: MachineMark?
        /// Such a machine's own connection, which brings only what the hub
        /// leaves out; `connection` is the hub's word on it.
        var link: Connection?
    }

    /// What the agents did today, for the widget when nothing is running.
    struct TodayStats: Codable, Equatable {
        /// `2026-10-23`, in this Mac's calendar.
        var day: String
        var turns = 0
        var seconds: TimeInterval = 0
        /// Requests and questions settled, here or in OpenChamber.
        var answered = 0
        var lines = TurnDiff()

        static func key(for date: Date) -> String {
            let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        }
    }

    /// The widget's two pages, switched from its header like Agents' Progress and Usage.
    enum WidgetTab: String, Codable {
        case sessions, usage
    }

    /// Kept from when sessions and usage were two widgets, so the one widget
    /// takes the sessions widget's place on the shelf.
    static let widgetID: ShelfWidgetID = "sessions"

    @Published private(set) var servers: [ChamberServer] = []
    @Published private(set) var serverStates: [String: ServerState] = [:]
    /// Every server's activity merged, recomputed on each change.
    @Published private(set) var state = ActivityState()
    private(set) var requestSince: [String: Date] = [:]
    @Published private(set) var phase: ActivityPhase = .idle
    /// When the notch started waiting on you, for the time its row reads.
    private var waitingSince: Date?
    @Published private(set) var seat: DropletLiveActivitySeat = .none(.idle)
    @Published private(set) var tab: WidgetTab = .sessions
    @Published private(set) var today = TodayStats(day: TodayStats.key(for: Date()))
    /// Each recent day's numbers, by `TodayStats.day`.
    @Published private(set) var days: [String: TodayStats] = [:]
    /// What each session's last finished turn changed, once asked.
    @Published private(set) var turnDiffs: [String: TurnDiff] = [:]
    private struct ResultTarget: Equatable {
        let id: String
        let end: Date
    }
    private var resultHUDs: [String: ResultTarget] = [:]
    /// The session the full-shelf view shows.
    @Published private(set) var focusedSessionID: String?
    private struct Pin: Codable {
        let id: String
        let serverID: String
    }
    @Published private var pin: Pin?
    var pinnedSessionID: String? { pin?.id }
    /// Sessions that look stuck, and how; minutes change once a minute.
    @Published private(set) var stuck: [String: StuckReason] = [:]
    /// Sessions let run without asking, until when.
    @Published private(set) var autoRuns: [String: AutoRun] = [:]
    @Published private(set) var actions: [Action: ActionStatus] = [:]
    @Published private(set) var draft: PromptDraft?
    @Published var draftText = ""
    @Published var answers = QuestionAnswers()
    @Published private(set) var voice: VoiceState = .idle
    /// Commands, messages and errors stay off the notch while this is on.
    @Published private(set) var presenting = false
    @Published private(set) var quietUntil: Date?
    private var quietTimer: Task<Void, Never>?
    /// The pull requests each session is linked to.
    @Published private(set) var sessionPulls: [String: [PullRef]] = [:]
    /// Each tracked pull's state, by `PullRef.key`.
    @Published private(set) var pullStates: [String: PullStatus] = [:]
    /// The scheduled task that started a session, by session id.
    @Published private(set) var scheduledSessions: [String: String] = [:]
    private var scheduledTaskNames: [String: [String: String]] = [:]

    enum StuckReason: Equatable {
        /// Not one event for this long.
        case quiet(minutes: Int)
        /// One call running this long with nothing else moving, a dev server say.
        case stalled(command: String, minutes: Int)
        /// The same call failing again and again.
        case looping(command: String, failures: Int)
    }

    /// A session OpenChamber auto-approves for a while, and the mode it goes back to.
    struct AutoRun: Codable, Equatable {
        let sessionID: String
        let serverID: String
        let directory: String
        var until: Date
        let restore: String
    }

    enum VoiceState: Equatable {
        case idle
        case listening(sessionID: String, text: String)
        /// For a new session in a project, started from the widget's menu.
        case starting(directory: String, serverID: String, text: String)
    }

    /// One turn that ended while you were away.
    struct AwayEntry: Equatable {
        let sessionID: String
        let title: String
        let failed: Bool
        var isUpdate = false
        var headline: String
        var diff: TurnDiff?
    }

    private(set) var host: DropletHost?
    private var clients: [String: OpenChamberClient] = [:]
    private var feeds: [String: Task<Void, Never>] = [:]
    private var usageRefreshes: [String: Task<Void, Never>] = [:]
    private var ticker: AnyCancellable?
    private var serverPoll: AnyCancellable?
    private var sessionLookups: Set<String> = []
    private var announcedPermissions: Set<String> = []
    /// The held reason each permission card was drawn with.
    private var announcedHeld: [String: String] = [:]
    private var announcedWorkflows: Set<String> = []
    private var announcedForms: Set<String> = []
    private var pageLookups: [String: Task<Void, Never>] = [:]
    private var pageDetails: [String: PendingForm] = [:]
    /// Turns that ended while the last Done card was up, so it can say "2 done".
    private var recentTurnEnds: [Date] = []
    private var usageWarnings: Set<String> = []
    /// Words streamed since the last flush, per server and session: a delta
    /// comes per token, and the notch redraws four times a second at most.
    private var pendingText: [String: [String: String]] = [:]
    /// The same for the agent's thinking.
    private var pendingReasoning: [String: [String: String]] = [:]
    /// A hover and the expanded view can both ask for the same turn.
    private var turnLookups: Set<String> = []
    private var textFlush: Task<Void, Never>?
    private var focusPresentation: ExpandedSurfacePresentation?
    /// When each session last sent anything, and last moved a step on. Kept
    /// out of `@Published`: deltas update them per token.
    private var lastHeard: [String: Date] = [:]
    private var lastProgress: [String: Date] = [:]
    private var announcedStuck: Set<String> = []
    /// Sessions whose stuck card was waved off for the rest of their turn.
    private var stuckSnoozed: Set<String> = []
    private var autoRunTasks: [String: Task<Void, Never>] = [:]
    private var actionTasks: [Action: Task<Void, Never>] = [:]
    private var voiceCapture: VoiceCapture?
    private var awayWatcher: AwayWatcher?
    private var clipboardWatcher: ClipboardWatcher?
    private var awayLog: [AwayEntry] = []
    private var newsHUDs: Set<String> = []
    private let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)
    private let lockScreenSubject = CurrentValueSubject<LockScreenStatusEntry?, Never>(nil)
    private let menuBarSubject = CurrentValueSubject<DropletCommandCenterLiveStatus?, Never>(nil)

    // MARK: Lifecycle

    public func activate(host: DropletHost) throws {
        self.host = host
        tab = host.preferences.value(forKey: "tab", default: WidgetTab.sessions)
        presenting = host.preferences.value(forKey: "presenting", default: false)
        pin = host.preferences.value(forKey: "pinnedSession", as: Pin.self)
        if let until = host.preferences.value(forKey: "quietUntil", as: Date.self), until > Date() {
            setQuietUntil(until)
        }
        if let stored = host.preferences.value(forKey: "today", as: TodayStats.self), stored.day == TodayStats.key(for: Date()) {
            today = stored
        }
        days = host.preferences.value(forKey: "days", default: [String: TodayStats]())
        if host.environment.isHarness {
            loadSample()
        } else {
            reloadServers()
            serverPoll = Timer.publish(every: 30, tolerance: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.followDesktop() }
        }
        host.shortcuts.register(id: "approve-oldest", title: "Allow the oldest OpenChamber request once", defaultShortcut: nil) { [weak self] in
            guard let self, let oldest = self.state.permissions.first else { return }
            self.reply(to: oldest, decision: "once")
        }
        host.shortcuts.register(id: "open-waiting", title: "Open the OpenChamber session that needs you", defaultShortcut: nil) { [weak self] in
            guard let self else { return }
            let waiting = self.state.waitingSessionIDs.first ?? self.state.busySessionIDs.first
            if let waiting { self.openSession(waiting) }
        }
        host.shortcuts.register(id: "voice-reply", title: "Talk to the OpenChamber session that needs you", defaultShortcut: nil) { [weak self] in
            self?.toggleVoice()
        }
        host.shortcuts.register(id: "presenting", title: "Hide OpenChamber's commands and messages", defaultShortcut: nil) { [weak self] in
            guard let self else { return }
            self.setPresenting(!self.presenting)
        }
        host.shortcuts.register(id: "focus-mode", title: "Toggle OpenChamber focus for 30 minutes", defaultShortcut: nil) { [weak self] in
            self?.toggleQuiet()
        }
        if !host.environment.isHarness {
            resumeAutoRuns()
            let away = AwayWatcher { [weak self] since in self?.cameBack(awaySince: since) }
            away.start()
            awayWatcher = away
            clipboardWatcher = ClipboardWatcher { [weak self] text in self?.offerCopiedError(text) }
            if offersCopiedErrors { clipboardWatcher?.start() }
        }
        host.log.info("OpenChamber activated")
    }

    public func deactivate() {
        // A session let run must not stay on auto because Droppy quit: hand
        // each back its mode while the clients are still here; the stored
        // runs cover a crash.
        actionTasks.values.forEach { $0.cancel() }
        actionTasks = [:]
        actions = [:]
        cancelDraft()
        autoRunTasks.values.forEach { $0.cancel() }
        autoRunTasks = [:]
        for run in autoRuns.values { endAutoRun(run, quitting: true) }
        stopFeeds()
        serverPoll?.cancel()
        serverPoll = nil
        ticker?.cancel()
        ticker = nil
        quietTimer?.cancel()
        quietTimer = nil
        quietUntil = nil
        for id in ["approve-oldest", "open-waiting", "voice-reply", "presenting", "focus-mode"] { host?.shortcuts.unregister(id: id) }
        voiceCapture?.stop()
        voiceCapture = nil
        awayWatcher?.stop()
        awayWatcher = nil
        clipboardWatcher?.stop()
        clipboardWatcher = nil
        for id in announcedPermissions { host?.hud.dismiss(id: hudID(id)) }
        for id in announcedForms { host?.hud.dismiss(id: formHUDID(id)) }
        for id in announcedStuck { host?.hud.dismiss(id: stuckHUDID(id)) }
        for id in announcedWorkflows { host?.hud.dismiss(id: workflowHUDID(id)) }
        for id in newsHUDs { host?.hud.dismiss(id: id) }
        for id in [Self.doneHUDID, Self.updateHUDID, Self.failedHUDID, Self.voiceHUDID, Self.awayHUDID, Self.clipboardHUDID, Self.undoHUDID] {
            host?.hud.dismiss(id: id)
        }
        resultHUDs = [:]
        if focusPresentation != nil { host?.notchSurface.dismissExpandedSurface(Self.focusSurfaceID) }
        activitySubject.send(nil)
        lockScreenSubject.send(nil)
        menuBarSubject.send(nil)
        host = nil
    }

    // MARK: Settings

    var showsPermissionCards: Bool {
        host?.preferences.value(forKey: "permissionCards", default: true) ?? true
    }

    var warnsAboutUsage: Bool {
        host?.preferences.value(forKey: "usageWarnings", default: true) ?? true
    }

    var showsDoneCards: Bool {
        host?.preferences.value(forKey: "doneCards", default: true) ?? true
    }

    var showsFailureCards: Bool {
        host?.preferences.value(forKey: "failureCards", default: true) ?? true
    }

    var showsQuestionCards: Bool {
        host?.preferences.value(forKey: "questionCards", default: true) ?? true
    }

    var showsStuckCards: Bool {
        host?.preferences.value(forKey: "stuckCards", default: true) ?? true
    }

    var showsNewsCards: Bool {
        host?.preferences.value(forKey: "newsCards", default: true) ?? true
    }

    var showsMenuBarStatus: Bool {
        host?.preferences.value(forKey: "menuBarStatus", default: true) ?? true
    }

    var recapsAway: Bool {
        host?.preferences.value(forKey: "awayRecap", default: true) ?? true
    }

    var writesHeadlines: Bool {
        host?.preferences.value(forKey: "awayHeadlines", default: true) ?? true
    }

    /// Off unless asked for: the pasteboard is the user's.
    var offersCopiedErrors: Bool {
        host?.preferences.value(forKey: "clipboardOffers", default: false) ?? false
    }

    static let defaultQuickReplies = ["Commit it", "Run the tests", "Continue"]

    func quickReplies(for id: String, reviewing: Bool = false) -> [String] {
        guard state.question(for: id) == nil else { return [] }
        let activity = state.activity[id]
        if state.sessions[id]?.isLead == true, activity?.failedAt == nil { return [] }
        let stored = host?.preferences.value(forKey: "quickReplies", default: Self.defaultQuickReplies) ?? Self.defaultQuickReplies
        return Self.replies(stored, failed: activity?.failedAt != nil, diff: turnDiffs[id],
                            testsFailed: activity?.testsFailed == true, reviewing: reviewing)
    }

    /// Older settings save all three slots even when only one was edited.
    static func replies(_ stored: [String], failed: Bool, diff: TurnDiff?, testsFailed: Bool = false, reviewing: Bool = false) -> [String] {
        var automatic = failed ? ["Retry", "Diagnose this", ""]
            : diff?.isEmpty == false ? defaultQuickReplies : ["Summarize", "Next steps?", "Continue"]
        if testsFailed { automatic = ["Fix failing tests", "Diagnose this", "Retry"] }
        if reviewing, !failed, !testsFailed, diff?.isEmpty == false { automatic[2] = "Review changes" }
        return stored.prefix(3).enumerated().compactMap { index, raw in
            let value = raw == defaultQuickReplies[index] ? automatic[index] : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }

    func setPresenting(_ on: Bool) {
        presenting = on
        host?.preferences.setValue(on, forKey: "presenting")
        if on { host?.hud.dismiss(id: Self.clipboardHUDID) }
    }

    func toggleQuiet() {
        setQuietUntil(quietUntil == nil ? Date().addingTimeInterval(30 * 60) : nil)
    }

    func showsActivity(_ phase: ActivityPhase) -> Bool {
        if case .waiting = phase { return true }
        return quietUntil == nil && phase != .idle
    }

    private func setQuietUntil(_ until: Date?) {
        quietTimer?.cancel()
        quietUntil = until
        host?.preferences.setValue(until, forKey: "quietUntil")
        if let until {
            for id in newsHUDs.union([Self.doneHUDID, Self.updateHUDID, Self.failedHUDID, Self.awayHUDID, Self.clipboardHUDID]) {
                host?.hud.dismiss(id: id)
            }
            for id in announcedStuck { host?.hud.dismiss(id: stuckHUDID(id)) }
            recentTurnEnds = []
            awayLog = []
            quietTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.setQuietUntil(nil) }
            }
        }
        publish()
    }

    func setOffersCopiedErrors(_ on: Bool) {
        setPreference(on, forKey: "clipboardOffers")
        on ? clipboardWatcher?.start() : clipboardWatcher?.stop()
    }

    /// The secret a `droppy://droplet/openchamber/…` link needs to act: any
    /// web page can open that scheme, and none of them can know this.
    var linkToken: String {
        if let token = host?.preferences.value(forKey: "linkToken", default: ""), !token.isEmpty { return token }
        let token = (0..<24).map { _ in "abcdefghijkmnopqrstuvwxyz23456789".randomElement()! }.map(String.init).joined()
        host?.preferences.setValue(token, forKey: "linkToken")
        return token
    }

    func select(_ tab: WidgetTab) {
        self.tab = tab
        host?.preferences.setValue(tab, forKey: "tab")
    }

    func setPreference<Value: Codable>(_ value: Value, forKey key: String) {
        host?.preferences.setValue(value, forKey: key)
        objectWillChange.send()
        publish()
    }

    /// Reads OpenChamber Desktop's servers again and reconnects to each.
    func reloadServers() {
        stopFeeds()
        servers = DesktopServers.load()
        serverStates = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, ServerState()) })
        sessionLookups = []
        publish()
        // A machine without a way in of its own is the hub's alone.
        for server in servers where server.canConnect {
            feeds[server.id] = Task { [weak self] in await self?.runFeed(server) }
        }
        host?.log.info("watching \(servers.count) OpenChamber server\(servers.count == 1 ? "" : "s")")
    }

    /// Reloads once Desktop's list of hosts changes: a link that names a host
    /// removed or added again there opens nothing. This Mac is left out, since
    /// a development build keeps rewriting its port and the feed finds it anyway.
    private func followDesktop() {
        let fresh = DesktopServers.load()
        guard !fresh.isEmpty, fresh.filter({ !$0.isLocal }) != servers.filter({ !$0.isLocal }) else { return }
        reloadServers()
    }

    private func stopFeeds() {
        feeds.values.forEach { $0.cancel() }
        pageLookups.values.forEach { $0.cancel() }
        pageLookups = [:]
        pageDetails = [:]
        usageRefreshes.values.forEach { $0.cancel() }
        textFlush?.cancel()
        textFlush = nil
        pendingText = [:]
        pendingReasoning = [:]
        turnLookups = []
        feeds = [:]
        usageRefreshes = [:]
        clients = [:]
    }

    /// The whole droplet's connection, for the widgets: live if any server is.
    var connection: Connection {
        let all = servers.compactMap { serverStates[$0.id]?.connection }
        if all.isEmpty { return .noServers }
        if all.contains(.live) { return .live }
        if all.allSatisfy({ $0 == .offline }) { return .offline }
        return all.first { if case .failed = $0 { return true } else { return false } } ?? .connecting
    }

    /// The machine is part of the account's identity, even for identical quotas.
    var usage: [ProviderQuota] {
        servers.flatMap { server in
            (serverStates[server.id]?.usage ?? []).map { quota in
                guard servers.count > 1 || !server.isLocal else { return quota }
                return ProviderQuota(
                    id: "\(server.id).\(quota.id)", provider: quota.provider, name: quota.name,
                    plan: quota.plan, server: server.label, serverID: server.id, windows: quota.windows
                )
            }
        }
    }

    // MARK: Feeds

    /// Connects, seeds, streams, and starts over when the stream drops. Waits
    /// on `/health` while every direct address is down, which costs no token,
    /// and falls back to the relay when the server has one. A machine of this
    /// Mac's hub is a side link: the hub lists and streams its sessions, and
    /// its own connection takes only what the hub leaves out.
    private func runFeed(_ initial: ChamberServer) async {
        var server = initial
        let isLink = places.viaHub(server.id)
        var backoff: TimeInterval = 2
        var lastEventID: String?
        while !Task.isCancelled {
            var wait = backoff
            do {
                guard let route = try await openRoute(to: server) else {
                    // Desktop may have moved the server since the settings were read.
                    if let moved = await movedServer(server) {
                        server = moved
                        continue
                    }
                    setConnection(.offline, for: server.id)
                    try? await Task.sleep(for: .seconds(15))
                    continue
                }
                defer { if case let .relay(tunnel) = route { Task { await tunnel.close() } } }
                if server.isLocal, server.token.isEmpty, case let .direct(url) = route,
                   let password = DesktopServers.uiPassword() {
                    server.token = try await OpenChamberClient.issueToken(at: url, password: password)
                }
                let client = OpenChamberClient(server: server, route: route)
                let id = server.id
                clients[id] = client
                sessionLookups = sessionLookups.filter { !$0.hasPrefix("\(id) ") }
                if !isLink { serverStates[id]?.route = route.description }
                setConnection(.connecting, for: id)
                // The snapshot is read once the stream is ready, so what happens
                // in between is on the stream; the hub replays nothing without a cursor.
                let stream = try await client.events(after: lastEventID)
                let (frames, feed) = AsyncThrowingStream<EventFrame, Error>.makeStream()
                let forward = Task {
                    do {
                        for try await frame in stream { feed.yield(frame) }
                        feed.finish()
                    } catch {
                        feed.finish(throwing: error)
                    }
                }
                func readAgain(after delay: Duration) -> Task<Void, Never> {
                    Task {
                        try? await Task.sleep(for: delay)
                        if !Task.isCancelled { feed.yield(.resync(eventID: nil, at: Date())) }
                    }
                }
                let uiFeed = Task { [weak self] in await self?.runUIFeed(client, serverID: id) }
                // The hub keeps a machine it reaches only through the relay for five
                // minutes after a list read; reading it every four keeps it.
                let renewal = server.isLocal && servers.contains(where: \.isMachine) ? Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(240))
                        if !Task.isCancelled { feed.yield(.resync(eventID: nil, at: Date())) }
                    }
                } : nil
                var retry: Task<Void, Never>?
                defer {
                    forward.cancel()
                    uiFeed.cancel()
                    renewal?.cancel()
                    retry?.cancel()
                    serverStates[id]?.uiConnectionID = nil
                }
                // shortcut: a feed that fell back to the relay stays on it until
                // the stream drops; it does not probe for the direct address coming back.
                try await Self.follow(frames, read: { connecting in
                    do {
                        let (sessions, complete) = try await resync(client, serverID: id, isLink: isLink, connecting: connecting)
                        retry?.cancel()
                        // A server still settling says so, and is read again shortly.
                        retry = complete ? nil : readAgain(after: .seconds(5))
                        if connecting { readOnConnect(client, server: server, sessions: sessions, isLink: isLink) }
                    } catch {
                        if connecting || error is CancellationError { throw error }
                        host?.log.info("\(server.label): reread failed: \(error.localizedDescription)")
                        retry?.cancel()
                        retry = readAgain(after: .seconds(5))
                    }
                }, take: { frame in
                    switch frame {
                    case .ready:
                        // Only now did the server take the socket: one that
                        // refuses it has to keep backing off.
                        backoff = 2
                        wait = 2
                        setConnection(.live, for: id)
                    case let .event(event, eventID):
                        if let eventID { lastEventID = eventID }
                        if let event, !isLink || event.hubLeavesOut { apply(event, from: id) }
                    case let .resync(eventID, _):
                        if let eventID { lastEventID = eventID }
                    }
                })
            } catch OpenChamberError.unauthorized {
                // OpenChamber Desktop renews its tokens: take the current one.
                // One the droplet issued itself (fresh has none) is issued
                // again after the backoff, never in a tight loop.
                if let fresh = DesktopServers.load().first(where: { $0.id == server.id }), fresh.token != server.token {
                    server = fresh
                    if !fresh.token.isEmpty { continue }
                } else {
                    setConnection(.failed(OpenChamberError.unauthorized.localizedDescription), for: server.id)
                    wait = 60
                }
            } catch let error as RelayError where error.isDuplicateClient {
                // The relay gave this device's leg to another client. Taking it
                // back at once would drop that one in turn, so stand aside.
                setConnection(.failed(error.localizedDescription), for: server.id)
                wait = 600
            } catch is CancellationError {
                return
            } catch {
                setConnection(.failed(error.localizedDescription), for: server.id)
                host?.log.error("\(server.label): event stream ended: \(error.localizedDescription)")
            }
            try? await Task.sleep(for: .seconds(wait))
            backoff = min(backoff * 2, 60)
        }
    }

    /// Where an unreachable server went: the settings file's addresses when they
    /// changed, else, for this Mac, the port the running Desktop serves on,
    /// whatever the file says.
    private func movedServer(_ server: ChamberServer) async -> ChamberServer? {
        if let fresh = DesktopServers.load().first(where: { $0.id == server.id }), fresh != server {
            return fresh
        }
        guard server.isLocal else { return nil }
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopLinks.bundleID).map(\.processIdentifier)
        for pid in pids {
            let ports = await DesktopServers.listeningPorts(of: pid)
            for port in ports {
                guard let url = URL(string: "http://127.0.0.1:\(port)"), !server.directURLs.contains(url),
                      await OpenChamberClient.isReachable(url) else { continue }
                host?.log.info("This Mac answers on port \(port), not where Desktop's settings say")
                var moved = server
                moved.directURLs = [url]
                return moved
            }
        }
        return nil
    }

    /// The first direct address that answers `/health`, else a relay tunnel
    /// with its handshake done, else nil when the server is unreachable.
    private func openRoute(to server: ChamberServer) async throws -> Route? {
        for url in server.directURLs where await OpenChamberClient.isReachable(url) {
            return .direct(url)
        }
        guard let relay = server.relay else { return nil }
        let tunnel = RelayTunnel(config: relay)
        do {
            try await tunnel.connect(appVersion: "droplet-\(host?.environment.appVersion ?? "unknown")")
        } catch {
            await tunnel.close()
            throw error
        }
        return .relay(tunnel)
    }

    /// Takes a server's frames in order, and reads its snapshot when the stream
    /// is ready and when a frame asks for it. Frames that come in during a read
    /// wait behind it and land on top of it, and the signals that came in
    /// during one read get one more read between them, not one each.
    static func follow(
        _ frames: AsyncThrowingStream<EventFrame, Error>,
        read: (_ connecting: Bool) async throws -> Void,
        take: (EventFrame) -> Void
    ) async throws {
        var lastRead = Date.distantPast
        for try await frame in frames {
            if case .ready = frame {
                lastRead = Date()
                try await read(true)
            }
            take(frame)
            if case let .resync(_, at) = frame, at > lastRead {
                lastRead = Date()
                try await read(false)
            }
        }
    }

    /// What a new connection reads once, after its first snapshot.
    private func readOnConnect(_ client: OpenChamberClient, server: ChamberServer, sessions: [SessionInfo], isLink: Bool) {
        let id = server.id
        // A run waiting for approval says nothing until it changes. The hub
        // lists This Mac's runs only, and one folder of a machine's beside
        // them is refused: each machine's own connection asks for its own.
        let directories = Array(Set(sessions.map(\.directory).filter { !$0.isEmpty && MachinePath.split($0) == nil }))
        Task { [weak self] in
            guard let runs = try? await client.workflows(directories: directories), let self, clients[id] === client else { return }
            apply(.workflowsListed(runs), from: id)
        }
        if !isLink {
            // Turns already running have steps and words the stream will not repeat.
            for (session, activity) in serverStates[id]?.activity.activity ?? [:] where activity.isBusy {
                lookUpTurn(forSession: session)
            }
            // OpenCode reads its catalog through a project; the most recent
            // session's is one it has open. Without it, sessions show model ids.
            if let directory = sessions.first(where: { MachinePath.split($0.directory) == nil })?.directory, !directory.isEmpty {
                Task { [weak self] in
                    guard let models = try? await client.models(directory: directory), let self, clients[id] === client else { return }
                    serverStates[id]?.models = models
                }
            }
            Task { [weak self] in
                guard let names = try? await client.projects(), let self, clients[id] === client else { return }
                serverStates[id]?.activity.learnProjects(names)
                publish()
            }
        }
        for runner in [id] + (server.isLocal ? servers.filter { places.viaHub($0.id) }.map(\.id) : []) {
            refreshUsage(on: runner, ifOlderThan: 60)
        }
    }

    /// Reads what the server lists and what waits on it, and whether that was
    /// all of it. A side link takes only its pages, and lists its sessions
    /// for the folders its workflow runs are asked for by.
    private func resync(_ client: OpenChamberClient, serverID: String, isLink: Bool, connecting: Bool) async throws -> (sessions: [SessionInfo], complete: Bool) {
        let seed = try await client.seed()
        try ensureCurrent(client, serverID)
        guard case let .seeded(busy, _, _, pages, complete) = seed else { throw OpenChamberError.invalidResponse }
        // A snapshot can catch up with a page missing from history on its first read.
        for page in pages + (serverStates[serverID]?.activity.laterPages ?? [])
            where pageDetails[page.requestID]?.canAnswer == false {
            pageDetails[page.requestID] = nil
        }
        guard isLink else {
            apply(seed, from: serverID)
            // Nothing could be heard before the feed connected: a turn already
            // running when it did starts its quiet clock now, not at the turn's start.
            if connecting { for id in busy.keys { lastHeard[id] = Date() } }
            let sessions = try await listSessions(client, serverID: serverID)
            if serverID == ChamberServer.localID { loadMachineCatalogs(client, sessions: sessions) }
            return (sessions, complete)
        }
        apply(.pagesListed(pages), from: serverID)
        let sessions = try await client.recentSessions().sessions
        try ensureCurrent(client, serverID)
        return (sessions, true)
    }

    /// A read that outlived its connection lands nowhere.
    private func ensureCurrent(_ client: OpenChamberClient, _ serverID: String) throws {
        try Task.checkCancellation()
        guard clients[serverID] === client else { throw CancellationError() }
    }

    /// Each machine's model names and project names, read through the hub
    /// in one of its folders, once it has answered.
    private func loadMachineCatalogs(_ hub: OpenChamberClient, sessions: [SessionInfo]) {
        let hubID = ChamberServer.localID
        for machine in servers where places.viaHub(machine.id) && serverStates[machine.id]?.models.isEmpty == true {
            guard let node = machine.nodeID,
                  let directory = sessions.first(where: { MachinePath.split($0.directory)?.nodeID == node })?.directory else { continue }
            Task { [weak self] in
                guard let models = try? await hub.models(directory: directory), !models.isEmpty,
                      let self, clients[hubID] === hub else { return }
                serverStates[machine.id]?.models = models
                guard let names = try? await hub.projects(directory: directory), clients[hubID] === hub else { return }
                serverStates[hubID]?.activity.learnProjects(names)
                publish()
            }
        }
    }

    /// A session missing from the first page may still have a lead or deferred
    /// question, or it may have been archived while the feed was disconnected.
    private func listSessions(_ client: OpenChamberClient, serverID: String) async throws -> [SessionInfo] {
        let readsMachines = serverID == ChamberServer.localID && servers.contains { places.viaHub($0.id) }
        async let details: [MachineMark]? = readsMachines ? (try? await client.machines()) : nil
        let (sessions, marks) = try await client.recentSessions()
        let machines = await details
        try ensureCurrent(client, serverID)
        var asking = Set(serverStates[serverID]?.activity.leadQuestions.map(\.sessionID) ?? [])
        for page in state.laterPages where serverStates[serverID]?.activity.sessions[page.sessionID] != nil {
            asking.insert(page.sessionID)
        }
        for id in asking.subtracting(sessions.map(\.id)) {
            let directory = serverStates[serverID]?.activity.sessions[id]?.directory
            Task { [weak self] in
                let result: Result<SessionInfo?, Error>
                do { result = .success(try await client.session(id: id, directory: directory)) } catch { result = .failure(error) }
                guard let self, clients[serverID] === client, let event = Self.sessionCheck(result, id: id) else { return }
                apply(event, from: serverID)
            }
        }
        apply(.sessionsListed(sessions), from: serverID)
        if serverID == ChamberServer.localID {
            for machine in servers where places.viaHub(machine.id) {
                // The machine's deferred pages can arrive before the hub connects.
                lookUpUnknownSessions(on: machine.id)
                let mark = marks.first { $0.nodeID == machine.nodeID }?.adding(machines?.first { $0.nodeID == machine.nodeID })
                serverStates[machine.id]?.mark = mark
                serverStates[machine.id]?.route = mark?.routeDescription
                setConnection(mark?.connection ?? .offline, for: machine.id, fromHub: true)
            }
            publish()
        }
        // A pin can outlive the server's first page. Only ask the server that lists it.
        let pinned = pin.map { places.viaHub($0.serverID) ? ChamberServer.localID : $0.serverID }
        if let pin, pinned == serverID, !sessions.contains(where: { $0.id == pin.id }) {
            Task { [weak self] in
                guard let session = try? await client.session(id: pin.id), let self,
                      clients[serverID] === client, pinnedSessionID == pin.id else { return }
                apply(.sessionsListed([session]), from: serverID)
            }
        }
        return sessions
    }

    /// What the server's word on a session missing from its page means: gone
    /// only when it has no such session; still asking when it cannot say.
    nonisolated static func sessionCheck(_ result: Result<SessionInfo?, Error>, id: String) -> ActivityEvent? {
        switch result {
        case let .success(info): info.map { .sessionsListed([$0]) }
        case .failure(OpenChamberError.http(404)): .sessionChanged(SessionChange(sessionID: id, isArchived: true))
        case .failure: nil
        }
    }

    /// A machine of this Mac's hub is as live as the hub says: its own
    /// connection is the side link, and while the hub is down so is the machine.
    private func setConnection(_ connection: Connection, for serverID: String, fromHub: Bool = false) {
        if places.viaHub(serverID), !fromHub {
            guard serverStates[serverID]?.link != connection else { return }
            serverStates[serverID]?.link = connection
            if connection == .live { endOverdueAutoRuns(reaching: serverID) }
            return
        }
        if serverID == ChamberServer.localID, connection != .live {
            for machine in servers where places.viaHub(machine.id) { setConnection(connection, for: machine.id, fromHub: true) }
        }
        guard serverStates[serverID]?.connection != connection else { return }
        serverStates[serverID]?.connection = connection
        if connection == .live { endOverdueAutoRuns(reaching: serverID) }
    }

    private func endOverdueAutoRuns(reaching serverID: String) {
        for run in autoRuns.values where run.until <= Date()
            && Self.restoreRoutes(of: run, servers: servers).contains(where: { $0.serverID == serverID }) {
            endAutoRun(run)
        }
    }

    private func apply(_ event: ActivityEvent, from serverID: String) {
        guard var server = serverStates[serverID] else { return }
        let now = Date()
        if let id = event.sessionID { lastHeard[id] = now }
        // Nothing could be heard before the feed connected: a turn already
        // running when it did starts its quiet clock now, not at the turn's start.
        if case let .seeded(busy, _, _, _, _) = event { for id in busy.keys where lastHeard[id] == nil { lastHeard[id] = now } }
        switch event {
        case .heard:
            return
        case let .toolStarted(id, _, _), let .toolFinished(id, _, _), let .stepEnded(id, _), let .textEnded(id, _, _):
            lastProgress[id] = now
        case let .executionStarted(id, _), let .executionEnded(id, _, _, _):
            lastProgress[id] = now
            // A new turn, or the end of one: a waved-off stuck card may speak again.
            stuckSnoozed.remove(id)
        default:
            break
        }
        switch event {
        case let .textStreamed(id, delta):
            pendingText[serverID, default: [:]][id, default: ""] += delta
            scheduleTextFlush()
            return
        case let .reasoningStreamed(id, delta):
            pendingReasoning[serverID, default: [:]][id, default: ""] += delta
            scheduleTextFlush()
            return
        case let .reasoningStarted(id), let .reasoningEnded(id, _):
            pendingReasoning[serverID]?[id] = nil
        case let .textStarted(id), let .textEnded(id, _, _), let .executionEnded(id, _, _, _):
            // The block these words belonged to is over; the event says the rest.
            pendingText[serverID]?[id] = nil
        default:
            break
        }
        let busyBefore = places.busyRunners(listedBy: serverID)
        var ended: (() -> Void)?
        if case let .executionEnded(id, outcome, at, error) = event {
            let turn = server.activity.activity[id]?.busySince.map { at.timeIntervalSince($0) }
            if outcome != .interrupted, server.activity.sessions[id]?.parentID == nil, server.activity.sessions[id] != nil {
                countToday { $0.turns += 1; $0.seconds += turn ?? 0 }
            }
            ended = { [weak self] in self?.announceEnd(of: id, outcome: outcome, error: error, turn: turn) }
        }
        if case let .limitFailover(failover) = event {
            ended = { [weak self] in self?.announceFailover(failover, on: serverID) }
        }
        // Only a run seen going ends here: one that started and ended unseen is old news.
        if case let .workflowChanged(run) = event, !run.isActive, server.activity.workflows[run.id] != nil {
            ended = { [weak self] in self?.announceWorkflowEnd(run) }
        }
        switch event {
        case let .permissionSettled(sessionID, requestID) where server.activity.permissions.contains { $0.id == requestID && $0.sessionID == sessionID }:
            countToday { $0.answered += 1 }
        case let .formSettled(sessionID, formID) where server.activity.forms.contains { $0.id == formID && $0.sessionID == sessionID }:
            countToday { $0.answered += 1 }
        case let .pageSettled(sessionID, pageID) where (server.activity.pages + server.activity.laterPages).contains { $0.id == pageID && $0.sessionID == sessionID }:
            countToday { $0.answered += 1 }
        default:
            break
        }
        server.activity.apply(event)
        serverStates[serverID] = server
        lookUpUnknownSessions(on: serverID)
        // The last turn on a server just ended: usage moved, and this is the
        // moment it is worth asking. The hub's turns are its machines' too.
        for runner in busyBefore.subtracting(places.busyRunners(listedBy: serverID)) {
            refreshUsage(on: runner, ifOlderThan: 30)
        }
        publish()
        ended?()
        // A turn is when an agent links a PR.
        if case let .executionEnded(id, _, _, _) = event, serverStates[serverID]?.uiConnectionID != nil {
            Task { await refreshLinkedPulls(on: serverID, sessions: [id]) }
        }
    }

    // MARK: OpenChamber's UI stream

    /// Scheduled runs, PR states and deferred pages, for the life of the main feed.
    private func runUIFeed(_ client: OpenChamberClient, serverID: String) async {
        while !Task.isCancelled, clients[serverID] === client {
            let events = try? await client.uiEvents()
            if let pages = try? await client.laterPages(), clients[serverID] === client, !Task.isCancelled {
                serverStates[serverID]?.activity.laterPages = pages
                lookUpUnknownSessions(on: serverID)
                publish()
            }
            if let events {
                await receiveUIEvents(events, client: client, serverID: serverID)
                if clients[serverID] === client { serverStates[serverID]?.uiConnectionID = nil }
            }
            // A relay carries REST but cannot stream the updates.
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func receiveUIEvents(_ events: AsyncThrowingStream<UIEvent, Error>, client: OpenChamberClient, serverID: String) async {
        do {
            for try await event in events {
                guard !Task.isCancelled, clients[serverID] === client else { return }
                switch event {
                case let .ready(connectionID):
                    serverStates[serverID]?.uiConnectionID = connectionID
                    await refreshLinkedPulls(on: serverID)
                case let .scheduledTaskRan(projectID, taskID, status, sessionID):
                    await scheduledTaskRan(projectID: projectID, taskID: taskID, status: status, sessionID: sessionID, on: serverID)
                case let .pulls(states):
                    applyPullStates(states)
                case let .laterPages(id, pages):
                    serverStates[serverID]?.activity.laterPages.removeAll { $0.sessionID == id }
                    serverStates[serverID]?.activity.laterPages += pages
                    lookUpUnknownSessions(on: serverID)
                    publish()
                }
            }
        } catch is CancellationError {
        } catch {
            host?.log.info("\(serverID): OpenChamber's UI stream ended: \(error.localizedDescription)")
        }
    }

    /// Reads the PRs linked to this server's top-level sessions, or to the
    /// ones named, and asks the UI stream for the states of all of them.
    private func refreshLinkedPulls(on serverID: String, sessions ids: [String]? = nil) async {
        guard let client = clients[serverID], let activity = serverStates[serverID]?.activity else { return }
        let candidates = ids ?? activity.sessions.values.filter { $0.parentID == nil && !$0.isChat }.map(\.id)
        // shortcut: one metadata read per session, 30 at most on connect; ask OpenChamber for a batch route if that is slow on a big server.
        for id in candidates.prefix(30) {
            guard let directory = activity.sessions[id]?.directory, !directory.isEmpty,
                  let pulls = try? await client.linkedPulls(sessionID: id, directory: directory) else { continue }
            if sessionPulls[id] != (pulls.isEmpty ? nil : pulls) { sessionPulls[id] = pulls.isEmpty ? nil : pulls }
        }
        guard let connectionID = serverStates[serverID]?.uiConnectionID else { return }
        let mine = serverStates[serverID]?.activity.sessions ?? [:]
        let pulls = Array(Set(sessionPulls.filter { mine[$0.key] != nil }.values.joined()))
        guard !pulls.isEmpty, let states = try? await client.trackPulls(pulls, connectionID: connectionID) else { return }
        applyPullStates(states)
    }

    /// Takes in PR states, and says so when a known PR merges or its checks fail.
    private func applyPullStates(_ states: [PullStatus]) {
        for status in states {
            let old = pullStates[status.pull.key]
            guard old != status else { continue }
            pullStates[status.pull.key] = status
            // A state first heard is where things stand, not news.
            guard let old, let sessionID = sessionPulls.first(where: { $0.value.contains(status.pull) })?.key else { continue }
            let title = state.sessions[sessionID]?.title ?? status.pull.key
            if status.state == "merged", old.state != "merged" {
                announceNews("openchamber.pull.\(status.pull.key)", session: sessionID, title: title,
                             status: "#\(status.pull.number) merged", strip: "Merged", symbol: "arrow.triangle.merge", tint: .purple)
            } else if status.checks == .failure, old.checks != .failure {
                announceNews("openchamber.pull.\(status.pull.key)", session: sessionID, title: title,
                             status: "#\(status.pull.number) checks failed", strip: "Failed", symbol: "xmark", tint: .red, duration: 12)
            }
        }
    }

    /// Marks the session a scheduled task started, and says so when a run fails.
    private func scheduledTaskRan(projectID: String, taskID: String, status: String, sessionID: String?, on serverID: String) async {
        if scheduledTaskNames[projectID]?[taskID] == nil, let client = clients[serverID],
           let names = try? await client.scheduledTaskNames(projectID: projectID) {
            scheduledTaskNames[projectID] = names
        }
        let name = scheduledTaskNames[projectID]?[taskID] ?? "A scheduled task"
        if let sessionID, scheduledSessions[sessionID] != name { scheduledSessions[sessionID] = name }
        guard status == "error" else { return }
        announceNews("openchamber.scheduled.\(taskID)", session: sessionID, title: name,
                     status: "Scheduled run failed", strip: "Failed", symbol: "exclamationmark", tint: .red, duration: 12)
    }

    /// A side link's pages are of sessions the hub lists: one the hub's page
    /// left out is asked of the hub, which finds it on its machine. A lookup
    /// that could not reach the server is tried again a little later.
    private func lookUpUnknownSessions(on serverID: String) {
        let listedBy = places.viaHub(serverID) ? ChamberServer.localID : serverID
        guard let client = clients[listedBy], let listed = serverStates[listedBy]?.activity.sessions,
              let unknown = serverStates[serverID]?.activity.unknownSessionIDs else { return }
        let node = listedBy == serverID ? nil : servers.first { $0.id == serverID }?.nodeID
        let directory = node.map { MachinePath.key(nodeID: $0, path: "/") }
        for id in unknown where listed[id] == nil {
            // A miss by id alone must not suppress a lookup on a specific machine.
            let key = "\(listedBy) \(serverID) \(id)"
            guard sessionLookups.insert(key).inserted else { continue }
            Task { [weak self] in
                do {
                    guard let info = try await client.session(id: id, directory: directory),
                          let self, clients[listedBy] === client, serverStates[listedBy]?.activity.sessions[id] == nil else { return }
                    apply(.sessionsListed([info]), from: listedBy)
                } catch OpenChamberError.http(404) {
                    // Remember missing sessions until reconnect; snapshots can keep listing their pages.
                } catch {
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, clients[listedBy] === client else { return }
                    sessionLookups.remove(key)
                    if serverStates[serverID]?.activity.laterPages.contains(where: { $0.sessionID == id }) == true {
                        lookUpUnknownSessions(on: serverID)
                    }
                }
            }
        }
    }

    private func scheduleTextFlush() {
        guard textFlush == nil else { return }
        textFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            textFlush = nil
            let pending = pendingText
            let thinking = pendingReasoning
            pendingText = [:]
            pendingReasoning = [:]
            for (serverID, sessions) in pending {
                for (id, delta) in sessions { serverStates[serverID]?.activity.apply(.textStreamed(sessionID: id, delta: delta)) }
            }
            for (serverID, sessions) in thinking {
                for (id, delta) in sessions { serverStates[serverID]?.activity.apply(.reasoningStreamed(sessionID: id, delta: delta)) }
            }
            publish()
        }
    }

    /// Adds to today's numbers, starting the day over when the date has moved
    /// on, and keeps the last two weeks of days for the week strip.
    private func countToday(_ change: (inout TodayStats) -> Void) {
        let day = TodayStats.key(for: Date())
        var stats = today.day == day ? today : TodayStats(day: day)
        change(&stats)
        stats.lines.names = []
        today = stats
        days[day] = stats
        if days.count > 14 {
            let keep = Set(days.keys.sorted().suffix(14))
            days = days.filter { keep.contains($0.key) }
        }
        host?.preferences.setValue(stats, forKey: "today")
        host?.preferences.setValue(days, forKey: "days")
    }

    private var places: SessionPlaces {
        SessionPlaces(servers: servers, states: serverStates.mapValues(\.activity))
    }

    /// The server a session belongs to, for routing an action back to it:
    /// this Mac's hub for a session on one of its machines.
    private func serverID(forSession id: String) -> String? { places.speaker(of: id) }

    /// A session's model as the catalog of the server it runs on lists it.
    private func catalogModel(forSession id: String) -> CatalogModel? {
        guard let serverID = places.runner(of: id), let session = state.sessions[id],
              let provider = session.providerID, let model = session.modelID else { return nil }
        return serverStates[serverID]?.models["\(provider)/\(model)"]
    }

    /// The catalog's name for a session's model, `Opus 5.5`.
    func modelName(forSession id: String) -> String? { catalogModel(forSession: id)?.name }

    /// How full the session's context window is, 0 through 1, once a step has said.
    func contextShare(forSession id: String) -> Double? {
        guard let tokens = state.activity[id]?.contextTokens else { return nil }
        return catalogModel(forSession: id)?.contextShare(of: tokens)
    }

    /// The model's context window in tokens, when its catalog says.
    func contextWindow(forSession id: String) -> Int? {
        catalogModel(forSession: id).flatMap { $0.context > 0 ? $0.context : nil }
    }

    /// A turn that began before the droplet was listening, asked of the
    /// server once: what it asked, its calls and its latest words. Applied
    /// around `apply`: the answer is not the session speaking, and must not
    /// reset its stuck clock.
    func lookUpTurn(forSession id: String) {
        guard state.activity[id]?.prompt == nil, !turnLookups.contains(id),
              let serverID = serverID(forSession: id), let client = clients[serverID] else { return }
        turnLookups.insert(id)
        let directory = state.sessions[id]?.directory
        let started = state.activity[id]?.busySince
        let ended = state.activity[id]?.endedAt
        Task {
            defer { turnLookups.remove(id) }
            guard let turn = try? await client.turn(sessionID: id, directory: directory),
                  clients[serverID] === client, state.sessions[id] != nil,
                  state.activity[id]?.busySince == started, state.activity[id]?.endedAt == ended else { return }
            serverStates[serverID]?.activity.recover(turn, sessionID: id)
            publish()
        }
    }

    /// The server's name, when there is more than one server to tell apart.
    func serverLabel(forSession id: String) -> String? {
        guard servers.count > 1, let serverID = places.runner(of: id) else { return nil }
        return servers.first { $0.id == serverID }?.label
    }

    /// How This Mac's hub sees a server that is one of its machines; nil for any other server.
    func machineStatus(_ serverID: String) -> MachineStatus? {
        guard places.viaHub(serverID) else { return nil }
        return MachineStatus(mark: serverStates[serverID]?.mark, hubIsLive: serverStates[ChamberServer.localID]?.connection == .live)
    }

    /// Where a session runs, for its detail and VoiceOver; nil with one server.
    func origin(ofSession id: String) -> SessionOrigin? {
        let statuses = servers.reduce(into: [String: MachineStatus]()) { statuses, server in statuses[server.id] = machineStatus(server.id) }
        return places.origin(of: id, statuses: statuses)
    }

    /// A word for a session at work or asking something on a machine the hub
    /// cannot vouch for; nothing for one at rest.
    func staleNote(forSession id: String) -> String? {
        let active = state.activity[id]?.isBusy == true || state.waitingSessionIDs.contains(id)
        return active ? origin(ofSession: id)?.staleNote(isActive: true) : nil
    }

    /// The server a folder is on, for a draft: a machine's for one of the hub's `/nodes/` folders.
    func placeLabel(serverID: String, directory: String) -> String? {
        let node = MachinePath.split(directory)?.nodeID
        return servers.first { node == nil ? $0.id == serverID : $0.nodeID == node }?.label
    }

    func workflowServer(_ run: WorkflowRun) -> ChamberServer? {
        servers.first { serverStates[$0.id]?.activity.workflows[run.id]?.state == .awaitingApproval }
    }

    // MARK: Actions

    enum Action: Hashable {
        case permission(String), form(String), workflow(String), stop(String), message(String)
        case start(UUID), undo(String), restore(String)
    }

    enum ActionStatus: String {
        case sending = "Sending…"
        case failed = "Failed · Retry"
        case approved = "Approved", rejected = "Rejected", sent = "Sent", queued = "Queued"
        case stopped = "Stopped", undone = "Undone", restored = "Restored"

        var succeeded: Bool { self != .sending && self != .failed }
    }

    /// A request can be answered from the shelf, its HUD or a shortcut.
    private func perform(_ action: Action, on serverID: String?, closing hud: String? = nil,
                         success: ActionStatus = .sent,
                         work: @escaping @MainActor (OpenChamberClient, String) async throws -> Void) {
        guard actions[action] != .sending else { return }
        let result = hud.flatMap { resultHUDs[$0] }
        actionTasks[action]?.cancel()
        actions[action] = .sending
        actionTasks[action] = Task {
            defer { if !Task.isCancelled { actionTasks[action] = nil } }
            do {
                guard let serverID, let client = clients[serverID] else { throw OpenChamberError.silent }
                try Task.checkCancellation()
                try await work(client, serverID)
                guard !Task.isCancelled else { return }
                actions[action] = success
                if let hud, resultHUDs[hud] == result {
                    host?.hud.dismiss(id: hud)
                    resultHUDs[hud] = nil
                }
                host?.feedback.play(.success)
                try? await Task.sleep(for: .milliseconds(1600))
                if !Task.isCancelled { actions[action] = nil }
            } catch {
                guard !Task.isCancelled else { return }
                actions[action] = .failed
                host?.log.error("action failed: \(error.localizedDescription)")
                host?.feedback.play(.failure)
                if draft?.action == action { return }
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { actions[action] = nil }
            }
        }
    }

    func reply(to permission: PendingPermission, decision: String) {
        // A card drawn before a reread still answers the request it was drawn for.
        guard var routed = state.permissions.matching(permission) else { return }
        // A seed's requests name no folder; the hub needs the session's to find its machine.
        routed.directory = places.directory(of: permission.sessionID, given: routed.directory)
        perform(.permission(permission.id), on: serverID(forSession: permission.sessionID),
                success: decision == "reject" ? .rejected : .approved) { client, serverID in
            try await client.reply(to: routed, decision: decision)
            self.apply(.permissionSettled(sessionID: permission.sessionID, requestID: permission.id), from: serverID)
        }
    }

    func interrupt(sessionID: String) {
        let directory = state.sessions[sessionID]?.directory
        perform(.stop(sessionID), on: serverID(forSession: sessionID), closing: stuckHUDID(sessionID), success: .stopped) { client, _ in
            try await client.interrupt(sessionID: sessionID, directory: directory)
        }
    }

    private func answer(_ form: PendingForm, with answers: QuestionAnswers) {
        guard !presenting, var routed = state.current(form), routed.fields == form.fields,
              let route = places.destination(for: routed), answers.ready(for: routed) else { return }
        routed.directory = route.directory
        let action = Action.form(form.requestID)
        guard draft?.action != action || draft?.serverID == route.serverID else { return }
        perform(action, on: route.serverID) { [self] client, serverID in
            guard !presenting, state.current(form)?.fields == form.fields,
                  places.destination(for: form)?.serverID == serverID else { throw OpenChamberError.questionChanged }
            do {
                try await client.answer(routed, with: answers)
            } catch OpenChamberError.questionChanged {
                guard !Task.isCancelled, clients[serverID] === client else { return }
                if case .reply = form.source {
                    apply(.replySettled(sessionID: form.sessionID, replyID: form.id), from: serverID)
                } else if let info = try? await client.session(id: form.sessionID), clients[serverID] === client {
                    apply(.sessionsListed([info]), from: serverID)
                }
                if draft?.action == action { cancelDraft() }
                throw OpenChamberError.questionChanged
            } catch {
                if !Task.isCancelled, clients[serverID] === client, state.current(form) == nil, draft?.action == action {
                    cancelDraft()
                }
                throw error
            }
            guard !Task.isCancelled, clients[serverID] === client else { return }
            if draft?.action == action { cancelDraft() }
            switch form.source {
            case .form:
                apply(.formSettled(sessionID: form.sessionID, formID: form.id), from: serverID)
            case .page, .later:
                apply(.pageSettled(sessionID: form.sessionID, pageID: form.id), from: serverID)
            case .lead:
                if let info = try? await client.session(id: form.sessionID), clients[serverID] === client {
                    apply(.sessionsListed([info]), from: serverID)
                }
            case .reply:
                apply(.replySettled(sessionID: form.sessionID, replyID: form.id), from: serverID)
            }
        }
    }

    static let focusSurfaceID: ExpandedSurfaceID = "session"

    func togglePin(_ id: String) {
        guard let serverID = serverID(forSession: id) else { return }
        pin = pinnedSessionID == id ? nil : Pin(id: id, serverID: serverID)
        host?.preferences.setValue(pin, forKey: "pinnedSession")
    }

    /// Takes the whole shelf over with one session: its steps, its words, Stop.
    func focus(_ id: String) {
        guard let presentation = host?.notchSurface.presentExpandedSurface(ExpandedSurfacePresentationRequest(surfaceID: Self.focusSurfaceID)) else { return }
        focusPresentation = presentation
        focusedSessionID = id
        refreshBranch(forSession: id)
    }

    func closeFocus() {
        host?.notchSurface.dismissExpandedSurface(Self.focusSurfaceID)
    }

    func changes(for id: String, prompt: String) async throws -> [FileChange] {
        guard !presenting, let server = serverID(forSession: id), let client = clients[server],
              let session = state.sessions[id], let end = state.activity[id]?.endedAt,
              state.activity[id]?.promptID == prompt else { throw OpenChamberError.silent }
        let (diff, files) = try await client.changes(sessionID: id, from: prompt, directory: session.directory)
        try Task.checkCancellation()
        guard !presenting, state.activity[id]?.endedAt == end, state.activity[id]?.promptID == prompt,
              clients[server] === client else { throw CancellationError() }
        // Opening Changes can recover a diff that missed the notification's deadline.
        if !diff.isEmpty, state.activity[id]?.finishedAt == end, turnDiffs[id] == nil, resultHUDs[Self.undoHUDID]?.id != id {
            turnDiffs[id] = diff
        }
        return files
    }

    /// The project's branch, asked once per directory; `vcs.branch.updated` keeps it current.
    private func refreshBranch(forSession id: String) {
        guard let directory = state.sessions[id]?.directory, !directory.isEmpty, state.branches[directory] == nil,
              let serverID = serverID(forSession: id), let client = clients[serverID] else { return }
        Task {
            if let branch = try? await client.branch(directory: directory) {
                apply(.branchChanged(directory: directory, branch: branch), from: serverID)
            }
        }
    }

    /// Opens the session in OpenChamber Desktop, on the instance that owns it:
    /// the link names it, and Desktop opens the session there, in place or in
    /// that instance's window. A machine's session names Desktop's own server,
    /// which lists it, so it opens in the main window.
    ///
    /// Desktop 2.5.0 and older ignore the name and look the session up on
    /// whatever instance the main window shows when the link arrives. For
    /// them a remote session switches the window to its host first and sends
    /// the session once the switch has had time to land; a relay host is
    /// switched in the renderer, well after the link would have been read.
    func openSession(_ id: String) {
        // shortcut: Droppy's workspace.open refuses every scheme but http(s), mailto and file, and DroppyKit has no way to declare one, so this personal droplet opens the link itself; a Store build needs Droppy to allow openchamber://.
        let serverID = serverID(forSession: id)
        if let version = Self.installedDesktopVersion, DesktopLinks.namesHosts(version: version) {
            // Desktop opens a session in the main window without raising it, so
            // another host's window in front hides it and the click seems to do
            // nothing. Raising the main window first fixes that, and a session of
            // another host still ends up in that host's window, which Desktop raises.
            // shortcut: drop the focus link once Desktop raises the window it opens a session in.
            guard let url = DesktopLinks.session(id, on: servers.first { $0.id == serverID }) else { return }
            if let focus = DesktopLinks.focus { Self.openInDesktop(focus, then: url) } else { Self.openInDesktop(url) }
            return
        }

        // shortcut: the switch-and-wait below is for Desktop 2.5.0 and older; delete it once that version is gone.
        guard let url = DesktopLinks.session(id, host: nil) else { return }
        guard let serverID, serverID != ChamberServer.localID, let hostURL = DesktopLinks.host(serverID) else {
            // shortcut: a local session does not switch Desktop back from a remote host, since the switch reloads the window even when it is already there; send openchamber://host/local first if that bites.
            Self.openInDesktop(url)
            return
        }
        Self.openInDesktop(hostURL)
        // shortcut: a fixed wait for Desktop's host switch, since nothing tells us it finished.
        Task {
            try? await Task.sleep(for: .seconds(3))
            Self.openInDesktop(url)
        }
    }

    /// Hands the link to the installed Desktop by bundle ID. Desktop claims
    /// `openchamber://` at runtime instead of in its Info.plist, so a dev
    /// build's bare Electron.app that ran last owns the scheme, and a plain
    /// `open` lands there. `next` goes once the first link is delivered, so
    /// the two arrive in order.
    private static func openInDesktop(_ url: URL, then next: URL? = nil) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DesktopLinks.bundleID) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            guard let next else { return }
            Task { @MainActor in openInDesktop(next) }
        }
    }

    /// The installed Desktop's version, read from disk each time: Desktop
    /// updates itself while Droppy keeps running.
    private static var installedDesktopVersion: String? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DesktopLinks.bundleID) else { return nil }
        return NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// Keeps the shelf open while a usage card hangs below it, so moving the
    /// pointer into the card does not close the shelf under it.
    func holdShelfOpen(_ holds: Bool) {
        _ = host?.shelf.setHoldsOpen(holds)
    }

    func openSettings() {
        _ = host?.workspace.openSettings()
    }

    // MARK: Talking back

    struct PromptDraft {
        let title: String
        let serverID: String
        let directory: String
        var sessionID: String?
        let action: Action
        var question: PendingForm?

        var isNew: Bool {
            if case .start = action { return true }
            return false
        }
    }

    func compose(to id: String) {
        guard !presenting, draft == nil, let session = state.sessions[id], let serverID = serverID(forSession: id) else { return }
        if let form = state.question(for: id) {
            editAnswer(form)
            return
        }
        draft = PromptDraft(title: session.title, serverID: serverID, directory: session.directory, sessionID: id, action: .message(id))
        closeFocus()
        _ = host?.shelf.open(revealing: Self.widgetID)
    }

    func editAnswer(_ form: PendingForm) {
        guard !presenting, let current = state.current(form), let route = places.destination(for: current) else { return }
        guard current.canAnswer else { openSession(form.sessionID); return }
        if draft == nil {
            answers = .initial(for: current)
            draft = PromptDraft(title: current.title, serverID: route.serverID, directory: route.directory ?? "",
                                sessionID: current.sessionID, action: .form(current.requestID), question: current)
        }
        closeFocus()
        _ = host?.shelf.open(revealing: Self.widgetID)
    }

    func composeNew(in directory: String, on serverID: String) {
        guard !presenting, draft == nil else { return }
        draft = PromptDraft(title: (directory as NSString).lastPathComponent, serverID: serverID, directory: directory,
                            action: .start(UUID()))
    }

    func cancelDraft() {
        if draft != nil { holdShelfOpen(false) }
        if let draft, actions[draft.action] == .failed { actions[draft.action] = nil }
        draft = nil
        draftText = ""
        answers = QuestionAnswers()
    }

    func submitDraft() {
        if let question = draft?.question {
            answer(question, with: answers)
            return
        }
        let words = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !presenting, let draft, !words.isEmpty else { return }
        deliver(draft, text: words, fromEditor: true)
    }

    /// Who a reply that names no session goes to: the one open over the shelf,
    /// else the one that cannot go on without you, else the one that finished
    /// in the last half hour, else a lead with a question, else the one that
    /// has run longest.
    var replyTarget: String? {
        if let focusedSessionID { return focusedSessionID }
        if let blocked = state.blockedSessionIDs.first { return blocked }
        let finished = state.activity
            .filter { id, activity in
                let session = state.sessions[id]
                return session?.ownerID == nil && (session?.isLead != true || activity.fromUser)
            }
            .compactMap { id, activity in activity.finishedAt.map { (id, $0) } }
            .max { $0.1 < $1.1 }
        if let finished, Date().timeIntervalSince(finished.1) < 30 * 60 { return finished.0 }
        return state.waitingSessionIDs.first ?? state.busySessionIDs.first
    }

    /// Sends a session a message; one that is busy gets it when its turn ends.
    func send(_ text: String, to id: String, files: [URL] = [], closing hud: String? = nil, replyingTo end: Date? = nil) {
        guard actions[.undo(id)] != .sending, actions[.restore(id)] != .sending else { return }
        if let end {
            guard state.activity[id]?.endedAt == end, state.question(for: id) == nil, actions[.message(id)] != .sent else { return }
            if let hud, resultHUDs[hud] != ResultTarget(id: id, end: end) { return }
        }
        let queue = state.activity[id]?.isBusy == true
        let directory = state.sessions[id]?.directory
        perform(.message(id), on: serverID(forSession: id), closing: hud, success: queue ? .queued : .sent) { [self] client, _ in
            if let end, state.activity[id]?.endedAt != end || state.question(for: id) != nil { throw OpenChamberError.silent }
            try await client.prompt(sessionID: id, text: text, files: files, queue: queue, directory: directory)
        }
    }

    /// Files dropped on a session. Paths on this Mac mean nothing to a remote
    /// host, so only a session on this Mac takes them.
    func dropFiles(_ urls: [URL], on id: String) {
        guard !urls.isEmpty else { return }
        guard places.isOnThisMac(id) else {
            host?.log.info("dropped files go to sessions on this Mac only")
            host?.feedback.play(.failure)
            return
        }
        host?.feedback.play(.drop)
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        send("Take a look at \(names).", to: id, files: urls)
    }

    // MARK: Undo

    static let undoHUDID = "openchamber.undo"

    /// Rolls the last turn back after asking: its file changes, and its
    /// messages hidden. Reversible until the session's next message.
    func undoTurn(_ id: String, endingAt end: Date?) {
        guard let end, state.activity[id]?.finishedAt == end, actions[.message(id)] != .sending,
              let prompt = state.activity[id]?.promptID, let diff = turnDiffs[id], let session = state.sessions[id],
              let serverID = serverID(forSession: id) else { return }
        let names = presenting ? [] : diff.names
        let files = names.isEmpty ? "the files it changed"
            : names.count <= 3 ? Formatting.list(names) : Formatting.list(Array(names.prefix(2)) + ["\(names.count - 2) more"])
        let lines = " +\(diff.additions) −\(diff.deletions) goes away."
        guard DropletConfirmationDialog.present(
            title: "Undo this turn?",
            message: "Puts \(files) back as they were before “\(session.title)” ran, and hides the turn's messages.\(lines) You can bring it back until the session gets its next message.",
            confirmTitle: "Undo",
            symbol: "arrow.uturn.backward"
        ), state.activity[id]?.promptID == prompt, turnDiffs[id] != nil else { return }
        perform(.undo(id), on: serverID, success: .undone) { [self] client, _ in
            guard state.activity[id]?.promptID == prompt, state.activity[id]?.finishedAt == end,
                  actions[.message(id)] != .sending else { throw OpenChamberError.silent }
            try await client.stageRevert(sessionID: id, to: prompt, directory: session.directory)
            guard !Task.isCancelled, state.activity[id]?.promptID == prompt, state.activity[id]?.finishedAt == end else { return }
            turnDiffs[id] = nil
            let target = ResultTarget(id: id, end: end)
            for hud in [Self.doneHUDID, Self.updateHUDID] where resultHUDs[hud] == target {
                host?.hud.dismiss(id: hud)
                resultHUDs[hud] = nil
            }
            resultHUDs[Self.undoHUDID] = target
            _ = host?.hud.present(DropletHUDRequest(
                id: Self.undoHUDID, duration: 10, accessibilityLabel: "\(session.title) undone", isExpanded: true, expandedContentHeight: 72
            ) {
                NoticeStrip(motion: .still, symbol: "arrow.uturn.backward", label: "Undone", tint: AdaptiveColors.notchSurfacePrimaryText)
            } expanded: { [weak self] in
                self.map { droplet in NoticeCard(
                    droplet: droplet, action: .restore(id),
                    provider: session.providerID ?? "", symbol: "arrow.uturn.backward", tint: AdaptiveColors.notchSurfacePrimaryText,
                    title: session.title, status: "Turn undone", meta: session.project, detail: nil, style: .text,
                    actions: [NoticeAction(title: "Bring it back", role: .quiet) { self?.bringBack(target, prompt: prompt, diff: diff) }],
                    onOpen: { self?.openSession(id) }
                ) }
            })
        }
    }

    private func bringBack(_ target: ResultTarget, prompt: String, diff: TurnDiff) {
        guard resultHUDs[Self.undoHUDID] == target else { return }
        let id = target.id
        let directory = state.sessions[id]?.directory
        perform(.restore(id), on: serverID(forSession: id), closing: Self.undoHUDID, success: .restored) { [self] client, _ in
            guard state.activity[id]?.promptID == prompt, state.activity[id]?.finishedAt == target.end,
                  actions[.message(id)] != .sending else { throw OpenChamberError.silent }
            try await client.clearRevert(sessionID: id, directory: directory)
            guard !Task.isCancelled, state.activity[id]?.promptID == prompt, state.activity[id]?.finishedAt == target.end else { return }
            turnDiffs[id] = diff
        }
    }

    // MARK: Let it run

    static let autoRunLength: TimeInterval = 15 * 60

    /// Allows this request and lets OpenChamber approve the session's next
    /// ones for a quarter of an hour, then hands it back the mode it had.
    func letRun(_ permission: PendingPermission) {
        let id = permission.sessionID
        guard autoRuns[id] == nil, let current = state.permissions.matching(permission) else { return }
        // OpenChamber finds a session's auto-approval by its folder alone, so
        // every step names the same one, and none means nothing is sent.
        guard let directory = Self.autoApprovalFolder(session: state.sessions[id]?.directory, request: current.directory) else {
            host?.log.info("auto-approval needs the session's folder, which is not known yet")
            host?.feedback.play(.failure)
            return
        }
        perform(.permission(permission.id), on: serverID(forSession: id), success: .approved) { [self] client, serverID in
            let previous = try await client.autoAcceptMode(sessionID: id, directory: directory)
            guard autoRuns[id] == nil, var routed = state.permissions.matching(permission) else { return }
            routed.directory = directory
            try await client.reply(to: routed, decision: "once")
            try Task.checkCancellation()
            apply(.permissionSettled(sessionID: id, requestID: permission.id), from: serverID)
            // A session already on auto has no temporary override to roll back.
            guard previous != "auto", autoRuns[id] == nil else { return }
            // Persist before the PUT: a lost response need not mean the write failed.
            let run = AutoRun(sessionID: id, serverID: serverID, directory: directory,
                              until: Date().addingTimeInterval(Self.autoRunLength), restore: previous ?? "ask")
            autoRuns[id] = run
            saveAutoRuns()
            do {
                try await client.setAutoAccept(sessionID: id, mode: "auto", directory: directory)
                if autoRuns[id] == run { scheduleEnd(of: run) }
            } catch {
                endAutoRun(run)
                throw error
            }
        }
    }

    nonisolated static func autoApprovalFolder(session: String?, request: String?) -> String? {
        [session, request].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Where an auto-approval goes back: the server that set it, then, for a
    /// session on a machine of this Mac's hub, the machine's own connection
    /// in its own folder, which still answers while the hub is down.
    nonisolated static func restoreRoutes(of run: AutoRun, servers: [ChamberServer]) -> [(serverID: String, directory: String)] {
        var routes = [(serverID: run.serverID, directory: run.directory)]
        if let machine = MachinePath.split(run.directory),
           let own = servers.first(where: { $0.nodeID == machine.nodeID }), own.id != run.serverID {
            routes.append((own.id, machine.path))
        }
        return routes
    }

    var pendingRestore: AutoRun? {
        autoRuns.values.filter { $0.until <= Date() }.min { $0.until < $1.until }
    }

    /// Persist an early stop too, so a relaunch never grants the remaining time.
    func endAutoRun(_ run: AutoRun, quitting: Bool = false) {
        let id = run.sessionID
        guard autoRuns[id] == run else { return }
        var due = run
        due.until = min(run.until, Date())
        autoRuns[id] = due
        saveAutoRuns()
        autoRunTasks[id]?.cancel()
        let routes = Self.restoreRoutes(of: run, servers: servers).compactMap { route in clients[route.serverID].map { ($0, route.directory) } }
        let preferences = host?.preferences
        autoRunTasks[id] = Task { [weak self] in
            var failure: Error = OpenChamberError.silent
            for (client, directory) in routes where !Task.isCancelled {
                do {
                    try await client.setAutoAccept(sessionID: id, mode: run.restore, directory: directory)
                    guard !Task.isCancelled, let self, autoRuns[id] == due else { return }
                    autoRunTasks[id] = nil
                    autoRuns[id] = nil
                    preferences?.setValue(Array(autoRuns.values), forKey: "autoRuns")
                    return
                } catch {
                    failure = error
                }
            }
            // The record stays until a server confirms the mode went back.
            guard !Task.isCancelled, !quitting, let self, autoRuns[id] == due else { return }
            host?.log.error("auto-approval restore pending: \(failure.localizedDescription)")
            scheduleEnd(of: due, retry: true)
        }
    }

    /// Runs a crash or a quit left behind: each ends when it was due, the
    /// overdue ones as soon as their server is back.
    private func resumeAutoRuns() {
        let stored = host?.preferences.value(forKey: "autoRuns", default: [AutoRun]()) ?? []
        autoRuns = Dictionary(stored.map { ($0.sessionID, $0) }) { _, latest in latest }
        for run in autoRuns.values { scheduleEnd(of: run) }
    }

    private func scheduleEnd(of run: AutoRun, retry: Bool = false) {
        autoRunTasks[run.sessionID]?.cancel()
        autoRunTasks[run.sessionID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(retry ? 30 : max(0, run.until.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, autoRuns[run.sessionID] == run else { return }
            endAutoRun(run)
        }
    }

    private func saveAutoRuns() {
        host?.preferences.setValue(Array(autoRuns.values), forKey: "autoRuns")
    }

    // MARK: Stuck

    /// No event at all for this long reads as stuck.
    static let quietAfter: TimeInterval = 5 * 60
    /// One call running this long with no step moving on, a dev server say.
    static let stalledAfter: TimeInterval = 10 * 60

    private func stuckHUDID(_ id: String) -> String { "openchamber.stuck.\(id)" }

    /// What looks stuck now, and a card for each new one. A session waiting
    /// on you, retrying or compacting is not stuck, and neither is one on a
    /// machine the hub cannot hear: its silence is the connection's.
    private func updateStuck(now: Date) {
        let blocked = Set(state.blockedSessionIDs)
        var next: [String: StuckReason] = [:]
        for id in state.busySessionIDs where !blocked.contains(id) {
            if origin(ofSession: id)?.status?.isUnheard == true {
                // Its clocks start again once the hub hears it, not from before the cut.
                lastHeard[id] = now
                lastProgress[id] = now
                continue
            }
            guard let activity = state.activity[id], activity.retry == nil, !activity.compacting else { continue }
            let since = activity.busySince ?? now
            let quiet = now.timeIntervalSince(lastHeard[id] ?? since)
            let still = now.timeIntervalSince(lastProgress[id] ?? since)
            if let repeated = activity.repeatedFailure {
                next[id] = .looping(command: repeated.call.object ?? repeated.call.verb, failures: repeated.failures)
            } else if quiet >= Self.quietAfter {
                next[id] = .quiet(minutes: Int(quiet / 60))
            } else if let call = activity.calls.last, call.mark == .running, still >= Self.stalledAfter {
                let narration = Narration(call: call)
                next[id] = .stalled(command: narration.object ?? narration.verb, minutes: Int(still / 60))
            }
        }
        if next != stuck { stuck = next }
        guard let host else { return }
        for id in announcedStuck where next[id] == nil { host.hud.dismiss(id: stuckHUDID(id)) }
        announcedStuck.formIntersection(next.keys)
        guard quietUntil == nil, showsStuckCards, !openChamberIsInFront else { return }
        for (id, reason) in next where !announcedStuck.contains(id) && !stuckSnoozed.contains(id) {
            announcedStuck.insert(id)
            presentStuckCard(id, reason: reason)
        }
    }

    private func presentStuckCard(_ id: String, reason: StuckReason) {
        let session = state.sessions[id]
        let activity = state.activity[id] ?? SessionActivity()
        let (symbol, status, detail, keep): (String, String, String, String) = switch reason {
        case let .quiet(minutes):
            ("pause.fill", "Quiet for \(minutes) min", activity.currentCall.map { Narration(call: $0).sentence } ?? "No step running", "Keep waiting")
        case let .stalled(command, minutes):
            ("hourglass", "Running for \(minutes) min", command, "Keep waiting")
        case let .looping(command, failures):
            ("arrow.triangle.2.circlepath", "Going in circles", "\(command) failed \(failures) times", "Let it try")
        }
        let meta = [session?.project, serverLabel(forSession: id)].compactMap { $0 }.joined(separator: " · ")
        _ = host?.hud.present(DropletHUDRequest(
            id: stuckHUDID(id), duration: nil,
            accessibilityLabel: "\(session?.title ?? "A session"): \(status)", isExpanded: true, expandedContentHeight: 104
        ) {
            NoticeStrip(motion: .still, symbol: symbol, label: "Stuck?", tint: .yellow)
        } expanded: { [weak self] in
            self.map { droplet in NoticeCard(
                droplet: droplet, action: .stop(id),
                provider: session?.providerID ?? "", symbol: symbol, tint: .yellow, title: session?.title ?? "A session",
                status: status, meta: meta, detail: detail, style: .code,
                actions: [
                    NoticeAction(title: "Stop", role: .destructive) { self?.interrupt(sessionID: id) },
                    NoticeAction(title: keep, role: .quiet) { self?.snoozeStuck(id) },
                ],
                onOpen: { self?.openSession(id) }
            ) }
        })
    }

    /// Waves a stuck card off for the rest of the session's turn.
    func snoozeStuck(_ id: String) {
        stuckSnoozed.insert(id)
        host?.hud.dismiss(id: stuckHUDID(id))
    }

    // MARK: Voice

    static let voiceHUDID = "openchamber.voice"

    var voiceIsReady: Bool {
        host?.permissions.status(for: .microphone) == .granted && host?.permissions.status(for: .speechRecognition) == .granted
    }

    /// Asked from the settings pane, never from the notch.
    func requestVoicePermissions() async {
        _ = await host?.permissions.request(.microphone)
        _ = await host?.permissions.request(.speechRecognition)
        objectWillChange.send()
    }

    /// The shortcut: the first press starts listening for the session a reply
    /// goes to, the second sends what was said.
    func toggleVoice() {
        if voice != .idle { sendVoice(); return }
        guard let target = replyTarget else {
            host?.feedback.play(.failure)
            return
        }
        listen(.listening(sessionID: target, text: ""), for: state.sessions[target]?.title ?? "a session")
    }

    /// Listens for the first message of a new session in a project; the
    /// shortcut or Send starts it.
    func startVoiceSession(directory: String, serverID: String) {
        if voice != .idle { cancelVoice() }
        listen(.starting(directory: directory, serverID: serverID, text: ""), for: "a new session in \((directory as NSString).lastPathComponent)")
    }

    private func listen(_ target: VoiceState, for name: String) {
        guard let host else { return }
        guard voiceIsReady else {
            _ = host.workspace.openSettings()
            return
        }
        let capture = VoiceCapture(onText: { [weak self] text in
            guard let self else { return }
            switch voice {
            case let .listening(id, _): voice = .listening(sessionID: id, text: text)
            case let .starting(directory, serverID, _): voice = .starting(directory: directory, serverID: serverID, text: text)
            case .idle: break
            }
        }, onEnd: {})
        do {
            try capture.start()
        } catch {
            host.log.error("voice could not start: \(error.localizedDescription)")
            host.feedback.play(.failure)
            return
        }
        voiceCapture = capture
        voice = target
        _ = host.hud.present(DropletHUDRequest(
            id: Self.voiceHUDID, duration: nil, priority: .high,
            accessibilityLabel: "Listening for \(name)", isExpanded: true, expandedContentHeight: 104
        ) { [weak self] in
            if let self { VoiceStrip(droplet: self) }
        } expanded: { [weak self] in
            if let self { VoiceCard(droplet: self) }
        })
    }

    func sendVoice() {
        let current = voice
        cancelVoice()
        switch current {
        case let .listening(id, text):
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { send(words, to: id) }
        case let .starting(directory, serverID, text):
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { startSession(in: directory, on: serverID, prompt: words) }
        case .idle:
            break
        }
    }

    /// Projects to start a session in, the most recently active first: each
    /// top-level session's folder once per server, chats left out.
    var recentProjects: [(directory: String, serverID: String, name: String)] {
        var latest: [String: (directory: String, serverID: String, name: String, at: Date)] = [:]
        for session in state.sessions.values where session.parentID == nil && !session.isChat && !session.directory.isEmpty {
            guard let serverID = serverID(forSession: session.id) else { continue }
            let activity = state.activity[session.id]
            let at = [activity?.finishedAt, activity?.busySince].compactMap { $0 }.max() ?? .distantPast
            let key = serverID + "\n" + session.directory
            if let known = latest[key], known.at >= at { continue }
            let server = servers.count > 1 ? serverLabel(forSession: session.id) : nil
            latest[key] = (session.directory, serverID, [session.project, server].compactMap { $0 }.joined(separator: " · "), at)
        }
        return latest.values.sorted { $0.at != $1.at ? $0.at > $1.at : $0.name < $1.name }
            .prefix(10).map { ($0.directory, $0.serverID, $0.name) }
    }

    func cancelVoice() {
        voiceCapture?.stop()
        voiceCapture = nil
        voice = .idle
        host?.hud.dismiss(id: Self.voiceHUDID)
    }

    // MARK: While you were away

    static let awayHUDID = "openchamber.away"

    /// A turn that ended while you were gone, with a headline: the server's
    /// small model writes one when allowed, the message's first sentence until then.
    private func noteWhileAway(_ id: String, title: String, failed: Bool, isUpdate: Bool = false, text: String?, directory: String) {
        awayLog.append(AwayEntry(sessionID: id, title: title, failed: failed, isUpdate: isUpdate,
                                 headline: Formatting.headline(from: text) ?? (failed ? "the turn failed" : isUpdate ? "updated" : "finished"), diff: nil))
        guard writesHeadlines, let text, !text.isEmpty, !directory.isEmpty,
              let serverID = serverID(forSession: id), let client = clients[serverID] else { return }
        let verb = failed ? "ran into" : isUpdate ? "reported" : "did"
        let ask = "In eight words at most, say what this coding agent \(verb). Answer with those words only.\n\n"
            + String(text.prefix(2_000))
        Task {
            guard let line = try? await client.generate(prompt: ask, directory: directory),
                  let headline = Formatting.headline(from: line),
                  let index = awayLog.lastIndex(where: { $0.sessionID == id }) else { return }
            awayLog[index].headline = headline
        }
    }

    /// One card for everything that happened while you were gone, instead of
    /// the pile of cards nobody saw.
    private func cameBack(awaySince since: Date) {
        let log = awayLog
        awayLog = []
        let minutes = Int(Date().timeIntervalSince(since) / 60)
        guard quietUntil == nil, recapsAway, minutes >= 5, let host else { return }
        let waiting = state.waitingSessionIDs
        // The latest turn of each session.
        var seen = Set(waiting)
        let ended = log.reversed().filter { seen.insert($0.sessionID).inserted }
        guard !ended.isEmpty || !waiting.isEmpty else { return }
        let rows = min(4, ended.count + waiting.count)
        let updates = ended.filter(\.isUpdate).count
        let done = ended.count - updates
        let awaySummary = [
            done > 0 || updates == 0 ? "\(done) done" : nil,
            updates > 0 ? (updates == 1 ? "1 update" : "\(updates) updates") : nil,
            "\(waiting.count) waiting",
        ].compactMap { $0 }.joined(separator: ", ")
        _ = host.hud.present(DropletHUDRequest(
            id: Self.awayHUDID, duration: 30,
            accessibilityLabel: "While you were away: \(awaySummary)", isExpanded: true,
            expandedContentHeight: CGFloat(30 + rows * 22 + 44)
        ) {
            NoticeStrip(motion: .still, symbol: "moon.fill", label: "While away", tint: AdaptiveColors.notchSurfacePrimaryText)
        } expanded: { [weak self] in
            if let self {
                AwayCard(droplet: self, minutes: minutes, ended: ended, waiting: waiting)
            }
        })
    }

    // MARK: Copied errors

    static let clipboardHUDID = "openchamber.clipboard"

    /// Offers an error you just copied to the session it most likely belongs
    /// to. Nothing is sent until you press Send.
    private func offerCopiedError(_ text: String) {
        guard quietUntil == nil, offersCopiedErrors, !presenting, !openChamberIsInFront, let host,
              let target = clipboardTarget(for: text), let session = state.sessions[target] else { return }
        let meta = ["You copied an error", session.project, serverLabel(forSession: target)].compactMap { $0 }.joined(separator: " · ")
        let excerpt = text.split(separator: "\n", omittingEmptySubsequences: true).prefix(2).joined(separator: "\n")
        _ = host.hud.present(DropletHUDRequest(
            id: Self.clipboardHUDID, duration: 12, accessibilityLabel: "Send the copied error to \(session.title)?",
            isExpanded: true, expandedContentHeight: 104
        ) {
            NoticeStrip(motion: .still, symbol: "doc.on.clipboard", label: "Error", tint: .red)
        } expanded: { [weak self] in
            self.map { droplet in NoticeCard(
                droplet: droplet, action: .message(target),
                provider: session.providerID ?? "", symbol: "doc.on.clipboard", tint: AdaptiveColors.notchSurfacePrimaryText,
                title: "Send to \(session.title)?", status: "", meta: meta, detail: excerpt, style: .code,
                actions: [
                    NoticeAction(title: "Send", role: .accent) {
                        self?.send("I copied this error:\n\n```\n\(text.prefix(8_000))\n```", to: target, closing: Self.clipboardHUDID)
                    },
                    NoticeAction(title: "Not now", role: .quiet) { self?.host?.hud.dismiss(id: Self.clipboardHUDID) },
                ],
                onOpen: { self?.openSession(target) }
            ) }
        })
    }

    /// The session whose project the error names, busy ones first, else the
    /// session a reply would go to.
    private func clipboardTarget(for text: String) -> String? {
        // An error names a machine's folder as the machine does, not as the hub lists it.
        let named = state.sessions.values
            .filter { $0.ownerID == nil && !$0.directory.isEmpty
                && (text.contains(MachinePath.split($0.directory)?.path ?? $0.directory) || !$0.isChat && text.contains("/\($0.folder)/")) }
            .max { lhs, rhs in
                let a = state.activity[lhs.id], b = state.activity[rhs.id]
                return (a?.isBusy == true ? 1 : 0, a?.finishedAt ?? .distantPast) < (b?.isBusy == true ? 1 : 0, b?.finishedAt ?? .distantPast)
            }
        return named?.id ?? replyTarget
    }

    // MARK: Starting sessions

    /// A new session in a project, by folder name or path, with its first message.
    func startSession(project: String, prompt: String) {
        let path = (project as NSString).expandingTildeInPath
        let known = state.sessions.values.first {
            // A chat's folder is its own: a new session never goes into one by name.
            path.hasPrefix("/") ? (MachinePath.split($0.directory)?.path ?? $0.directory) == path
                : !$0.isChat && $0.folder.caseInsensitiveCompare(project) == .orderedSame
        }
        let directory = known?.directory ?? (path.hasPrefix("/") ? path : nil)
        let serverID = known.flatMap { serverID(forSession: $0.id) }
            ?? (servers.contains { $0.isLocal } ? ChamberServer.localID : servers.first?.id)
        guard let directory, let serverID else {
            host?.log.error("no project \"\(project)\" to start a session in")
            host?.feedback.play(.failure)
            return
        }
        startSession(in: directory, on: serverID, prompt: prompt)
    }

    private func startSession(in directory: String, on serverID: String, prompt: String) {
        guard !prompt.isEmpty else { return }
        deliver(PromptDraft(title: "", serverID: serverID, directory: directory, action: .start(UUID())), text: prompt)
    }

    private func deliver(_ target: PromptDraft, text: String, fromEditor: Bool = false) {
        let queue = target.sessionID.flatMap { state.activity[$0] }?.isBusy == true
        perform(target.action, on: target.serverID, success: queue ? .queued : .sent) { [self] client, serverID in
            if fromEditor && presenting { throw OpenChamberError.silent }
            let directory = target.directory
            let id: String
            if let existing = target.sessionID {
                id = existing
            } else {
                guard let session = try await client.createSession(directory: directory) else { throw OpenChamberError.invalidResponse }
                try Task.checkCancellation()
                apply(.sessionsListed([session]), from: serverID)
                id = session.id
                // A failed first prompt retries in the session we already created.
                if fromEditor { draft?.sessionID = id }
            }
            if fromEditor && (presenting || clients[serverID] !== client || actions[.undo(id)] == .sending || actions[.restore(id)] == .sending) {
                throw OpenChamberError.silent
            }
            try await client.prompt(sessionID: id, text: text, queue: queue, directory: directory)
            if fromEditor, !Task.isCancelled { cancelDraft() }
        }
    }

    // MARK: Presenting

    /// A waiting page can arrive before its tool event. Prefer that event; a
    /// reconnect may need a history read to tell the page from a secret.
    private func resolvePages(in merged: inout ActivityState) {
        let pages = merged.pages + merged.laterPages
        guard !pages.isEmpty || !pageLookups.isEmpty || !pageDetails.isEmpty else { return }
        let pending = Set(pages.map(\.requestID))
        for key in pageLookups.keys where !pending.contains(key) {
            pageLookups.removeValue(forKey: key)?.cancel()
        }
        pageDetails = pageDetails.filter { pending.contains($0.key) }
        for page in pages {
            if page.id.hasPrefix("workflow:") {
                pageDetails[page.requestID] = merged.details(for: page)
                continue
            }
            if let detail = merged.details(for: page) {
                pageDetails[page.requestID] = detail
                pageLookups.removeValue(forKey: page.requestID)?.cancel()
                continue
            }
            guard pageDetails[page.requestID] == nil, pageLookups[page.requestID] == nil,
                  let route = places.destination(for: page), let client = clients[route.serverID] else { continue }
            pageLookups[page.requestID] = Task { [weak self] in
                var request = page
                request.directory = route.directory
                var detail = try? await client.renderedPage(request)
                if detail == nil {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    detail = try? await client.renderedPage(request, recentOnly: true)
                }
                guard let self, !Task.isCancelled else { return }
                pageLookups[page.requestID] = nil
                if clients[route.serverID] === client { pageDetails[page.requestID] = detail ?? page }
                publish()
            }
        }
        merged.pages = merged.pages.map { pageDetails[$0.requestID] ?? $0 }
        merged.laterPages = merged.laterPages.map { pageDetails[$0.requestID] ?? $0 }
    }

    /// Merges the servers, recomputes the phase and pushes it to the notch and
    /// the lock screen. Cheap to call often: the host diffs before it redraws.
    private func publish(now: Date = Date()) {
        var merged = ActivityState.merged(servers.compactMap { serverStates[$0.id]?.activity })
        resolvePages(in: &merged)
        if merged != state {
            // Invalidate actions even when only a reconnect snapshot revealed the next turn.
            for (hud, target) in resultHUDs where merged.activity[target.id]?.endedAt != target.end {
                host?.hud.dismiss(id: hud)
                resultHUDs[hud] = nil
            }
            for id in turnDiffs.keys where merged.activity[id]?.finishedAt != state.activity[id]?.finishedAt {
                turnDiffs[id] = nil
            }
            let ids = Set(merged.requests.map(\.id))
            requestSince = requestSince.filter { ids.contains($0.key) }
            for id in ids where requestSince[id] == nil { requestSince[id] = now }
            state = merged
            if let draft, let question = draft.question, actions[draft.action] != .sending,
               state.current(question)?.fields != question.fields { cancelDraft() }
        }
        announceNewPermissions()
        announceNewForms()
        announceWorkflowApprovals()

        let next = state.phase(at: now)
        if next != phase { phase = next }
        if case .waiting = phase { waitingSince = waitingSince ?? now } else { waitingSince = nil }

        if !showsActivity(phase) {
            activitySubject.send(nil)
            lockScreenSubject.send(nil)
        } else {
            activitySubject.send(LiveActivityState(
                priority: Self.band(of: phase),
                accessibilityTitle: "OpenChamber",
                accessibilityValue: { [weak self] in self?.liveValue(now: Date()) ?? "" },
                isInteractive: false,
                joinsPersistentActivitySet: true,
                compactPresentation: nil,
                expandedWidgetID: Self.widgetID.rawValue
            ))
            lockScreenSubject.send(LockScreenStatusEntry(
                id: "openchamber.phase",
                systemImage: "cube",
                text: Self.summary(of: phase, now: now),
                detail: "OpenChamber",
                roundedCenterText: Self.badge(of: phase),
                roundedBottomText: "OpenChamber"
            ))
        }
        menuBarSubject.send(showsMenuBarStatus ? Self.menuBarStatus(of: phase) : nil)
        updateStuck(now: now)
        updateTicker()
    }

    /// Phases move with the clock (a retry comes due, a finish fades, a
    /// failure times out), so a one-second tick runs while anything is shown
    /// and stops the moment the notch has nothing to say.
    private func updateTicker() {
        if phase == .idle {
            ticker?.cancel()
            ticker = nil
        } else if ticker == nil {
            ticker = Timer.publish(every: 1, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] date in self?.publish(now: date) }
        }
    }

    private func hudID(_ permissionID: String) -> String { "openchamber.permission.\(permissionID)" }

    /// A card for each new request, up until it is answered here or anywhere
    /// else. "Always" is not offered here: a standing rule is not something to
    /// grant from a card that passes in front of you.
    private func announceNewPermissions() {
        let current = Set(state.permissions.map(\.id))
        for gone in announcedPermissions.subtracting(current) { host?.hud.dismiss(id: hudID(gone)) }
        announcedPermissions.formIntersection(current)
        announcedHeld = announcedHeld.filter { current.contains($0.key) }

        guard showsPermissionCards, let host else { return }
        for permission in state.permissions {
            let held = state.heldReasons[permission.id]
            if announcedPermissions.contains(permission.id) {
                // Auto-approval says why it held a request after the card is up:
                // the same id redraws the card in place with the reason.
                guard let held, announcedHeld[permission.id] != held else { continue }
            }
            announcedPermissions.insert(permission.id)
            announcedHeld[permission.id] = held
            let session = state.sessions[permission.sessionID]
            let command = permission.resources.joined(separator: "\n")
            let verb = Formatting.permissionVerb(permission.action)
            let meta = [held, session?.project, serverLabel(forSession: permission.sessionID)].compactMap { $0 }.joined(separator: " · ")
            let request = DropletHUDRequest(
                id: hudID(permission.id),
                duration: nil,
                priority: .high,
                accessibilityLabel: "\(session?.title ?? "A session") asks to \(verb)",
                isExpanded: true,
                expandedContentHeight: 104
            ) {
                PermissionStrip(action: permission.action)
            } expanded: { [weak self] in
                // The host keeps these builders, so they hold the droplet weakly.
                self.map { droplet in NoticeCard(
                    droplet: droplet, action: .permission(permission.id),
                    provider: session?.providerID ?? "", symbol: "hand.raised.fill", tint: .orange,
                    title: session?.title ?? "A session", status: "Wants to \(verb)", meta: meta,
                    detail: command.isEmpty ? permission.action : command, style: .code,
                    actions: [
                        NoticeAction(title: "Allow once", role: .accent) { self?.reply(to: permission, decision: "once") },
                        NoticeAction(title: "Reject", role: .destructive) { self?.reply(to: permission, decision: "reject") },
                    ],
                    permission: permission,
                    onOpen: { self?.openSession(permission.sessionID) }
                ) }
            }
            _ = host.hud.present(request)
        }
    }

    private static let doneHUDID = "openchamber.done"
    private static let updateHUDID = "openchamber.update"
    private static let failedHUDID = "openchamber.failed"
    private func formHUDID(_ formID: String) -> String { "openchamber.form.\(formID)" }

    enum EndAnnouncement: Equatable {
        case none, failed, done, leadUpdate
    }

    /// What a finished turn asks the notch to say: a lead owns an ongoing
    /// direction, so its autonomous wakes stay quiet and its replies to you
    /// read as updates rather than finished work.
    nonisolated static func endAnnouncement(for session: SessionInfo?, activity: SessionActivity?, outcome: ExecutionOutcome) -> EndAnnouncement {
        guard outcome != .interrupted, let session, session.parentID == nil, session.ownerID == nil else { return .none }
        if outcome == .failed { return .failed }
        if activity?.replyForm != nil { return .none }
        if session.isLead {
            guard activity?.fromUser == true, activity?.askedQuestion != true else { return .none }
            return .leadUpdate
        }
        return .done
    }

    /// OpenChamber in front already shows what the cards would say.
    private var openChamberIsInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == DesktopLinks.bundleID
    }

    /// A card when a turn ends or fails, the way OpenChamber's own notifications
    /// word it: the session, its project, and the last message or the error.
    /// A subagent's turn is part of its parent's, and a session we have no
    /// record of yet could be one, so neither says anything. A session that
    /// works for another reports to it, not to you: only its lines count.
    private func announceEnd(of id: String, outcome: ExecutionOutcome, error: String?, turn: TimeInterval?) {
        guard outcome != .interrupted, let host, let session = state.sessions[id], session.parentID == nil else { return }
        let activity = state.activity[id]
        let announcement = Self.endAnnouncement(for: session, activity: activity, outcome: outcome)
        let place = [session.project, serverLabel(forSession: id)].compactMap { $0 }
        let open: @MainActor () -> Void = { [weak self] in self?.openSession(id) }
        // Whether a card may show; what the turn changed is counted either way.
        let showsCard = quietUntil == nil && !openChamberIsInFront && announcement != .none
        let last = activity?.replyForm?.title ?? activity?.lastText
        let logAway = announcement != .none
            || (session.ownerID == nil && activity?.replyForm != nil && (!session.isLead || activity?.fromUser == true))
        if quietUntil == nil, awayWatcher?.awaySince != nil, recapsAway, logAway {
            noteWhileAway(id, title: session.title, failed: outcome == .failed, isUpdate: session.isLead && outcome == .succeeded,
                          text: outcome == .failed ? error : last, directory: session.directory)
        }
        if outcome == .failed {
            guard showsCard, showsFailureCards, let end = activity?.failedAt else { return }
            let replies = quickReplies(for: id)
            resultHUDs[Self.failedHUDID] = ResultTarget(id: id, end: end)
            _ = host.hud.present(DropletHUDRequest(
                id: Self.failedHUDID, duration: 12, priority: .high,
                accessibilityLabel: "\(session.title) failed", isExpanded: true, expandedContentHeight: replies.isEmpty ? 72 : 108
            ) {
                NoticeStrip(motion: .failed, symbol: "exclamationmark.triangle.fill", label: "Failed", tint: .red)
            } expanded: { [weak self] in
                self.map { droplet in NoticeCard(
                    droplet: droplet, action: .message(id),
                    provider: session.providerID ?? "", symbol: "exclamationmark", tint: .red, title: session.title,
                    status: ["Failed", turn.map { "after \(Formatting.elapsed($0))" }].compactMap { $0 }.joined(separator: " "),
                    meta: place.joined(separator: " · "), detail: error ?? "The turn failed.", style: .code,
                    actions: droplet.replyActions(replies, to: id, endingAt: end, closing: Self.failedHUDID), onOpen: open
                ) }
            })
            return
        }

        let carded = showsCard && showsDoneCards
        let now = Date()
        if carded, announcement == .done { recentTurnEnds = recentTurnEnds.filter { now.timeIntervalSince($0) < 5 } + [now] }
        let others = recentTurnEnds.count - 1
        let prompt = activity?.promptID
        let end = activity?.finishedAt
        let client = serverID(forSession: id).flatMap { clients[$0] }
        Task { [weak self] in
            // What the turn changed rides on the card when the server says in time;
            // a slow answer does not hold the card back.
            var diff: TurnDiff?
            if let client, let prompt {
                diff = await Self.within(seconds: 1.5) { try? await client.turnDiff(sessionID: id, from: prompt, directory: session.directory) }
            }
            guard let self, let host = self.host else { return }
            if let diff, !diff.isEmpty {
                countToday { $0.lines.additions += diff.additions; $0.lines.deletions += diff.deletions; $0.lines.files += diff.files }
            }
            // A slow diff must never attach an undo or a reply to the next turn.
            guard let end, state.activity[id]?.finishedAt == end, state.activity[id]?.promptID == prompt else { return }
            if let diff, !diff.isEmpty {
                turnDiffs[id] = diff
                if let index = awayLog.lastIndex(where: { $0.sessionID == id }) { awayLog[index].diff = diff }
            }
            guard carded, quietUntil == nil else { return }
            let changed: TurnDiff? = diff?.isEmpty == false ? diff : nil
            let undoable = changed != nil && prompt != nil
            if announcement == .leadUpdate {
                presentLeadUpdateHUD(id, endingAt: end, session: session, meta: place.reversed().joined(separator: " · "),
                                     diff: changed, last: last, undoable: undoable, open: open)
                return
            }
            let replies = quickReplies(for: id)
            let height = NoticeCard.doneHeight(detail: last, hasReplies: !replies.isEmpty, presenting: presenting)
            let status = ["Done", turn.map { "in \(Formatting.elapsed($0))" }].compactMap { $0 }.joined(separator: " ")
            let meta = ((others > 0 ? ["+\(others) more"] : []) + place.reversed()).joined(separator: " · ")
            resultHUDs[Self.doneHUDID] = ResultTarget(id: id, end: end)
            _ = host.hud.present(DropletHUDRequest(
                id: Self.doneHUDID, duration: replies.isEmpty ? 5 : 10,
                accessibilityLabel: "\(session.title) is done", isExpanded: true, expandedContentHeight: height
            ) {
                NoticeStrip(motion: .still, symbol: "checkmark.circle.fill", label: others > 0 ? "\(others + 1) done" : "Done", tint: .green)
            } expanded: { [weak self] in
                self?.doneCard(id, endingAt: end, session: session, status: status, meta: meta, diff: changed, last: last,
                               replies: replies, undoable: undoable, open: open)
            })
        }
    }

    private func doneCard(
        _ id: String, endingAt end: Date, session: SessionInfo, status: String, meta: String, diff: TurnDiff?, last: String?,
        replies: [String], undoable: Bool, open: @escaping @MainActor () -> Void
    ) -> NoticeCard {
        var undo: (@MainActor () -> Void)?
        if undoable { undo = { [weak self] in self?.undoTurn(id, endingAt: end) } }
        return NoticeCard(
            droplet: self, action: .message(id),
            provider: session.providerID ?? "", symbol: "checkmark", tint: .green, title: session.title,
            status: status, meta: meta, diff: diff, detail: last, style: .done,
            actions: replyActions(replies, to: id, endingAt: end, closing: Self.doneHUDID), onUndo: undo, onOpen: open
        )
    }

    private func presentLeadUpdateHUD(
        _ id: String, endingAt end: Date, session: SessionInfo, meta: String, diff: TurnDiff?, last: String?,
        undoable: Bool, open: @escaping @MainActor () -> Void
    ) {
        guard let host else { return }
        let height = NoticeCard.doneHeight(detail: last, hasReplies: false, presenting: presenting)
        resultHUDs[Self.updateHUDID] = ResultTarget(id: id, end: end)
        _ = host.hud.present(DropletHUDRequest(
            id: Self.updateHUDID, duration: 5,
            accessibilityLabel: "\(session.title) posted an update", isExpanded: true, expandedContentHeight: height
        ) {
            NoticeStrip(motion: .still, symbol: "bubble.left.fill", label: "Update", tint: .blue)
        } expanded: { [weak self] in
            self?.leadUpdateCard(id, endingAt: end, session: session, meta: meta, diff: diff, last: last,
                                 undoable: undoable, open: open)
        })
    }

    private func leadUpdateCard(
        _ id: String, endingAt end: Date, session: SessionInfo, meta: String, diff: TurnDiff?, last: String?,
        undoable: Bool, open: @escaping @MainActor () -> Void
    ) -> NoticeCard {
        var undo: (@MainActor () -> Void)?
        if undoable { undo = { [weak self] in self?.undoTurn(id, endingAt: end) } }
        return NoticeCard(
            droplet: self, action: .message(id),
            provider: session.providerID ?? "", symbol: "ellipsis", tint: .blue, title: session.title,
            status: "Lead update", meta: meta, diff: diff, detail: last, style: .update,
            actions: [], onUndo: undo, onOpen: open
        )
    }

    /// The quick replies as a card's buttons, the first in accent.
    private func replyActions(_ texts: [String], to id: String, endingAt end: Date, closing hud: String) -> [NoticeAction] {
        texts.enumerated().map { index, text in
            NoticeAction(title: text, role: index == 0 ? .accent : .quiet) { [weak self] in
                self?.send(text, to: id, closing: hud, replyingTo: end)
            }
        }
    }

    /// The work's answer, or nil when it takes longer than `seconds`.
    private nonisolated static func within<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// A card for each new question, up until it is answered.
    private func announceNewForms() {
        let asks = state.questions
        let current = Set(asks.map(\.requestID))
        for gone in announcedForms.subtracting(current) { host?.hud.dismiss(id: formHUDID(gone)) }
        announcedForms.formIntersection(current)

        guard showsQuestionCards, let host else { return }
        for form in asks where !announcedForms.contains(form.requestID) && pageLookups[form.requestID] == nil {
            if form.id.hasPrefix("workflow:") && form.workflowID == nil { continue }
            announcedForms.insert(form.requestID)
            guard !openChamberIsInFront else { continue }
            let session = state.sessions[form.sessionID]
            let title = state.questionSource(form)
            let meta = ([form.moreQuestions > 0 ? "+\(form.moreQuestions) more" : nil, session?.project, serverLabel(forSession: form.sessionID)])
                .compactMap { $0 }.joined(separator: " · ")
            let buttons = QuestionButtons(answerActions(for: form), presenting: presenting)
            _ = host.hud.present(DropletHUDRequest(
                id: formHUDID(form.requestID), duration: nil, priority: .high,
                accessibilityLabel: "\(title) asks a question", isExpanded: true, expandedContentHeight: buttons.height
            ) {
                NoticeStrip(motion: .waiting, symbol: "questionmark.bubble.fill", label: "Question", tint: .orange)
            } expanded: { [weak self] in
                self.map { droplet in NoticeCard(
                    droplet: droplet, action: .form(form.requestID),
                    provider: session?.providerID ?? "", symbol: "questionmark", tint: .orange,
                    title: title, status: "Asks", meta: meta, detail: form.title, style: .question,
                    question: form, questionButtons: buttons,
                    onOpen: { self?.openSession(form.sessionID) }
                ) }
            })
        }
    }

    func answerActions(for form: PendingForm) -> (options: [NoticeAction], editor: NoticeAction) {
        let edit: @MainActor () -> Void = { [weak self] in self?.editAnswer(form) }
        let editor = NoticeAction(title: form.canAnswer ? "Answer…" : "Answer in OpenChamber", role: .accent, run: edit)
        guard let choice = form.choice, form.context == nil else { return ([], editor) }
        let shown = choice.options.prefix(3)
        guard shown.allSatisfy({ !$0.label.isEmpty && !$0.label.contains(where: \.isNewline) }) else { return ([], editor) }
        var actions = shown.map { option in
            NoticeAction(title: option.label, role: option.recommended ? .accent : .quiet) { [weak self] in
                self?.answer(form, with: QuestionAnswers(picks: [choice.key: [option.value]]))
            }
        }
        if form.isPage || form.acceptsNote(for: choice) || choice.custom || choice.options.count > shown.count || choice.options.contains(where: { $0.detail != nil }) {
            actions.append(NoticeAction(title: "More…", role: .quiet, run: edit))
        }
        return (actions, editor)
    }

    // MARK: Workflows and failover

    private func workflowHUDID(_ runID: String) -> String { "openchamber.workflow.\(runID)" }

    /// A card for each run waiting for approval, until it is approved or
    /// declined here or in OpenChamber.
    private func announceWorkflowApprovals() {
        let waiting = state.workflowsAwaitingApproval
        let current = Set(waiting.map(\.id))
        for gone in announcedWorkflows.subtracting(current) { host?.hud.dismiss(id: workflowHUDID(gone)) }
        announcedWorkflows.formIntersection(current)

        guard showsPermissionCards, let host else { return }
        for run in waiting where !announcedWorkflows.contains(run.id) {
            announcedWorkflows.insert(run.id)
            let session = run.parentSessionID.flatMap { state.sessions[$0] }
            let meta = [session?.project, workflowServer(run)?.label].compactMap { $0 }.joined(separator: " · ")
            var open: (@MainActor () -> Void)?
            if let id = run.parentSessionID { open = { [weak self] in self?.openSession(id) } }
            _ = host.hud.present(DropletHUDRequest(
                id: workflowHUDID(run.id), duration: nil,
                accessibilityLabel: "Workflow \(run.name) waits for your approval", isExpanded: true, expandedContentHeight: 104
            ) {
                NoticeStrip(motion: .waiting, symbol: "square.stack.3d.up.fill", label: "Workflow", tint: .orange)
            } expanded: { [weak self] in
                self.map { droplet in NoticeCard(
                    droplet: droplet, action: .workflow(run.id),
                    provider: session?.providerID ?? "", symbol: "square.stack.3d.up.fill", tint: .orange,
                    title: run.name, status: "Wants to run", meta: meta,
                    detail: Formatting.workflowPlan(run), style: .text,
                    actions: [
                        NoticeAction(title: "Approve", role: .accent) { self?.decide(run, approve: true) },
                        NoticeAction(title: "Decline", role: .quiet) { self?.decide(run, approve: false) },
                    ],
                    onOpen: open
                ) }
            })
        }
    }

    func decide(_ run: WorkflowRun, approve: Bool) {
        guard state.workflowsAwaitingApproval.contains(run), let server = workflowServer(run) else { return }
        // A machine's run goes through this Mac's hub, which finds the machine by the run's folder.
        let folder = places.viaHub(server.id) ? server.nodeID.flatMap { node in run.directory.map { MachinePath.key(nodeID: node, path: $0) } } : nil
        perform(.workflow(run.id), on: folder == nil ? server.id : ChamberServer.localID, success: approve ? .approved : .rejected) { client, _ in
            try await client.workflow(run.id, approve ? "approve" : "decline", directory: folder)
        }
    }

    /// A run that finished or failed. One you stopped or declined says nothing.
    private func announceWorkflowEnd(_ run: WorkflowRun) {
        guard run.state == .completed || run.state == .failed else { return }
        let failed = run.state == .failed
        announceNews("openchamber.workflow.end.\(run.id)", session: run.parentSessionID, title: run.name,
                     status: failed ? "Workflow failed" : "Workflow finished", strip: failed ? "Failed" : "Done",
                     detail: failed ? run.error ?? Formatting.workflowTally(run) : run.resultPreview.map { Formatting.tail($0, limit: 160) } ?? Formatting.workflowTally(run),
                     symbol: failed ? "exclamationmark" : "checkmark", tint: failed ? .red : .green, duration: failed ? 12 : 5)
    }

    /// A session moved on when its account or model ran out.
    private func announceFailover(_ failover: LimitFailover, on serverID: String) {
        let title = state.sessions[failover.sessionID]?.title ?? "A session"
        let status, detail: String
        switch failover.change {
        case let .account(from, to):
            status = "Switched account"
            detail = "\(from.map { "\($0) ran out" } ?? "Its account ran out"); now on \(to)"
        case let .model(from, toProvider, to):
            let models = serverStates[places.runner(of: failover.sessionID) ?? serverID]?.models
            let fromName = models?["\(failover.providerID)/\(from)"]?.name ?? from
            status = "Switched model"
            detail = "\(fromName) ran out; now on \(models?["\(toProvider)/\(to)"]?.name ?? to)"
        }
        announceNews("openchamber.failover.\(failover.sessionID)", session: failover.sessionID, title: title,
                     status: status, strip: "Switched", detail: detail, symbol: "arrow.triangle.swap", tint: .blue)
    }

    // MARK: Usage

    /// OpenChamber asks each provider's API on every call, and only Claude's
    /// is cached server-side, so this never polls on a tight loop: on connect,
    /// when a turn ends, when the widget appears, and every five minutes while
    /// something is busy.
    func refreshUsage(ifOlderThan age: TimeInterval) {
        for server in servers { refreshUsage(on: server.id, ifOlderThan: age) }
    }

    /// A machine of this Mac's hub is asked through the hub, as Desktop asks it.
    private func refreshUsage(on serverID: String, ifOlderThan age: TimeInterval) {
        let viaHub = places.viaHub(serverID)
        let directory = viaHub ? servers.first { $0.id == serverID }?.nodeID.map(MachinePath.settings) : nil
        guard let client = clients[viaHub ? ChamberServer.localID : serverID], !viaHub || directory != nil,
              usageRefreshes[serverID] == nil else { return }
        if let fetched = serverStates[serverID]?.usageFetchedAt, Date().timeIntervalSince(fetched) < age { return }
        usageRefreshes[serverID] = Task {
            defer { usageRefreshes[serverID] = nil }
            guard let ids = try? await client.quotaProviderIDs(directory: directory) else { return }
            var results: [ProviderQuota] = []
            for id in ids {
                if let quota = try? await client.quota(providerID: id, directory: directory) { results.append(quota) }
            }
            serverStates[serverID]?.usage = ProviderQuota.distinct(results)
            serverStates[serverID]?.usageFetchedAt = Date()
            warnAboutUsage()
            scheduleBusyUsageRefresh(on: serverID)
        }
    }

    private func scheduleBusyUsageRefresh(on serverID: String) {
        guard places.isBusy(serverID) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard let self, self.places.isBusy(serverID) else { return }
            self.refreshUsage(on: serverID, ifOlderThan: 290)
        }
    }

    /// One notice per window and threshold until that window resets.
    private func warnAboutUsage() {
        guard warnsAboutUsage, let host else { return }
        for provider in usage {
            for window in provider.windows {
                guard let used = window.usedPercent,
                      let threshold = [95.0, 80.0].first(where: { used >= $0 }) else { continue }
                let key = "\(provider.id).\(window.id).\(Int(threshold)).\(window.resetAt?.timeIntervalSince1970 ?? 0)"
                guard usageWarnings.insert(key).inserted, quietUntil == nil else { continue }
                let name = ["\(provider.name) \(Formatting.windowLabel(window, in: provider))", provider.server].compactMap { $0 }.joined(separator: " · ")
                newsHUDs.insert("openchamber.usage")
                _ = host.hud.present(DropletHUDRequest(id: "openchamber.usage", duration: 4, accessibilityLabel: "\(name) at \(Int(used))%") {
                    UsageStrip(provider: provider.provider, percent: used, label: name)
                })
            }
        }
    }

    // MARK: News

    /// Something that happened outside a turn and asks for nothing: a card
    /// like a finished turn's, gone by itself. `strip` is the state in a word,
    /// short enough to stay clear of the camera.
    private func announceNews(
        _ id: String, session sessionID: String?, title: String, status: String, strip: String, detail: String? = nil,
        symbol: String, tint: Color, duration: TimeInterval = 5
    ) {
        guard quietUntil == nil, showsNewsCards, !openChamberIsInFront, let host else { return }
        newsHUDs.insert(id)
        let session = sessionID.flatMap { state.sessions[$0] }
        let meta = [session?.project, sessionID.flatMap(serverLabel(forSession:))].compactMap { $0 }.joined(separator: " · ")
        var open: (@MainActor () -> Void)?
        if let sessionID { open = { [weak self] in self?.openSession(sessionID) } }
        _ = host.hud.present(DropletHUDRequest(
            id: id, duration: duration,
            accessibilityLabel: "\(title): \(status)", isExpanded: true, expandedContentHeight: detail == nil ? 36 : 72
        ) {
            NoticeStrip(motion: .still, symbol: symbol, label: strip, tint: tint)
        } expanded: { [weak self] in
            self.map { droplet in NoticeCard(
                droplet: droplet,
                provider: session?.providerID ?? "", symbol: symbol, tint: tint, title: title, status: status,
                meta: meta, detail: detail, style: .text, onOpen: open
            ) }
        })
    }

    // MARK: Formatting

    static func summary(of phase: ActivityPhase, now: Date) -> String {
        switch phase {
        case .idle: return "Idle"
        case let .working(sessions, since):
            let elapsed = Formatting.elapsed(now.timeIntervalSince(since))
            return sessions == 1 ? "Working, \(elapsed)" : "\(sessions) sessions, \(elapsed)"
        case let .retrying(attempt, _, at): return "Retry \(attempt) in \(Formatting.elapsed(at.timeIntervalSince(now)))"
        case .finishing: return "Done"
        case let .waiting(count): return count == 1 ? "Needs you" : "\(count) need you"
        case .failed: return "Failed"
        }
    }

    /// `1 needs you · 3 running`: the whole state, so a list under it is not read as all waiting.
    /// `short` leaves out what runs.
    func standing(at now: Date, short: Bool = false) -> String {
        guard case let .waiting(count) = phase else { return Self.summary(of: phase, now: now) }
        let busy = short ? 0 : state.runningSessionIDs.count
        return (["\(count) \(count == 1 ? "needs" : "need") you"] + (busy > 0 ? ["\(busy) running"] : [])).joined(separator: " · ")
    }

    /// The readout beside Droppy's menu bar icon, as short as it gets: how
    /// many need you, else how many run, and nothing when nothing does.
    static func menuBarStatus(of phase: ActivityPhase) -> DropletCommandCenterLiveStatus? {
        switch phase {
        case let .waiting(count):
            .init(text: "\(count)", systemImage: "hand.raised.fill", accessibilityLabel: "OpenChamber: \(count) waiting for you", tintHex: "#FF9F0A")
        case .failed:
            .init(text: "Failed", systemImage: "exclamationmark.triangle.fill", accessibilityLabel: "OpenChamber: a turn failed", tintHex: "#FF453A")
        case .retrying:
            .init(text: "Retry", systemImage: "arrow.clockwise", accessibilityLabel: "OpenChamber: retrying")
        case let .working(sessions, _):
            .init(text: "\(sessions)", systemImage: "cube.fill", accessibilityLabel: "OpenChamber: \(sessions) running")
        case .finishing, .idle:
            nil
        }
    }

    /// The band the notch row asks for: agents at work run and end; a session
    /// waiting on you or one that failed is something to act on now.
    static func band(of phase: ActivityPhase) -> DropletLiveActivityPriority {
        switch phase {
        case .waiting, .failed: return .attention
        case .working, .retrying, .finishing, .idle: return .progress
        }
    }

    /// What the notch row reads, asked for by Droppy when it needs it. It
    /// carries a clock, the time worked or waited, because Droppy stands down
    /// a progress or attention row that reads the same for 30 minutes.
    private func liveValue(now: Date) -> String {
        let phase = state.phase(at: now)
        let summary = Self.summary(of: phase, now: now)
        guard case .waiting = phase, let waitingSince else { return summary }
        return "\(summary), \(Formatting.elapsed(now.timeIntervalSince(waitingSince)))"
    }

    static func badge(of phase: ActivityPhase) -> String {
        switch phase {
        case let .working(sessions, _): return "\(sessions)"
        case let .waiting(count): return "\(count)"
        case .failed: return "!"
        case .retrying: return "↻"
        case .finishing: return "✓"
        case .idle: return ""
        }
    }

    /// The agent whose mascot the notch shows: the session that waits on you,
    /// else the one that has run longest.
    var leadProvider: String? {
        let id = state.waitingSessionIDs.first ?? state.busySessionIDs.first
        return id.flatMap { state.sessions[$0]?.providerID }
    }

    /// The agent of the turn that ended last, which hops on the notch.
    var lastFinishedProvider: String? {
        state.activity
            .filter { state.sessions[$0.key]?.isLead != true }
            .compactMap { id, activity in activity.finishedAt.map { (id, $0) } }
            .max { $0.1 < $1.1 }
            .flatMap { state.sessions[$0.0]?.providerID }
    }

    /// The session the microphone is listening for.
    var voiceSessionID: String? {
        if case let .listening(id, _) = voice { return id }
        return nil
    }

    /// A dot per running session for the notch's wing, `true` for one that
    /// waits on you. Nil for one session, which needs no dot, and past four,
    /// which the wing has no room for.
    var sessionDots: [Bool]? {
        let live = state.liveSessionIDs
        guard (2...4).contains(live.count), !state.workflowsAwaitingApproval.contains(where: { $0.parentSessionID == nil }) else { return nil }
        let waiting = Set(state.waitingSessionIDs)
        return live.map(waiting.contains)
    }

    var glyphMotion: ChamberGlyphMotion {
        switch phase {
        case .idle: return .still
        case .working: return .sweep
        case let .retrying(_, scheduled, at): return .fill(start: scheduled, end: at)
        case let .finishing(from, until): return .fill(start: from, end: until)
        case .waiting: return .waiting
        case .failed: return .failed
        }
    }
}

// MARK: - Live activity

extension OpenchamberDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func liveActivitySeatDidChange(_ seat: DropletLiveActivitySeat) {
        self.seat = seat
    }

    public func makeCompactLeading() -> AnyView {
        AnyView(CompactGlyph(droplet: self, size: DroppyLiveActivityMetrics.iconSize))
    }

    public func makeCompactTrailing() -> AnyView {
        AnyView(CompactLabel(droplet: self))
    }

    /// Not mounted by Droppy: hovering the row opens the shelf on the sessions widget.
    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        AnyView(CompactGlyph(droplet: self, size: min(context.slotSize.width, context.slotSize.height)))
    }
}

// MARK: - Shelf widgets

extension OpenchamberDroplet: ShelfWidgetProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let controls: CGFloat = 114 + (presenting ? 30 : 0) + (state.recentSessionIDs.isEmpty ? 0 : 30)
        return [
            ShelfWidgetDescriptor(
                id: Self.widgetID,
                title: "OpenChamber",
                systemImage: "cube",
                layoutTraits: ShelfWidgetLayoutTraits(
                    preferredSoloWidth: 440,
                    preferredPairedWidth: 240,
                    contentHeight: .fixed(176),
                    // The header's halves beside the camera: the status, and
                    // 24pt discs 6 apart: pages, focus, new session, history and privacy.
                    notchWrap: ShelfWidgetNotchWrapTraits(headerHeight: 24, besideExtent: controls)
                ),
                focusPolicy: draft != nil && !presenting ? .keyboardFocusable : .none,
                searchKeywords: ["opencode", "agent", "session", "permission", "approve", "quota", "usage", "claude", "codex"]
            ),
        ]
    }

    public func makeWidgetView(_ id: ShelfWidgetID, context: ShelfWidgetContext) -> AnyView {
        AnyView(OpenchamberWidget(droplet: self, context: context))
    }
}

// MARK: - Expanded surface

/// How Droppy finds the surfaces: it casts the droplet to this and asks for
/// the provider. The harness reads `ExpandedSurfaceProviding` directly, so
/// without this the shots show the surface and Droppy refuses to present it.
extension OpenchamberDroplet: ExpandedSurfaceHosting {
    public var expandedSurfaceProvider: (any ExpandedSurfaceProviding)? { self }
}

extension OpenchamberDroplet: ExpandedSurfaceProviding {
    public var expandedSurfaces: [ExpandedSurfaceDescriptor] {
        // Read, not pointed at: the shelf must not close while the pointer is elsewhere.
        [ExpandedSurfaceDescriptor(id: Self.focusSurfaceID, title: "OpenChamber session", systemImage: "cube", suppresses: [.shelfWidgets, .autoCollapse])]
    }

    public func makeExpandedSurfaceView(_ id: ExpandedSurfaceID, context: ExpandedSurfaceContext) -> AnyView {
        AnyView(SessionFocus(droplet: self))
    }

    public func expandedSurfaceSize(_ id: ExpandedSurfaceID, fitting proposal: ExpandedSurfaceSizeProposal) -> CGSize? {
        CGSize(width: min(560, proposal.maximumSize.width), height: min(260, proposal.maximumSize.height))
    }

    public func expandedSurfaceDidDismiss(_ id: ExpandedSurfaceID, presentation: ExpandedSurfacePresentation, reason: ExpandedSurfaceDismissalReason) {
        guard presentation.id == focusPresentation?.id else { return }
        focusPresentation = nil
        focusedSessionID = nil
    }
}

extension OpenchamberDroplet.StuckReason {
    /// What a row says: `Quiet for 6 min`, `pnpm test failed 4 times`.
    var sentence: String {
        switch self {
        case let .quiet(minutes): return "Quiet for \(minutes) min"
        case let .stalled(command, minutes): return "\(command) running for \(minutes) min"
        case let .looping(command, failures): return "\(command) failed \(failures) times"
        }
    }

    /// The same without the command, for presentation mode.
    var headline: String {
        switch self {
        case let .quiet(minutes): return "Quiet for \(minutes) min"
        case let .stalled(_, minutes): return "Running for \(minutes) min"
        case .looping: return "Going in circles"
        }
    }
}

// MARK: - Links

/// `droppy://droplet/openchamber/<action>?…`, for Raycast, Shortcuts, a
/// Stream Deck or a script. Every web page can open that scheme, so whatever
/// acts on a session needs `token=`, the secret in settings; opening and
/// showing a session need none.
extension OpenchamberDroplet: DropletURLHandling {
    public func handle(_ request: DropletURLRequest) {
        let action = request.path.lowercased()
        guard !LinkAction.needsToken(action) || request.query["token"] == linkToken else {
            host?.log.error("refused droppy://droplet/openchamber/\(action): the token is missing or wrong")
            host?.feedback.play(.failure)
            return
        }
        let named = request.query["session"].flatMap { state.sessions[$0] == nil ? nil : $0 }
        let text = request.query["text"].map { String($0.prefix(10_000)) }
        switch action {
        case "new":
            startSession(project: request.query["project"] ?? "", prompt: String((request.query["prompt"] ?? "").prefix(10_000)))
        case "reply":
            if let text, !text.isEmpty, let id = named ?? replyTarget { send(text, to: id) }
        case "approve":
            if let oldest = state.permissions.first { reply(to: oldest, decision: "once") }
        case "stop":
            if let id = named ?? state.permissions.first?.sessionID ?? state.busySessionIDs.first { interrupt(sessionID: id) }
        case "open":
            if let id = named ?? replyTarget { openSession(id) }
        case "focus":
            if let id = named ?? replyTarget { focus(id) }
        case "voice":
            toggleVoice()
        default:
            host?.log.info("no link action \"\(action)\"")
        }
    }
}

enum LinkAction {
    /// What a link may do without the token: look, never act.
    static func needsToken(_ action: String) -> Bool {
        !["open", "focus"].contains(action)
    }
}

// MARK: - HUD, lock screen, Command Center

extension OpenchamberDroplet: HUDPresenting {}

extension OpenchamberDroplet: LockScreenStatusProviding {
    public var lockScreenStatus: AnyPublisher<LockScreenStatusEntry?, Never> {
        lockScreenSubject.eraseToAnyPublisher()
    }
}

extension OpenchamberDroplet: CommandCenterTileProviding {
    public var commandCenterTiles: [DropletCommandCenterTileDescriptor] {
        [DropletCommandCenterTileDescriptor(
            id: "sessions", title: "OpenChamber", subtitle: "The sessions that run or need you", systemImage: "cube",
            supportedSizes: [.small, .wide, .large, .hero], defaultSize: .large, supportsDetailPopover: true
        )]
    }

    public func makeCommandCenterTileView(_ tileID: DropletCommandCenterTileID, context: DropletCommandCenterTileContext) -> AnyView {
        AnyView(SessionsTile(droplet: self, context: context))
    }

    public func makeCommandCenterDetailPopover(_ tileID: DropletCommandCenterTileID, context: DropletCommandCenterDetailContext) -> AnyView? {
        AnyView(SessionsDetail(droplet: self, context: context))
    }

    public var commandCenterLiveStatus: AnyPublisher<DropletCommandCenterLiveStatus?, Never> {
        menuBarSubject.removeDuplicates().eraseToAnyPublisher()
    }
}

// MARK: - Settings pane

extension OpenchamberDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(OpenchamberSettings(droplet: self))
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [SettingsSearchEntry(title: "OpenChamber servers", keywords: ["server", "host", "token", "opencode"])]
    }
}

// MARK: - Harness sample

private extension OpenchamberDroplet {
    /// What the harness shows: no network, This Mac and a machine of its hub,
    /// one of everything. `OPENCHAMBER_SAMPLE` takes words for other states:
    /// `idle` (nothing runs), `quiet` (nothing asks), `question` (answer buttons),
    /// `later` (deferred questions), `archived` (their session was archived),
    /// `presenting`, `answer` (question editor), `long` (long labels), `overflow` (a multiline
    /// answer), `usage` (the Usage page), and how the hub sees the machine:
    /// `unreachable`, `refused`, `needs_update`, `checking` or `stale`.
    func loadSample() {
        let now = Date()
        let flags = Set((ProcessInfo.processInfo.environment["OPENCHAMBER_SAMPLE"] ?? "").split(separator: " ").map(String.init))
        if flags.contains("usage") { tab = .usage }
        if flags.contains("presenting") { presenting = true }
        let mac = ChamberServer(id: ChamberServer.localID, label: "This Mac", directURLs: [URL(string: "http://127.0.0.1:4097")!], relay: nil, token: "", headers: [:])
        let machineName = flags.contains("long") ? "SV5BHFC63 build server, second floor" : "SV5BHFC63"
        let machine = ChamberServer(id: "sv5", label: machineName, directURLs: [], relay: nil, token: "", headers: [:], nodeID: "f3b16232c208")
        servers = [mac, machine]
        let reach = ["unreachable", "refused", "needs_update", "checking"].first(where: flags.contains) ?? "online"
        var hubMark = MachineMark([
            "id": "f3b16232c208", "name": machineName, "reach": reach, "route": reach == "online" ? "direct" : NSNull(),
            "state": flags.contains("stale") ? "stale" : "partial",
            "slots": reach == "online" ? ["total": 3, "busy": 1, "free": 2] : NSNull(),
        ])
        hubMark?.lastSeen = reach == "online" ? now : now.addingTimeInterval(-7_400)
        hubMark?.error = reach == "unreachable" ? "connect ECONNREFUSED 192.168.1.30:4097" : nil
        let busy = !flags.contains("idle"), asks = busy && !flags.contains("quiet")

        var local = ServerState(connection: .live)
        // The hub lists its machine's sessions under `/nodes/<id>/…`.
        local.activity.apply(.sessionsListed([
            SessionInfo(id: "s1", title: "Fix notification title cache", directory: "/Users/me/projects/openchamber", parentID: nil, providerID: "claude-code", modelID: "claude-opus-5-5[1m]", agent: "build", variant: "xhigh"),
            SessionInfo(id: "s2", title: "Design the droplet", directory: "/Users/me/projects/openchamber-droplet", parentID: nil, providerID: "anthropic"),
            SessionInfo(id: "w1", title: "API migration", directory: "/nodes/f3b16232c208/home/me/work/api", parentID: nil, providerID: "codex"),
        ]))
        local.activity.apply(.executionStarted(sessionID: "s1", at: now.addingTimeInterval(-252)))
        local.activity.apply(.promptDelivered(sessionID: "s1", messageID: "m1",
                                              text: "A renamed session keeps its old title in notifications. Fix the cache and add a test."))
        for (index, (name, target, mark)) in [("read", "title-cache.js", true), ("grep", "notificationTitle", true), ("bash", "pnpm test", false),
                                               ("read", "session-runtime.js", true), ("bash", "pnpm test", true)].enumerated() {
            local.activity.apply(.toolStarted(sessionID: "s1", callID: "c\(index)", name: name))
            local.activity.apply(.toolCalled(sessionID: "s1", callID: "c\(index)", name: nil, target: target))
            local.activity.apply(.toolFinished(sessionID: "s1", callID: "c\(index)", succeeded: mark))
        }
        local.activity.apply(.toolStarted(sessionID: "s1", callID: "c9", name: "edit"))
        local.activity.apply(.toolCalled(sessionID: "s1", callID: "c9", name: nil, target: "session-runtime.js"))
        local.activity.apply(.textEnded(sessionID: "s1", text: "23/23 tests pass. Next: build, validate and the shots of the Sessions page."))
        local.activity.apply(.stepEnded(sessionID: "s1", contextTokens: 412_000))
        local.activity.apply(.branchChanged(directory: "/Users/me/projects/openchamber", branch: "fix/title-cache"))
        local.activity.apply(.executionStarted(sessionID: "s2", at: now.addingTimeInterval(-48)))
        local.activity.apply(.executionStarted(sessionID: "w1", at: now.addingTimeInterval(-610)))
        if asks {
            local.activity.apply(.permissionAsked(PendingPermission(
                id: "p1", sessionID: "s2", action: "bash",
                resources: ["swift build -c release --product Openchamber"],
                directory: "/Users/me/projects/openchamber-droplet"
            )))
        }
        if !busy {
            for id in ["s1", "s2", "w1"] {
                local.activity.apply(.executionEnded(sessionID: id, outcome: .succeeded, at: now.addingTimeInterval(-3_600)))
            }
        }
        local.usage = [
            ProviderQuota(id: "claude", provider: "claude", name: "Claude", plan: "Max (5x)", windows: [
                QuotaWindow(name: "5h", usedPercent: 3, windowSeconds: 18_000, resetAt: now.addingTimeInterval(15_660)),
                QuotaWindow(name: "7d", usedPercent: 41, windowSeconds: 604_800, resetAt: now.addingTimeInterval(518_400)),
                QuotaWindow(name: "7d", model: "Fable", usedPercent: 0, windowSeconds: 604_800, resetAt: now.addingTimeInterval(518_400)),
            ]),
            ProviderQuota(id: "opencode-go", provider: "opencode-go", name: "OpenCode Go", plan: nil, windows: [
                QuotaWindow(name: "monthly", usedPercent: 3, windowSeconds: 2_592_000, resetAt: now.addingTimeInterval(1_900_000)),
            ]),
            ProviderQuota(id: "github-copilot", provider: "github-copilot", name: "GitHub Copilot", plan: nil, windows: [
                QuotaWindow(name: "premium_interactions", usedPercent: nil, windowSeconds: nil, resetAt: nil, valueLabel: "Unlimited"),
            ]),
        ]
        local.models = ["claude-code/claude-opus-5-5[1m]": CatalogModel(name: "Opus 5.5", context: 1_000_000, output: 128_000)]

        // The machine's own connection lists nothing: the hub speaks for it.
        var work = ServerState(connection: hubMark?.connection ?? .offline)
        work.mark = hubMark
        work.route = hubMark?.routeDescription
        work.usage = [
            ProviderQuota(id: "codex", provider: "codex", name: "Codex", plan: "Pro", windows: [
                QuotaWindow(name: "5h", usedPercent: 0, windowSeconds: 18_000, resetAt: now.addingTimeInterval(9_600)),
            ]),
            ProviderQuota(id: "claude", provider: "claude", name: "Claude", plan: "Pro", windows: [
                QuotaWindow(name: "5h", usedPercent: 62, windowSeconds: 18_000, resetAt: now.addingTimeInterval(7_200)),
            ]),
        ]
        work.usageFetchedAt = now.addingTimeInterval(-7_400)
        serverStates = [mac.id: local, machine.id: work]
        turnDiffs = ["s1": TurnDiff(files: 3, additions: 42, deletions: 7)]
        today = TodayStats(day: TodayStats.key(for: now), turns: 7, seconds: 6_120, answered: 3, lines: TurnDiff(files: 9, additions: 318, deletions: 96))
        days = Dictionary(uniqueKeysWithValues: [2.4, 0.5, 0.1, 3.1, 2.2, 3.6, 1.7].enumerated().map { index, hours in
            let day = TodayStats.key(for: now.addingTimeInterval(Double(index - 6) * 86_400))
            return (day, TodayStats(day: day, seconds: hours * 3_600))
        })
        if busy {
            autoRuns["w1"] = AutoRun(sessionID: "w1", serverID: ChamberServer.localID, directory: "/nodes/f3b16232c208/home/me/work/api",
                                     until: now.addingTimeInterval(692), restore: "ask")
        }
        if asks {
            serverStates[mac.id]?.activity.apply(.workflowChanged(WorkflowRun(
                id: "r1", parentSessionID: "s2", name: "Audit routes", state: .running,
                phases: ["Read", "Check", "Report"], phase: 2, agents: 12, agentsDone: 5
            )))
        }
        let pull = PullRef(owner: "openchamber", repo: "openchamber", number: 5412)
        sessionPulls = ["s1": [pull]]
        pullStates = PullStatus([
            "item": ["kind": "pull", "owner": pull.owner, "repo": pull.repo, "number": pull.number],
            "state": ["state": "open", "title": "Keep the title cache in step with renames", "checks": ["state": "pending"]],
        ]).map { [pull.key: $0] } ?? [:]
        scheduledSessions = ["w1": "Nightly dependency check"]
        focusedSessionID = "s1"
        if flags.contains("later") || flags.contains("archived") {
            serverStates[machine.id]?.activity.laterPages = ["Which API version should we support?", "When should we switch?"].map {
                PendingForm(id: $0, sessionID: "w1", title: $0, source: .later,
                            fields: [FormChoice(key: "answer", options: [], custom: true, title: $0)])
            }
            if flags.contains("archived") { serverStates[mac.id]?.activity.sessions["w1"]?.isArchived = true }
        }
        if flags.contains("answer") || flags.contains("question") {
            let labels = flags.contains("overflow")
                ? ["Run tests on this Mac using the current checkout and all local changes", "Run tests on Devbox"]
                : flags.contains("long") ? ["Run tests on this Mac", "Run tests on Devbox", "Skip this time"] : ["This Mac", "Devbox"]
            let options = labels.map { FormChoice.Option(value: $0, label: $0, recommended: $0 == labels.first) }
            let field = FormChoice(key: "target", options: options, custom: true, title: "Where should I run the tests?")
            let form = PendingForm(id: "test", sessionID: "s2", title: field.title, fields: [field])
            serverStates[mac.id]?.activity.apply(.formCreated(form))
            if flags.contains("answer") {
                draft = PromptDraft(title: form.title, serverID: mac.id, directory: "", sessionID: "s2",
                                    action: .form(form.requestID), question: form)
                answers.toggle(field.options[0], in: field)
            }
        }
        publish(now: now)
        if flags.contains("lead-update") {
            let lead = SessionInfo(id: "s1", title: "Move server to TypeScript", directory: "/Users/me/projects/openchamber",
                                   parentID: nil, providerID: "claude-code", links: SessionLinks(isLead: true))
            let end = now.addingTimeInterval(-12)
            serverStates[mac.id]?.activity.apply(.sessionsListed([lead]))
            serverStates[mac.id]?.activity.apply(.promptDelivered(sessionID: "s1", messageID: "m1", text: "Where do we stand?"))
            serverStates[mac.id]?.activity.apply(.executionEnded(sessionID: "s1", outcome: .succeeded, at: end))
            publish(now: now)
            presentLeadUpdateHUD("s1", endingAt: end, session: lead, meta: "openchamber · This Mac", diff: nil,
                                 last: "Two of three strands are merged. The notification runtime is running tests in its worktree now.",
                                 undoable: false, open: { [weak self] in self?.openSession("s1") })
        }
    }
}
