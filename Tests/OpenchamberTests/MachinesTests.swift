import Foundation
import Testing
@testable import Openchamber

@Test func aHubNamesAMachinesFolderUnderItsID() {
    #expect(MachinePath.split("/nodes/f3b16232c208/home/me/app")! == ("f3b16232c208", "/home/me/app"))
    #expect(MachinePath.split("/nodes/f3b16232c208/C:/work/app")! == ("f3b16232c208", "C:/work/app"))
    #expect(MachinePath.split("/nodes/f3b16232c208")! == ("f3b16232c208", "/"))
    #expect(MachinePath.split("/nodes/f3b16232c208/")! == ("f3b16232c208", "/"))
    #expect(MachinePath.split("/Users/me/app") == nil)
    #expect(MachinePath.split("/nodes/not-a-node/home") == nil)
    #expect(MachinePath.split("/nodes/f3b16232c208@settings") == nil)
    #expect(MachinePath.split("/nodesf3b16232c208/home") == nil)

    #expect(MachinePath.key(nodeID: "f3b16232c208", path: "/home/me/app") == "/nodes/f3b16232c208/home/me/app")
    #expect(MachinePath.key(nodeID: "f3b16232c208", path: "C:/work/app") == "/nodes/f3b16232c208/C:/work/app")
    #expect(MachinePath.key(nodeID: "f3b16232c208", path: "/") == "/nodes/f3b16232c208")
    for path in ["/home/me/app", "C:/work/app", "/"] {
        #expect(MachinePath.split(MachinePath.key(nodeID: "f3b16232c208", path: path))?.path == path)
    }
    #expect(MachinePath.settings("f3b16232c208") == "/nodes/f3b16232c208@settings")
}

@Test func theHubsSessionListSaysHowItSeesEachMachine() throws {
    let body: [String: Any] = [
        "data": [
            ["id": "s1", "title": "Here", "location": ["directory": "/Users/me/app"]],
            ["id": "w1", "title": "There", "location": ["directory": "/nodes/f3b16232c208/home/me/app"]],
        ],
        "nodes": [
            ["id": "f3b16232c208", "name": "SV5BHFC63", "state": "partial", "reach": "online", "route": "relay"],
            ["id": "0123456789ab", "name": "pi", "state": "stale", "reach": "unreachable", "route": NSNull()],
            ["id": "ba9876543210", "name": "old", "reach": "needs_update"],
            ["name": "no id"],
        ],
    ]
    let (sessions, machines) = OpenChamberClient.sessionList(from: body)
    #expect(sessions.map(\.id) == ["s1", "w1"])
    #expect(sessions[1].directory == "/nodes/f3b16232c208/home/me/app")
    #expect(machines.map(\.nodeID) == ["f3b16232c208", "0123456789ab", "ba9876543210"])
    #expect(machines.map(\.connection) == [.live, .offline, .failed("The machine needs a newer OpenChamber to join This Mac's hub.")])
    #expect(machines.map(\.list) == ["partial", "stale", "unknown"])
    #expect(machines[0].routeDescription == "Through OpenChamber's relay, via This Mac")
    #expect(machines[1].route == nil)
    #expect(machines[1].routeDescription == "Via This Mac")
    // Settings and the footer read a relayed route from its first word.
    var state = OpenchamberDroplet.ServerState()
    state.route = machines[0].routeDescription
    #expect(state.isRelayed)
    #expect(OpenChamberClient.sessionList(from: nil).sessions.isEmpty)
}

@Test func theHubsListOfMachinesAddsWhenEachWasLastSeenAndWhyNot() throws {
    // As GET /api/session's `nodes` and GET /api/openchamber/nodes give SV5 on 2.10.2.
    let listed = try #require(MachineMark([
        "id": "f3b16232c208", "name": "SV5BHFC63", "state": "partial", "reach": "unreachable", "route": NSNull(),
        "slots": ["total": 3, "busy": 1, "free": 2],
    ]))
    #expect(listed.slots == MachineMark.Slots(total: 3, free: 2))
    #expect(listed.lastSeen == nil)
    let details = try #require(MachineMark([
        "id": "f3b16232c208", "name": "SV5BHFC63", "reach": "unreachable", "lastSeenAt": "2026-12-16T16:35:07.862Z",
        "error": "connect ECONNREFUSED 192.168.1.30:4097", "slots": NSNull(),
    ]))
    #expect(details.slots == nil)
    #expect(abs((details.lastSeen?.timeIntervalSince1970 ?? 0) - 1_797_438_907.862) < 0.001)
    #expect(MachineMark(["id": "f3b16232c208", "lastSeenAt": "2026-12-16T16:35:07Z"])?.lastSeen == Date(timeIntervalSince1970: 1_797_438_907))
    #expect(MachineMark(["id": "f3b16232c208", "error": ""])?.error == nil)

    let mark = listed.adding(details)
    #expect(mark.lastSeen == details.lastSeen)
    #expect(mark.error == "connect ECONNREFUSED 192.168.1.30:4097")
    #expect(mark.list == "partial")
    #expect(mark.slots == listed.slots)
    // A list of machines that did not answer leaves the session list's word as it is.
    #expect(listed.adding(nil) == listed)
}

@Test func aMachinesStatusIsTheHubsWordNeverTheSockets() throws {
    func status(_ record: [String: Any], hubIsLive: Bool = true) -> MachineStatus {
        MachineStatus(mark: MachineMark((["id": "f3b16232c208"] as [String: Any]).merging(record) { $1 }), hubIsLive: hubIsLive)
    }
    let seen = Date(timeIntervalSince1970: 1_797_438_907)
    var unreachable = try #require(MachineMark(["id": "f3b16232c208", "reach": "unreachable"]))
    unreachable.lastSeen = seen

    #expect(status(["reach": "online", "state": "partial", "slots": ["total": 3, "busy": 1, "free": 2]]) == .online(.init(total: 3, free: 2)))
    #expect(status(["reach": "online", "state": "complete"]) == .online(nil))
    #expect(status(["reach": "online", "state": "stale"]) == .staleList)
    #expect(status(["reach": "checking"]) == .checking)
    #expect(MachineStatus(mark: nil, hubIsLive: true) == .checking)
    #expect(MachineStatus(mark: unreachable, hubIsLive: true) == .unreachable(lastSeen: seen))
    #expect(status(["reach": "refused"]) == .refused)
    #expect(status(["reach": "needs_update"]) == .needsUpdate)
    // While This Mac's hub is down, its last word on a machine says nothing.
    #expect(status(["reach": "online"], hubIsLive: false) == .hubDown)

    let unheard = [MachineStatus.unreachable(lastSeen: nil), .refused, .needsUpdate].map(\.isUnheard)
    let heard = [MachineStatus.hubDown, .checking, .online(nil), .staleList].map(\.isUnheard)
    #expect(unheard == [true, true, true])
    #expect(heard == [false, false, false, false])
    #expect(MachineStatus.staleList.isOutOfDate)
    #expect(!MachineStatus.online(nil).isOutOfDate && !MachineStatus.hubDown.isOutOfDate)
}

@Test func aMachinesStatusReadsAsAFewWordsBesideItsName() {
    let now = Date(timeIntervalSince1970: 1_797_438_907)
    #expect(MachineStatus.online(.init(total: 3, free: 2)).summary(now: now) == "2 free")
    #expect(MachineStatus.online(.init(total: 3, free: 0)).summary(now: now) == "All 3 busy")
    #expect(MachineStatus.online(nil).summary(now: now) == "Online")
    #expect(MachineStatus.unreachable(lastSeen: now.addingTimeInterval(-7_400)).summary(now: now) == "Not reachable · seen 2h ago")
    #expect(MachineStatus.unreachable(lastSeen: now.addingTimeInterval(-7_400)).summary(now: nil) == "Not reachable")
    #expect(MachineStatus.unreachable(lastSeen: nil).summary(now: now) == "Not reachable")
    #expect(MachineStatus.refused.summary(now: now) == "Access refused")
    #expect(MachineStatus.needsUpdate.summary(now: now) == "Needs an update")
    #expect(MachineStatus.staleList.summary(now: now) == "List out of date")
    // A narrow row keeps the state in a word, so offline and refused still differ.
    #expect([MachineStatus.unreachable(lastSeen: nil), .refused, .needsUpdate, .staleList, .online(.init(total: 3, free: 2))].map(\.word)
        == ["Offline", "Refused", "Needs update", "Out of date", "2 free"])
    #expect(MachineStatus.seen(now.addingTimeInterval(-20), now: now) == "seen just now")
    #expect(MachineStatus.seen(now.addingTimeInterval(-300), now: now) == "seen 5m ago")
    #expect(MachineStatus.seen(now.addingTimeInterval(-3 * 86_400), now: now) == "seen 3d ago")
    #expect(MachineStatus.unreachable(lastSeen: nil).sentence(machine: "SV5BHFC63")
        == "SV5BHFC63 isn't answering. Its sessions show as they were last seen.")
    #expect(MachineStatus.online(.init(total: 3, free: 2)).sentence(machine: "SV5BHFC63") == "2 of 3 agent slots on SV5BHFC63 are free.")

    #expect(MachineMark(["id": "f3b16232c208", "route": "ssh"])?.routeDescription == "Over SSH, via This Mac")
    #expect(MachineMark(["id": "f3b16232c208", "route": "direct"])?.routeDescription == "Directly, via This Mac")
}

@Test func aSessionSaysWhichMachineRunsItAndOnlyActiveWorkHearsItMayBeBehind() {
    let world = Places()
    let places = world.places()
    let statuses: [String: MachineStatus] = [Places.sv5.id: .unreachable(lastSeen: nil)]

    let there = places.origin(of: "w1", statuses: statuses)
    #expect(there == SessionOrigin(machine: "SV5BHFC63", status: .unreachable(lastSeen: nil)))
    #expect(there?.spoken == "On SV5BHFC63")
    #expect(there?.staleNote(isActive: true) == "SV5BHFC63 isn't answering. Its sessions show as they were last seen.")
    #expect(there?.staleNote(isActive: false) == nil)
    #expect(places.origin(of: "w1", statuses: [Places.sv5.id: .online(nil)])?.staleNote(isActive: true) == nil)
    #expect(places.origin(of: "w1", statuses: [Places.sv5.id: .staleList])?.staleNote(isActive: true) == "SV5BHFC63's session list may be out of date.")

    // This Mac's own and another host's sessions have no hub word on them.
    #expect(places.origin(of: "s1", statuses: statuses) == SessionOrigin(machine: "This Mac", status: nil))
    #expect(places.origin(of: "r1", statuses: statuses) == SessionOrigin(machine: "devbox", status: nil))
    #expect(places.origin(of: "s1", statuses: statuses)?.staleNote(isActive: true) == nil)
    // Nobody to tell apart, or no list naming it yet: nothing.
    #expect(places.origin(of: "x1", statuses: statuses) == nil)
    var alone = Places()
    alone.hub.apply(.executionStarted(sessionID: "s1", at: Date()))
    #expect(alone.places([Places.mac]).origin(of: "s1", statuses: [:]) == nil)
}

@Test func thisMacsHubKeepsItsMachinesEventsAndAsksForAResyncWhenOneComesOrGoes() {
    let machineEvent = #"{"type":"event","eventId":"7","directory":"/nodes/f3b16232c208/home/me","payload":{"type":"session.execution.started","data":{"sessionID":"w1"}}}"#
    // Another server's hub: its machines have feeds of their own.
    guard case let .event(dropped, cursor) = OpenChamberClient.frame(from: machineEvent) else {
        Issue.record("expected an event frame")
        return
    }
    #expect(dropped == nil)
    #expect(cursor == "7")
    guard case let .event(kept, _) = OpenChamberClient.frame(from: machineEvent, keepsMachines: true) else {
        Issue.record("expected an event frame")
        return
    }
    #expect(kept?.sessionID == "w1")

    // OpenChamber's own status says no folder and no machine: the hub's list says whose it is.
    let status = #"{"type":"event","directory":"global","payload":{"type":"openchamber:session-status","properties":{"sessionID":"w1","status":"busy","timestamp":1800000000000}}}"#
    guard case let .event(busy, _) = OpenChamberClient.frame(from: status, keepsMachines: true) else {
        Issue.record("expected an event frame")
        return
    }
    #expect(busy == .statusChanged(sessionID: "w1", busy: true, at: Date(timeIntervalSince1970: 1_800_000_000)))

    for payload in [#"{"type":"openchamber:node-stream","properties":{"nodeId":"f3b16232c208","state":"connected","wasReady":false}}"#,
                    #"{"type":"openchamber:session-statuses-ready","properties":{"nodeId":"f3b16232c208"}}"#] {
        let frame = #"{"type":"event","eventId":"9","directory":"global","payload":"# + payload + "}"
        guard case let .resync(eventID, _) = OpenChamberClient.frame(from: frame, keepsMachines: true) else {
            Issue.record("expected a resync for \(payload)")
            continue
        }
        #expect(eventID == "9")
        if case .resync = OpenChamberClient.frame(from: frame) { Issue.record("only this Mac's hub resyncs") }
    }
}

@Test func autoApprovalThroughTheHubNamesTheMachineInTheHeaderAndItsOwnFolderInTheBody() {
    let key = OpenChamberClient.autoAcceptScope("/nodes/f3b16232c208/home/me/app")
    #expect(key.header == "/nodes/f3b16232c208/home/me/app")
    #expect(key.body == "/home/me/app")
    let local = OpenChamberClient.autoAcceptScope("/Users/me/app")
    #expect(local.header == nil)
    #expect(local.body == "/Users/me/app")
    #expect(OpenChamberClient.autoAcceptScope(nil).body == "")
}

@Test func aWorkflowRunKeepsTheFolderItWasStartedFrom() {
    let run = ActivityWire.workflowRun(from: ["id": "wf_1", "name": "Audit", "state": "awaiting-approval", "directory": "/home/me/app"])
    #expect(run?.directory == "/home/me/app")
    #expect(ActivityWire.workflowRun(from: ["id": "wf_2", "name": "Audit", "state": "running", "directory": ""])?.directory == nil)
}

@Test func aMachinesOwnConnectionTakesOnlyWhatTheHubLeavesOut() {
    let page = PendingForm(id: "pg1", sessionID: "w1", title: "Pick one", directory: nil)
    #expect(ActivityEvent.pageWaiting(page).hubLeavesOut)
    #expect(ActivityEvent.pagesListed([page]).hubLeavesOut)
    #expect(ActivityEvent.workflowsListed([]).hubLeavesOut)
    #expect(ActivityEvent.permissionHeld(sessionID: "w1", requestID: "p1", reason: "Held").hubLeavesOut)
    #expect(!ActivityEvent.executionStarted(sessionID: "w1", at: Date()).hubLeavesOut)
    #expect(!ActivityEvent.permissionAsked(PendingPermission(id: "p1", sessionID: "w1", action: "bash", resources: [], directory: nil)).hubLeavesOut)
    #expect(!ActivityEvent.seeded(busy: [:], permissions: [], forms: []).hubLeavesOut)

    var link = ActivityState()
    link.apply(.pageWaiting(page))
    link.apply(.pagesListed([]))
    #expect(link.pages.isEmpty)
}

/// This Mac with SV5 as a machine of its hub, a remote host that is not one,
/// and what each lists.
private struct Places {
    static let mac = ChamberServer(id: ChamberServer.localID, label: "This Mac", directURLs: [], relay: nil, token: "", headers: [:])
    static let sv5 = ChamberServer(id: "ea8dd22f", label: "SV5BHFC63", directURLs: [], relay: nil, token: "t", headers: [:], nodeID: "f3b16232c208")
    static let devbox = ChamberServer(id: "devbox", label: "devbox", directURLs: [], relay: nil, token: "t", headers: [:])

    var hub = ActivityState()
    var link = ActivityState()
    var remote = ActivityState()

    init() {
        hub.apply(.sessionsListed([
            SessionInfo(id: "s1", title: "Here", directory: "/Users/me/app"),
            SessionInfo(id: "w1", title: "There", directory: "/nodes/f3b16232c208/home/me/app"),
            SessionInfo(id: "x1", title: "Gone machine", directory: "/nodes/aaaaaaaaaaaa/home/me"),
        ]))
        // The machine's own connection: a page of a session only the hub lists.
        link.apply(.pagesListed([PendingForm(id: "pg1", sessionID: "w1", title: "Pick one", directory: "/home/me/app", source: .page)]))
        remote.apply(.sessionsListed([SessionInfo(id: "r1", title: "Remote", directory: "/srv/app")]))
    }

    func places(_ servers: [ChamberServer] = [mac, sv5, devbox]) -> SessionPlaces {
        SessionPlaces(servers: servers, states: [Self.mac.id: hub, Self.sv5.id: link, Self.devbox.id: remote])
    }
}

@Test func pageAnswersGoToTheWaitingMachineAndFormsGoThroughTheHub() {
    var world = Places()
    let page = world.link.pages[0]
    let later = PendingForm(id: "later", sessionID: "w1", title: "Later", source: .later)
    world.link.laterPages = [later]
    let places = world.places()
    #expect(places.destination(for: page)?.serverID == Places.sv5.id)
    #expect(places.destination(for: later)?.serverID == Places.sv5.id)
    #expect(places.destination(for: later)?.directory == "/home/me/app")
    let form = PendingForm(id: "f", sessionID: "w1", title: "Question")
    #expect(places.destination(for: form)?.serverID == ChamberServer.localID)
    #expect(places.destination(for: form)?.directory == "/nodes/f3b16232c208/home/me/app")
    world.link.apply(.pageSettled(sessionID: "w1", pageID: page.id))
    #expect(world.places().destination(for: page) == nil)
}

@Test func theHubSpeaksForAMachinesSessionsAndTheMachineRunsThem() {
    var world = Places()
    // A status with no folder, as the hub sends it for a machine's session.
    world.hub.apply(.statusChanged(sessionID: "w1", busy: true, at: Date()))
    world.hub.apply(.executionStarted(sessionID: "s1", at: Date()))
    // Heard before the list names it: whose it is, nothing says yet.
    world.hub.apply(.executionStarted(sessionID: "u1", at: Date()))
    let places = world.places()

    #expect(places.viaHub(Places.sv5.id))
    #expect(!places.viaHub(Places.devbox.id))
    #expect(!places.viaHub(Places.mac.id))

    #expect(places.speaker(of: "w1") == ChamberServer.localID)
    #expect(places.runner(of: "w1") == Places.sv5.id)
    #expect(places.speaker(of: "s1") == ChamberServer.localID)
    #expect(places.runner(of: "s1") == ChamberServer.localID)
    #expect(places.speaker(of: "r1") == Places.devbox.id)
    #expect(places.runner(of: "r1") == Places.devbox.id)
    // Never This Mac's by default: an unknown machine, or no record yet.
    #expect(places.runner(of: "x1") == nil)
    #expect(places.speaker(of: "u1") == ChamberServer.localID)
    #expect(places.runner(of: "u1") == nil)
    #expect(places.speaker(of: "nobody") == nil)

    // Every action on a machine's session names its folder on the hub.
    #expect(places.directory(of: "w1", given: nil) == "/nodes/f3b16232c208/home/me/app")
    #expect(places.directory(of: "w1", given: "/nodes/f3b16232c208/other") == "/nodes/f3b16232c208/other")
    #expect(places.directory(of: "r1", given: nil) == "/srv/app")

    #expect(places.busyRunners(listedBy: ChamberServer.localID) == [ChamberServer.localID, Places.sv5.id])
    #expect(places.isBusy(Places.sv5.id))
    #expect(places.isBusy(ChamberServer.localID))
    #expect(!places.isBusy(Places.devbox.id))

    // Each session once, the machine's page with it.
    let merged = ActivityState.merged([world.hub, world.link, world.remote])
    #expect(merged.sessions.keys.sorted() == ["r1", "s1", "w1", "x1"])
    #expect(merged.pages.map(\.sessionID) == ["w1"])
    #expect(merged.activity.keys.sorted() == ["s1", "u1", "w1"])
}

@Test func withoutThisMacAMachineSpeaksForItself() {
    var world = Places()
    world.link.apply(.sessionsListed([SessionInfo(id: "w2", title: "Own", directory: "/home/me/app")]))
    let places = world.places([Places.sv5, Places.devbox])
    #expect(!places.viaHub(Places.sv5.id))
    #expect(places.speaker(of: "w2") == Places.sv5.id)
    #expect(places.runner(of: "w2") == Places.sv5.id)
}

@Test @MainActor func theFeedReadsWhenTheStreamIsReadyAndWhatComesInMeanwhileLandsOnTop() async throws {
    let (frames, feed) = AsyncThrowingStream<EventFrame, Error>.makeStream()
    feed.yield(.ready(replayReset: false))
    // A signal from before the last read began is answered by it.
    feed.yield(.resync(eventID: "0", at: .distantPast))
    var log: [String] = []
    try await OpenchamberDroplet.follow(frames, read: { connecting in
        log.append(connecting ? "read on connect" : "read again")
        guard connecting else { return }
        // While the first read is out: an answer, then a burst of signals.
        feed.yield(.event(.permissionSettled(sessionID: "s1", requestID: "p1"), eventID: "1"))
        feed.yield(.resync(eventID: "2", at: Date()))
        feed.yield(.resync(eventID: "3", at: Date()))
        feed.finish()
    }, take: { frame in
        switch frame {
        case .ready: log.append("live")
        case let .event(_, id), let .resync(id, _): log.append("frame \(id ?? "-")")
        }
    })
    #expect(log == ["read on connect", "live", "frame 0", "frame 1", "frame 2", "read again", "frame 3"])
}

@Test func aSessionOffThePageIsGoneOnlyWhenTheServerSaysSo() {
    let lead = SessionInfo(id: "l1", title: "Lead", directory: "/nodes/f3b16232c208/home/me/app")
    #expect(OpenchamberDroplet.sessionCheck(.success(lead), id: "l1") == .sessionsListed([lead]))
    #expect(OpenchamberDroplet.sessionCheck(.failure(OpenChamberError.http(404)), id: "l1")
        == .sessionChanged(SessionChange(sessionID: "l1", isArchived: true)))
    #expect(OpenchamberDroplet.sessionCheck(.failure(OpenChamberError.http(502)), id: "l1") == nil)
    #expect(OpenchamberDroplet.sessionCheck(.failure(URLError(.timedOut)), id: "l1") == nil)
    #expect(OpenchamberDroplet.sessionCheck(.success(nil), id: "l1") == nil)
}

@Test func filesAndAutoApprovalGoOnlyWhereTheSessionIsKnownToBe() {
    var world = Places()
    // Heard on This Mac's stream before any list named it: it could be a machine's.
    world.hub.apply(.executionStarted(sessionID: "u1", at: Date()))
    let places = world.places()
    #expect(places.isOnThisMac("s1"))
    #expect(!places.isOnThisMac("u1"))
    #expect(!places.isOnThisMac("w1"))
    #expect(!places.isOnThisMac("r1"))

    #expect(OpenchamberDroplet.autoApprovalFolder(session: "/nodes/f3b16232c208/home/me/app", request: nil) == "/nodes/f3b16232c208/home/me/app")
    #expect(OpenchamberDroplet.autoApprovalFolder(session: nil, request: "/nodes/f3b16232c208/home/me/app") == "/nodes/f3b16232c208/home/me/app")
    #expect(OpenchamberDroplet.autoApprovalFolder(session: "", request: "/Users/me/app") == "/Users/me/app")
    #expect(OpenchamberDroplet.autoApprovalFolder(session: nil, request: nil) == nil)
    #expect(OpenchamberDroplet.autoApprovalFolder(session: "", request: "") == nil)
}

@Test func autoApprovalGoesBackThroughTheMachineItselfWhenTheHubCannot() throws {
    let servers = [Places.mac, Places.sv5, Places.devbox]
    // As a build before this one stored it.
    let stored = #"{"sessionID":"w1","serverID":"local","directory":"/nodes/f3b16232c208/home/me/app","until":0,"restore":"ask"}"#
    let run = try JSONDecoder().decode(OpenchamberDroplet.AutoRun.self, from: Data(stored.utf8))
    let routes = OpenchamberDroplet.restoreRoutes(of: run, servers: servers)
    #expect(routes.map(\.serverID) == [ChamberServer.localID, Places.sv5.id])
    #expect(routes.map(\.directory) == ["/nodes/f3b16232c208/home/me/app", "/home/me/app"])

    let local = OpenchamberDroplet.AutoRun(sessionID: "s1", serverID: ChamberServer.localID, directory: "/Users/me/app", until: Date(), restore: "ask")
    #expect(OpenchamberDroplet.restoreRoutes(of: local, servers: servers).map(\.serverID) == [ChamberServer.localID])
    let gone = OpenchamberDroplet.AutoRun(sessionID: "x1", serverID: ChamberServer.localID, directory: "/nodes/aaaaaaaaaaaa/home", until: Date(), restore: "ask")
    #expect(OpenchamberDroplet.restoreRoutes(of: gone, servers: servers).count == 1)
}
