import Foundation
import Testing
@testable import Openchamber

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func ms(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

/// Feeds wire payloads through the parser and the reducer, the way the droplet does.
private func state(after payloads: [[String: Any]]) -> ActivityState {
    var state = ActivityState()
    for payload in payloads {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    return state
}

private func wire(_ type: String, at date: Date = t0, directory: String = "/Users/me/projects/app", _ data: [String: Any]) -> [String: Any] {
    ["type": type, "created": ms(date), "location": ["directory": directory], "data": data]
}

@Test func aTurnWorksThenFinishesThenStandsDown() {
    let state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.tool.input.started", ["sessionID": "s1", "id": "c1", "name": "edit"]),
        wire("session.tool.called", ["sessionID": "s1", "id": "c1", "input": ["filePath": "/repo/src/main.swift"]]),
    ])
    #expect(state.phase(at: t0.addingTimeInterval(5)) == .working(sessions: 1, since: t0))
    #expect(state.activity["s1"]?.currentCall == ToolCall(id: "c1", name: "edit", target: "main.swift", mark: .running, detail: "/repo/src/main.swift"))

    var done = state
    done.apply(ActivityWire.event(from: wire("session.tool.success", ["sessionID": "s1", "id": "c1"]), now: t0)!)
    let end = t0.addingTimeInterval(30)
    done.apply(ActivityWire.event(from: wire("session.execution.succeeded", at: end, ["sessionID": "s1"]), now: t0)!)

    #expect(done.activity["s1"]?.calls.map(\.mark) == [.succeeded])
    #expect(done.phase(at: end.addingTimeInterval(1)) == .finishing(from: end, until: end.addingTimeInterval(2)))
    #expect(done.phase(at: end.addingTimeInterval(3)) == .idle)
}

@Test func aPermissionWinsTheNotchUntilItIsAnswered() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("permission.asked", ["id": "p1", "sessionID": "s1", "action": "bash", "resources": ["pnpm test"]]),
    ])
    #expect(state.phase(at: t0) == .waiting(count: 1))
    #expect(state.permissions.first == PendingPermission(id: "p1", sessionID: "s1", action: "bash", resources: ["pnpm test"], directory: "/Users/me/projects/app"))

    state.apply(ActivityWire.event(from: wire("permission.replied", ["sessionID": "s1", "requestID": "p1"]), now: t0)!)
    #expect(state.phase(at: t0) == .working(sessions: 1, since: t0))
}

@Test func aScheduledRetryCountsDownToItsTime() {
    let retryAt = t0.addingTimeInterval(14)
    let state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.retry.scheduled", ["sessionID": "s1", "attempt": 2, "at": ms(retryAt)]),
    ])
    #expect(state.phase(at: t0.addingTimeInterval(1)) == .retrying(attempt: 2, scheduled: t0, at: retryAt))
    // Once the time passes the session is simply working again.
    #expect(state.phase(at: retryAt.addingTimeInterval(1)) == .working(sessions: 1, since: t0))
}

@Test func aFailureHoldsUntilTheNextRunOrItsTimeout() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.execution.failed", ["sessionID": "s1", "error": ["message": "boom"]]),
    ])
    #expect(state.phase(at: t0.addingTimeInterval(60)) == .failed(sessionID: "s1"))
    #expect(state.phase(at: t0.addingTimeInterval(ActivityState.failureTTL + 1)) == .idle)

    state.apply(.executionStarted(sessionID: "s1", at: t0.addingTimeInterval(90)))
    #expect(state.phase(at: t0.addingTimeInterval(91)) == .working(sessions: 1, since: t0.addingTimeInterval(90)))
}

@Test func shutdownInterruptionsAreNotTheSessionsDoing() {
    #expect(ActivityWire.event(from: wire("session.execution.interrupted", ["sessionID": "s1", "reason": "shutdown"]), now: t0) == nil)
}

@Test func subagentsDoNotCountOnceKnown() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "parent"]),
        wire("session.execution.started", ["sessionID": "child"]),
    ])
    #expect(state.unknownSessionIDs == ["parent", "child"])
    state.apply(.sessionsListed([
        SessionInfo(id: "parent", title: "Fix cache", directory: "/r/app", parentID: nil),
        SessionInfo(id: "child", title: "explore", directory: "/r/app", parentID: "parent"),
    ]))
    #expect(state.busySessionIDs == ["parent"])
    #expect(state.unknownSessionIDs.isEmpty)

    // A parent idle while its background subagent works: the subagent is the work.
    state.apply(.executionEnded(sessionID: "parent", outcome: .succeeded, at: t0))
    #expect(state.busySessionIDs == ["child"])
}

@Test func theSeedReplacesPendingAndClearsWhatStopped() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "stale"]),
        wire("permission.asked", ["id": "old", "sessionID": "stale", "action": "edit", "resources": []]),
    ])
    let body: [String: Any] = [
        "sessions": ["s2": ["status": "busy", "lastUpdateAt": ms(t0)], "stale": ["status": "idle"]],
        "pending": ["s2": ["permissions": [["id": "p2", "sessionID": "s2", "action": "bash", "resources": ["ls"]]], "forms": [["id": "f1", "sessionID": "s2", "title": "Which branch?"]], "pages": []]],
        "serverTime": ms(t0),
    ]
    state.apply(ActivityWire.seed(from: body, now: t0))
    #expect(state.busySessionIDs == ["s2"])
    #expect(state.permissions.map(\.id) == ["p2"])
    #expect(state.forms.map(\.title) == ["Which branch?"])
}

@Test func aTurnRunningBeforeTheDropletConnectedKeepsItsStart() {
    var state = ActivityState()
    let started = t0.addingTimeInterval(-3_600)
    state.apply(ActivityWire.seed(from: [
        "sessions": ["s1": ["status": "busy", "turnStartedAt": ms(started)], "s2": ["status": "busy"]],
        "serverTime": ms(t0),
    ], now: t0))
    #expect(state.activity["s1"]?.busySince == started)
    #expect(state.activity["s2"]?.busySince == t0)

    // OpenChamber reads a start it did not see back from history and says so later.
    let status: [String: Any] = ["type": "openchamber:session-status",
                                 "properties": ["sessionID": "s2", "status": "busy", "timestamp": ms(t0), "turnStartedAt": ms(started)]]
    state.apply(ActivityWire.event(from: status, now: t0)!)
    #expect(state.activity["s2"]?.busySince == started)
}

@Test func openChambersStatusEventIsTheBackstop() {
    var state = ActivityState()
    let busy: [String: Any] = ["type": "openchamber:session-status", "properties": ["sessionID": "s1", "status": "busy", "timestamp": ms(t0)]]
    state.apply(ActivityWire.event(from: busy, now: t0)!)
    #expect(state.busySessionIDs == ["s1"])
    let idle: [String: Any] = ["type": "openchamber:session-status", "properties": ["sessionID": "s1", "status": "idle"]]
    state.apply(ActivityWire.event(from: idle, now: t0)!)
    #expect(state.busySessionIDs.isEmpty)
}

@Test func sessionRecordsReadTheV2Location() {
    let info = ActivityWire.session(from: ["id": "s1", "title": "Fix cache", "location": ["directory": "/Users/me/projects/openchamber"], "parentID": "p"])
    #expect(info == SessionInfo(id: "s1", title: "Fix cache", directory: "/Users/me/projects/openchamber", parentID: "p"))
    #expect(info?.project == "openchamber")
}

@Test func timestampsAcceptMillisecondsAndSeconds() {
    #expect(ActivityWire.date(fromMilliseconds: 1_800_000_000_000) == t0)
    #expect(ActivityWire.date(fromMilliseconds: 1_800_000_000) == t0)
}

@Test func theAssistantsLastWordsLastUntilTheNextTurn() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.text.ended", ["sessionID": "s1", "assistantMessageID": "m1", "ordinal": 0, "text": "  Looking at the reducer.\n"]),
        wire("session.text.ended", ["sessionID": "s1", "assistantMessageID": "m1", "ordinal": 1, "text": "   "]),
    ])
    #expect(state.activity["s1"]?.lastText == "Looking at the reducer.")

    state.apply(.executionStarted(sessionID: "s1", at: t0.addingTimeInterval(60)))
    #expect(state.activity["s1"]?.lastText == nil)
}

@Test func aCommandShowsItsFirstLineOnly() {
    #expect(ActivityWire.target(of: ["command": "python3 - file.swift <<'EOF'\nprint(1)\nEOF"]) == "python3 - file.swift <<'EOF'")
}

@Test func sessionRecordsCarryTheirModel() {
    let info = ActivityWire.session(from: ["id": "s1", "title": "T", "location": ["directory": "/r/app"], "model": ["id": "claude-opus-5-5", "providerID": "anthropic"]])
    #expect(info?.providerID == "anthropic")
    #expect(info?.modelID == "claude-opus-5-5")
}

@Test func commandsReadAsTheirProgramAndSubcommand() {
    #expect(Narration.command("cd ~/x && export PATH=a:$PATH; droppykit build 2>&1 | grep -E 'x'") == "droppykit build")
    #expect(Narration.command("python3 -I - <<'EOF'") == "python3")
    #expect(Narration.command("FOO=1 /usr/bin/swift test --filter liveRelay") == "swift test")
    #expect(Narration.command("cd ~/projects") == nil)
}

@Test func toolCallsAreNarratedAndCountedPerTurn() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.tool.input.started", ["sessionID": "s1", "id": "c1", "name": "read"]),
        wire("session.tool.called", ["sessionID": "s1", "id": "c1", "input": ["filePath": "/r/Views.swift"]]),
        wire("session.tool.success", ["sessionID": "s1", "id": "c1"]),
        wire("session.tool.input.started", ["sessionID": "s1", "id": "c2", "name": "mcp__opencode__shell"]),
        wire("session.tool.called", ["sessionID": "s1", "id": "c2", "input": ["command": "cd ~/x && swift test 2>&1 | tail"]]),
    ])
    #expect(state.activity["s1"]?.narration == Narration(verb: "Running", object: "swift test"))
    #expect(state.activity["s1"]?.steps == 2)

    state.apply(ActivityWire.event(from: wire("session.tool.success", ["sessionID": "s1", "id": "c2"]), now: t0)!)
    #expect(state.activity["s1"]?.narration == .thinking)
    #expect(Narration(call: ToolCall(id: "x", name: "edit", target: "Views.swift", mark: .running)) == Narration(verb: "Editing", object: "Views.swift"))

    state.apply(.executionStarted(sessionID: "s1", at: t0.addingTimeInterval(60)))
    #expect(state.activity["s1"]?.steps == 0)
}

@Test func renamesAndModelOrAgentSwitchesReachTheSession() {
    var state = state(after: [
        wire("session.created", ["sessionID": "s1", "title": "", "location": ["directory": "/r/app"], "agent": "build",
                                 "model": ["id": "claude-sonnet-4.5", "providerID": "kiro"]]),
        wire("session.renamed", ["sessionID": "s1", "title": "Fix the relay"]),
        wire("session.agent.selected", ["sessionID": "s1", "agent": "plan"]),
        wire("session.model.selected", ["sessionID": "s1", "model": ["id": "gpt-5.5", "providerID": "openai"]]),
    ])
    #expect(state.sessions["s1"] == SessionInfo(id: "s1", title: "Fix the relay", directory: "/r/app", parentID: nil,
                                               providerID: "openai", modelID: "gpt-5.5", agent: "plan"))

    // A rename for a session never listed waits for its lookup instead of inventing a record.
    state.apply(ActivityWire.event(from: wire("session.renamed", ["sessionID": "ghost", "title": "?"]), now: t0)!)
    #expect(state.sessions["ghost"] == nil)
}

@Test func aChatIsNamedChatNotByItsFolder() {
    let chat = SessionInfo(id: "c", title: "T", directory: "/Users/me/.config/openchamber/chats/2026-10-24/session-e1cd64e5-4b01-4c31-8b5f-080fb3680563", parentID: nil)
    #expect(chat.isChat)
    #expect(chat.project == "Chat")
    // A project is its folder, even one whose name starts the same way.
    let project = SessionInfo(id: "p", title: "T", directory: "/Users/me/projects/session-replay", parentID: nil)
    #expect(!project.isChat)
    #expect(project.project == "session-replay")
}

@Test func anOpenCodeWorktreeIsNamedAfterItsProject() {
    let names = ActivityWire.projectNames(from: [
        ["id": "27b6", "canonical": "/home/me/projects/dc-ada"],
        ["id": "global", "canonical": "/"],
    ])
    #expect(names == ["27b6": "dc-ada"])

    var state = ActivityState()
    let worktree = SessionInfo(id: "w", title: "T", directory: "/home/me/.local/share/opencode/worktree/27b6/bugfix-ADAREP-378", parentID: nil)
    state.apply(.sessionsListed([worktree, SessionInfo(id: "p", title: "T", directory: "/home/me/projects/dc-ada-be", parentID: nil)]))
    #expect(state.sessions["w"]?.project == "bugfix-ADAREP-378")
    // The catalog can arrive after the sessions, and names the ones already listed.
    state.learnProjects(names)
    #expect(state.sessions["w"]?.project == "dc-ada")
    #expect(state.sessions["w"]?.folder == "bugfix-ADAREP-378")
    #expect(state.sessions["p"]?.project == "dc-ada-be")
    state.apply(.sessionsListed([worktree]))
    #expect(state.sessions["w"]?.project == "dc-ada")
}

@Test func aTurnIsReadBackFromItsHistoryNewestFirst() {
    func tool(_ id: String, _ status: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool", "id": id, "name": "shell", "state": ["status": status, "input": input]]
    }
    let turn = ActivityWire.turn(from: [
        ["type": "idle", "id": "m5"],
        ["type": "assistant", "id": "m4", "content": [["type": "text", "text": "Done. "], tool("c3", "running", ["command": "pnpm lint"])]],
        ["type": "synthetic", "id": "update", "text": "Build finished"],
        ["type": "assistant", "id": "m3", "content": [["type": "reasoning", "text": "…"], tool("c1", "completed", ["filePath": "/r/a.ts"]), tool("c2", "error", ["command": "pnpm test"])]],
        ["type": "user", "id": "m2", "text": "Fix the table"],
        ["type": "assistant", "id": "m1", "content": [tool("c0", "completed", [:])]],
    ], sessionID: "s1")
    #expect(turn.promptID == "m2")
    #expect(turn.prompt == "Fix the table")
    #expect(turn.calls.map(\.id) == ["c1", "c2", "c3"])
    #expect(turn.calls.map(\.mark) == [.succeeded, .failed, .running])
    #expect(turn.calls.first?.target == "a.ts")
    #expect(turn.lastText == "Done.")

    // Without its user message in reach, the turn stops at the one before it.
    let partial = ActivityWire.turn(from: [
        ["type": "assistant", "id": "m9", "content": [tool("c9", "running", [:])]],
        ["type": "idle", "id": "m8"],
        ["type": "assistant", "id": "m7", "content": [tool("c7", "completed", [:])]],
    ], sessionID: "s1")
    #expect(partial.promptID == nil)
    #expect(partial.calls.map(\.id) == ["c9"])
}

@Test func aPageOrSecretThatWaitsCountsAsWaiting() {
    var state = ActivityState()
    state.apply(ActivityWire.seed(from: [
        "sessions": ["s1": ["status": "busy", "turnStartedAt": 1_800_000_000_000]],
        "pending": ["s1": ["permissions": [], "forms": [], "pages": [["id": "call_1", "sessionID": "s1", "title": "Pick a layout"]]]],
    ], now: t0))
    #expect(state.pages.map(\.title) == ["Pick a layout"])
    #expect(state.phase(at: t0) == .waiting(count: 1))
    #expect(state.waitingSessionIDs == ["s1"])

    // A secret card waits the same way; its label can be empty.
    let secret: [String: Any] = ["type": "openchamber:page-waiting",
                                 "properties": ["sessionID": "s2", "directory": "/r", "page": ["id": "call_2", "title": ""]]]
    state.apply(ActivityWire.event(from: secret, now: t0)!)
    #expect(state.pages.last == PendingForm(id: "call_2", sessionID: "s2", title: "Waiting for your input", directory: "/r", source: .page))
    #expect(ActivityState.merged([state]).phase(at: t0) == .waiting(count: 2))

    state.apply(ActivityWire.event(from: ["type": "openchamber:page-settled", "properties": ["sessionID": "s1", "pageID": "call_1"]], now: t0)!)
    #expect(state.pages.map(\.id) == ["call_2"])
    #expect(state.waitingSessionIDs == ["s2"])
}

@Test func aLeadsOpenQuestionsWaitOnYouAsOne() {
    func lead(answered: [String] = []) -> [String: Any] {
        ["openchamber": ["lead": ["at": ms(t0), "answered": answered, "digest": ["updatedAt": ms(t0), "questions": [
            ["id": "relay", "title": "Relay", "question": "Ship it now?", "at": 5],
            ["id": "name", "title": "What to call it", "question": "", "at": 7],
        ]]]]]
    }
    var state = state(after: [
        wire("session.created", ["sessionID": "lead", "title": "Lead", "location": ["directory": "/r/app"]]),
        wire("session.metadata.updated", ["sessionID": "lead", "metadata": lead()]),
        wire("permission.asked", ["id": "p1", "sessionID": "s2", "action": "bash"]),
    ])
    #expect(state.leadQuestions.map(\.title) == ["Ship it now?"])
    #expect(state.leadQuestions.first?.moreQuestions == 1)
    #expect(state.pendingCount == 2)
    // It asks, but nothing stops it: what cannot go on comes first.
    #expect(state.waitingSessionIDs == ["s2", "lead"])
    #expect(state.blockedSessionIDs == ["s2"])

    // Answering one leaves the other, as a new card; an answer to an older revision does not count.
    let first = state.leadQuestions.first?.id
    state.apply(ActivityWire.event(from: ["type": "openchamber:session-metadata", "properties": ["sessionID": "lead", "metadata": lead(answered: ["relay@5", "name@6"])]], now: t0)!)
    #expect(state.leadQuestions.map(\.title) == ["What to call it"])
    #expect(state.leadQuestions.first?.id != first)

    // A rename says nothing about the questions; archiving the lead withdraws them.
    state.apply(ActivityWire.event(from: wire("session.renamed", ["sessionID": "lead", "title": "Relay lead"]), now: t0)!)
    #expect(state.leadQuestions.count == 1)
    state.apply(ActivityWire.event(from: wire("session.archived", ["sessionID": "lead"]), now: t0)!)
    #expect(state.leadQuestions.isEmpty)
    state.apply(ActivityWire.event(from: ["type": "openchamber:session-archived", "properties": ["sessionID": "lead", "archivedAt": NSNull()]], now: t0)!)
    #expect(state.leadQuestions.count == 1)

    // A subagent copies its lead's metadata, questions and all.
    state.apply(.sessionsListed([ActivityWire.session(from: ["id": "sub", "parentID": "lead", "metadata": lead()])!]))
    #expect(state.leadQuestions.map(\.sessionID) == ["lead"])
}

@Test func aSessionThatWorksForAnotherNamesItAndRunsOnItsOwn() {
    let child: [String: Any] = ["openchamber": ["kind": "operator-child", "parentID": "lead"]]
    var state = state(after: [
        wire("session.created", ["sessionID": "child", "title": "Fix", "location": ["directory": "/r/app"], "metadata": child]),
        wire("session.execution.started", ["sessionID": "lead"]),
        wire("session.execution.started", at: t0.addingTimeInterval(5), ["sessionID": "child"]),
    ])
    #expect(state.sessions["child"]?.ownerID == "lead")
    // Unlike a subagent's, its turn is no part of its owner's.
    #expect(state.busySessionIDs == ["lead", "child"])

    // A subagent copies that link; the session that called it is its owner.
    #expect(ActivityWire.session(from: ["id": "sub", "parentID": "child", "metadata": child])?.ownerID == "child")
    // A scheduled run's own metadata is no link.
    #expect(ActivityWire.session(from: ["id": "s", "metadata": ["openchamber": ["kind": "scheduled", "parentID": "x"]]])?.ownerID == nil)

    // Taken over by you, it is yours again.
    state.apply(ActivityWire.event(from: wire("session.metadata.updated", ["sessionID": "child", "metadata": ["openchamber": [String: Any]()]]), now: t0)!)
    #expect(state.sessions["child"]?.ownerID == nil)
}

@Test @MainActor func doneCardsGrowWithTheReplyButDoNotRevealItsLengthWhilePresenting() {
    let short = "Done."
    let long = String(repeating: "Another changed file.\n", count: 20)
    #expect(NoticeCard.doneHeight(detail: long, hasReplies: true, presenting: false)
            > NoticeCard.doneHeight(detail: short, hasReplies: true, presenting: false))
    #expect(NoticeCard.doneHeight(detail: long, hasReplies: true, presenting: true)
            == NoticeCard.doneHeight(detail: short, hasReplies: true, presenting: true))
}

@Test @MainActor func quickRepliesFollowTheResultWithoutOverwritingCustomSlots() {
    let defaults = OpenchamberDroplet.defaultQuickReplies
    let changed = TurnDiff(files: 1)
    #expect(OpenchamberDroplet.replies(defaults, failed: false, diff: changed).contains("Commit it"))
    #expect(!OpenchamberDroplet.replies(defaults, failed: false, diff: TurnDiff()).contains("Commit it"))
    #expect(!OpenchamberDroplet.replies(defaults, failed: false, diff: nil).contains("Commit it"))
    #expect(OpenchamberDroplet.replies(defaults, failed: true, diff: changed).first == "Retry")
    #expect(OpenchamberDroplet.replies(["Commit it", " Verify logs ", ""], failed: true, diff: nil) == ["Retry", "Verify logs"])
    #expect(OpenchamberDroplet.replies(["", "  ", ""], failed: true, diff: nil).isEmpty)
    #expect(OpenchamberDroplet.replies(defaults, failed: false, diff: changed, reviewing: true).last == "Review changes")
    #expect(OpenchamberDroplet.replies(["", "Run the tests", "Ask first"], failed: false, diff: changed, reviewing: true) == ["Run the tests", "Ask first"])
}

@Test @MainActor func failedTestsSuggestAFixUntilTheRerunPasses() {
    var turn = SessionActivity()
    turn.calls = [ToolCall(id: "1", name: "shell", target: "swift test", mark: .failed),
                  ToolCall(id: "2", name: "read", target: "test", mark: .succeeded)]
    let choices = OpenchamberDroplet.replies(OpenchamberDroplet.defaultQuickReplies, failed: false,
                                            diff: TurnDiff(files: 1), testsFailed: turn.testsFailed)
    #expect(choices.first == "Fix failing tests")
    #expect(!choices.contains("Commit it"))
    turn.calls.append(ToolCall(id: "3", name: "shell", target: "swift test", mark: .succeeded))
    #expect(!turn.testsFailed)
    turn.calls.append(ToolCall(id: "4", name: "shell", target: "cat test", mark: .failed))
    #expect(!turn.testsFailed)
    turn.calls.append(ToolCall(id: "5", name: "shell", target: "pnpm run test", mark: .failed))
    #expect(turn.testsFailed)
}

@Test @MainActor func focusMutesActivityForHalfAnHourButNeverDecisions() throws {
    let droplet = OpenchamberDroplet()
    let work = ActivityPhase.working(sessions: 2, since: t0)
    let start = Date()
    #expect(droplet.showsActivity(work))
    droplet.toggleQuiet()
    let until = try #require(droplet.quietUntil)
    #expect(until >= start.addingTimeInterval(1800) && until <= Date().addingTimeInterval(1800))
    #expect(!droplet.showsActivity(work))
    #expect(!droplet.showsActivity(.failed(sessionID: "failed")))
    #expect(droplet.showsActivity(.waiting(count: 1)))
    droplet.toggleQuiet()
    #expect(droplet.showsActivity(work))
    #expect(!droplet.showsActivity(.idle))
    droplet.deactivate()
}

@Test @MainActor func typedPromptOnlyTakesFocusWhileVisibleAndKeepsItsTargetOnFailure() async {
    let droplet = OpenchamberDroplet()
    #expect(droplet.widgetDescriptors[0].focusPolicy == .none)
    droplet.composeNew(in: "/repo", on: "devbox")
    let action = droplet.draft?.action
    droplet.draftText = "  "
    droplet.submitDraft()
    #expect(droplet.actions.isEmpty)
    #expect(droplet.widgetDescriptors[0].focusPolicy == .keyboardFocusable)
    droplet.draftText = "Review the tests"
    droplet.setPresenting(true)
    droplet.submitDraft()
    #expect(droplet.actions.isEmpty)
    #expect(droplet.widgetDescriptors[0].focusPolicy == .none)
    droplet.setPresenting(false)
    droplet.submitDraft()
    droplet.composeNew(in: "/other", on: "another")
    #expect(droplet.draft?.serverID == "devbox")
    #expect(droplet.draft?.action == action)
    #expect(droplet.actions.values.first == .sending)
    for _ in 0..<20 where droplet.actions.values.first == .sending { await Task.yield() }
    #expect(droplet.actions.values.first == .failed)
    #expect(droplet.draftText == "Review the tests")
    droplet.submitDraft()
    #expect(droplet.actions.values.first == .sending)
    droplet.deactivate()
    #expect(droplet.draftText.isEmpty)
    #expect(droplet.draft == nil)
}

@Test func recentResultsAreTheLastVisibleTurnOfEachSessionInTimeOrder() {
    var state = ActivityState()
    state.apply(.sessionsListed([
        SessionInfo(id: "a", title: "First", directory: "/repo"),
        SessionInfo(id: "b", title: "Second", directory: "/repo"),
        SessionInfo(id: "child", title: "Child", directory: "/repo", parentID: "a"),
        SessionInfo(id: "old", title: "Archived", directory: "/repo", isArchived: true),
    ]))
    for id in ["a", "b", "child", "old"] { state.apply(.executionEnded(sessionID: id, outcome: .succeeded, at: t0)) }
    state.apply(.executionEnded(sessionID: "a", outcome: .failed, at: t0.addingTimeInterval(2), error: "No quota"))
    #expect(state.recentSessionIDs == ["a", "b"])
    #expect(state.activity["a"]?.failureMessage == "No quota")
    state.apply(.executionStarted(sessionID: "a", at: t0.addingTimeInterval(3)))
    #expect(state.activity["a"]?.failureMessage == nil)
    #expect(state.recentSessionIDs == ["b"])
    state.apply(.executionEnded(sessionID: "a", outcome: .interrupted, at: t0.addingTimeInterval(4)))
    state.apply(.sessionDeleted("b"))
    #expect(state.recentSessionIDs.isEmpty)
}

@Test @MainActor func aReplyToAMissingResultIsDiscardedBeforeSending() {
    let droplet = OpenchamberDroplet()
    droplet.send("Commit it", to: "s1", replyingTo: t0)
    #expect(droplet.actions.isEmpty)
    droplet.send("What are you working on?", to: "s1")
    #expect(droplet.actions[.message("s1")] == .sending)
    droplet.deactivate()
}

@Test func aNewPromptOrReconnectRetiresThePreviousResultEvenWithoutAStartEvent() {
    var state = ActivityState()
    state.apply(.promptDelivered(sessionID: "s1", messageID: "old", text: "Old prompt"))
    state.apply(.textEnded(sessionID: "s1", text: "Old result"))
    state.apply(.executionEnded(sessionID: "s1", outcome: .succeeded, at: t0))
    var reconnected = state
    reconnected.apply(.seeded(busy: ["s1": t0], permissions: [], forms: [], pages: []))
    #expect(reconnected.activity["s1"]?.lastText == nil)
    #expect(reconnected.activity["s1"]?.promptID == nil)
    state.apply(.promptDelivered(sessionID: "s1", messageID: "new", text: "New prompt"))
    #expect(state.activity["s1"]?.endedAt == nil)
    state.apply(.executionStarted(sessionID: "s1", at: t0))
    state.recover(RecoveredTurn(promptID: "old", prompt: "Old prompt", calls: [], lastText: "Old result"), sessionID: "s1")
    #expect(state.activity["s1"]?.lastText == nil)
    #expect(state.activity["s1"]?.promptID == "new")
}

@Test func theInboxKeepsEveryRequestButCountsEachSessionOnlyOnce() {
    var mac = ActivityState()
    mac.apply(.executionStarted(sessionID: "waiting", at: t0))
    mac.apply(.permissionAsked(PendingPermission(id: "p", sessionID: "waiting", action: "bash", resources: [], directory: nil)))
    mac.apply(.formCreated(PendingForm(id: "f", sessionID: "waiting", title: "Which?")))
    var remote = ActivityState()
    remote.apply(.pageWaiting(PendingForm(id: "page", sessionID: "remote", title: "Review")))
    remote.apply(.workflowChanged(WorkflowRun(id: "run", name: "Review", state: .awaitingApproval, phases: [])))
    remote.apply(.executionStarted(sessionID: "running", at: t0))
    var merged = ActivityState.merged([mac, remote])
    #expect(merged.requests.count == 4)
    #expect(merged.phase(at: t0) == .waiting(count: 3))
    #expect(merged.runningSessionIDs == ["running"])
    let selected = merged.requests[2]
    merged.apply(.permissionSettled(sessionID: "waiting", requestID: "p"))
    #expect(merged.requests.first { $0.id == selected.id } == selected)
    #expect(merged.waitingSessionIDs == ["waiting", "remote"])
    merged.apply(.workflowChanged(WorkflowRun(id: "run", name: "Review", state: .running, phases: [])))
    #expect(merged.phase(at: t0) == .waiting(count: 2))
    #expect(merged.runningWorkflows.map(\.id) == ["run"])
}

@Test func failuresAndStallsComeBeforeHealthySessions() {
    var state = ActivityState()
    state.apply(.executionStarted(sessionID: "busy", at: t0))
    state.apply(.executionStarted(sessionID: "quiet", at: t0.addingTimeInterval(1)))
    state.apply(.executionEnded(sessionID: "failed", outcome: .failed, at: t0))
    #expect(state.otherSessionIDs(at: t0, stuck: ["quiet"]) == ["failed", "quiet", "busy"])
    #expect(state.otherSessionIDs(at: t0.addingTimeInterval(ActivityState.failureTTL), stuck: []) == ["busy", "quiet"])
}

@Test func pinKeepsAnIdleSessionBelowFailuresAndStallsWithoutCountingItAsRunning() {
    var state = ActivityState()
    state.apply(.sessionsListed([SessionInfo(id: "pin", title: "Keep in sight", directory: "/repo")]))
    state.apply(.executionStarted(sessionID: "busy", at: t0))
    state.apply(.executionStarted(sessionID: "quiet", at: t0.addingTimeInterval(1)))
    state.apply(.executionEnded(sessionID: "failed", outcome: .failed, at: t0))
    func rows() -> [String] { state.otherSessionIDs(at: t0, stuck: ["quiet"], pinned: "pin") }
    #expect(rows() == ["failed", "quiet", "pin", "busy"])
    #expect(state.runningSessionIDs == ["busy", "quiet"])
    state.apply(.executionStarted(sessionID: "pin", at: t0))
    #expect(rows() == ["failed", "quiet", "pin", "busy"])
    state.apply(.formCreated(PendingForm(id: "q", sessionID: "pin", title: "Ready?")))
    #expect(rows() == ["failed", "quiet", "busy"])
    state.apply(.formSettled(sessionID: "pin", formID: "q"))
    state.apply(.executionEnded(sessionID: "pin", outcome: .succeeded, at: t0))
    state.apply(.sessionChanged(SessionChange(sessionID: "pin", isArchived: true)))
    #expect(rows() == ["failed", "quiet", "busy"])
    // A reconnect seeds running IDs before it lists the sessions.
    #expect(state.otherSessionIDs(at: t0, stuck: ["quiet"], pinned: "busy") == ["failed", "quiet", "busy"])
}

@Test @MainActor func theCommandCenterListsWhatNeedsYouFirstAndEachSessionOnce() {
    let state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.execution.started", at: t0.addingTimeInterval(5), ["sessionID": "s2"]),
        wire("permission.asked", ["id": "p1", "sessionID": "s2", "action": "bash"]),
    ])
    #expect(state.liveSessionIDs == ["s2", "s1"])

    #expect(OpenchamberDroplet.menuBarStatus(of: state.phase(at: t0))?.text == "1")
    #expect(OpenchamberDroplet.menuBarStatus(of: .working(sessions: 3, since: t0))?.text == "3")
    // Nothing to say leaves the menu bar alone.
    #expect(OpenchamberDroplet.menuBarStatus(of: .idle) == nil)
}

@Test func aRecoveredTurnGoesUnderWhatWasHeardLive() {
    var state = state(after: [
        wire("session.tool.input.started", ["sessionID": "s1", "id": "c3", "name": "shell"]),
        wire("session.tool.success", ["sessionID": "s1", "id": "c3"]),
        wire("session.text.ended", ["sessionID": "s1", "text": "Heard live."]),
    ])
    state.recover(RecoveredTurn(promptID: "m2", prompt: "Fix the table", calls: [
        ToolCall(id: "c1", name: "read", target: "a.ts", mark: .succeeded),
        ToolCall(id: "c3", name: "shell", target: nil, mark: .running),
    ], lastText: "Older words."), sessionID: "s1")

    let activity = state.activity["s1"]
    #expect(activity?.calls.map(\.id) == ["c1", "c3"])
    #expect(activity?.calls.last?.mark == .succeeded)
    #expect(activity?.steps == 2)
    #expect(activity?.lastText == "Heard live.")
    #expect(activity?.prompt == "Fix the table")
    #expect(activity?.promptID == "m2")
}

@Test func theRunnerNamesModelProfileAndServer() {
    let session = SessionInfo(id: "s1", title: "T", directory: "/r", parentID: nil, providerID: "kiro", modelID: "kiro/claude-sonnet-4.5", agent: "build")
    #expect(Formatting.runner(of: session, server: "devbox") == "claude-sonnet-4.5 · Build · devbox")
    #expect(Formatting.runner(of: session, model: "Sonnet 4.5", server: "devbox") == "Sonnet 4.5 · Build · devbox")
    var reasoning = session
    reasoning.variant = "xhigh"
    #expect(Formatting.runner(of: reasoning, model: "Sonnet 4.5", server: nil) == "Sonnet 4.5 xhigh · Build")
    #expect(Formatting.runner(of: reasoning, model: "Sonnet 4.5", server: "devbox", showsAgent: false) == "Sonnet 4.5 xhigh · devbox")
    reasoning.variant = "default"
    #expect(Formatting.runner(of: reasoning, model: "Sonnet 4.5", server: nil) == "Sonnet 4.5 · Build")
    #expect(Formatting.runner(of: SessionInfo(id: "s2", title: "T", directory: "/r", parentID: nil, providerID: "claude-code"), server: nil) == "Claude")
}

@Test func aTurnStreamsItsWordsAndCarriesItsContextAndPrompt() {
    var state = state(after: [
        wire("session.inbox.enqueued", ["sessionID": "s1", "inboxID": "msg_prompt", "item": ["type": "user", "payload": ["text": "Test the build"]]]),
        wire("session.inbox.delivered", ["sessionID": "s1", "inboxID": "msg_prompt"]),
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.text.started", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0]),
        wire("session.text.delta", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0, "delta": "The tests "]),
        wire("session.text.delta", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0, "delta": "failed"]),
        wire("session.step.ended", ["sessionID": "s1", "tokens": ["input": 1_000, "output": 200, "reasoning": 0, "cache": ["read": 40_000, "write": 800]]]),
    ])
    #expect(state.activity["s1"]?.liveText == "The tests failed")
    #expect(state.activity["s1"]?.narration == .writing)
    #expect(state.activity["s1"]?.contextTokens == 42_000)
    #expect(state.activity["s1"]?.promptID == "msg_prompt")

    state.apply(ActivityWire.event(from: wire("session.text.ended", ["sessionID": "s1", "text": "The tests failed."]), now: t0)!)
    #expect(state.activity["s1"]?.liveText == nil)
    #expect(state.activity["s1"]?.lastText == "The tests failed.")
    #expect(state.activity["s1"]?.narration == .thinking)

    // The server's own total wins over the parts, which add up every round trip.
    #expect(ActivityWire.contextTokens(of: ["total": 9_000, "input": 1, "cache": ["read": 99_999]]) == 9_000)

    state.apply(ActivityWire.event(from: wire("session.compaction.started", ["sessionID": "s1", "reason": "auto", "recent": ""]), now: t0)!)
    #expect(state.activity["s1"]?.narration == .compacting)
    state.apply(ActivityWire.event(from: wire("session.compaction.ended", ["sessionID": "s1", "reason": "auto", "recent": "", "text": "…"]), now: t0)!)
    #expect(state.activity["s1"]?.narration == .thinking)
    #expect(state.activity["s1"]?.contextTokens == nil)
}

@Test func aBranchUpdateLandsOnItsProject() {
    let state = state(after: [wire("vcs.branch.updated", directory: "/r/app", ["branch": "fix/utc"])])
    #expect(state.branches["/r/app"] == "fix/utc")
}

@Test func aOnePickFormBecomesButtonsWithTheRecommendedFirst() {
    let form = ActivityWire.form(from: [
        "id": "f1", "sessionID": "s1", "title": "Questions",
        "fields": [["key": "tz", "type": "string", "title": "Which timezone?", "custom": true, "options": [
            ["value": "local", "label": "The user's timezone"],
            ["value": "utc", "label": "UTC everywhere (Recommended)"],
        ]]],
    ], directory: nil)
    #expect(form?.choice == FormChoice(key: "tz", options: [
        .init(value: "utc", label: "UTC everywhere", recommended: true),
        .init(value: "local", label: "The user's timezone", recommended: false),
    ], custom: true, title: "Which timezone?"))

    // Two fields, or a field without options, use the editor.
    let two = ActivityWire.form(from: ["id": "f2", "sessionID": "s1", "fields": [
        ["key": "a", "type": "string", "options": [["value": "x", "label": "X"]]],
        ["key": "b", "type": "boolean"],
    ]], directory: nil)
    #expect(two?.choice == nil)
    #expect(two?.fields.count == 2)
    #expect(ActivityWire.form(from: ["id": "f3", "sessionID": "s1", "fields": [["key": "a", "type": "string"]]], directory: nil)?.choice == nil)
}

@Test func theSameCallFailingThreeTimesIsALoop() {
    var activity = SessionActivity()
    let runs: [(String, ToolMark)] = [("pnpm test", .failed), ("a.ts", .succeeded), ("pnpm test", .failed), ("pnpm test", .failed)]
    activity.calls = runs.enumerated().map { index, run in
        ToolCall(id: "c\(index)", name: run.0 == "a.ts" ? "edit" : "bash", target: run.0, mark: run.1)
    }
    #expect(activity.repeatedFailure?.failures == 3)
    #expect(activity.repeatedFailure?.call.object == "pnpm test")

    // Passing on its latest try ends the loop.
    activity.calls.append(ToolCall(id: "c9", name: "bash", target: "pnpm test", mark: .succeeded))
    #expect(activity.repeatedFailure == nil)
}

@Test func backgroundUpdatesDoNotReplaceTheUserMessageForChangesAndUndo() {
    let state = state(after: [
        wire("session.inbox.enqueued", ["sessionID": "s1", "inboxID": "prompt", "item": ["type": "user", "payload": ["text": "Fix the cache"]]]),
        wire("session.inbox.delivered", ["sessionID": "s1", "inboxID": "prompt"]),
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.inbox.enqueued", ["sessionID": "s1", "inboxID": "update", "item": ["type": "synthetic", "payload": ["text": "Build finished"]]]),
        wire("session.inbox.delivered", ["sessionID": "s1", "inboxID": "update"]),
        wire("session.execution.succeeded", ["sessionID": "s1"]),
    ])
    #expect(state.activity["s1"]?.promptID == "prompt")
    #expect(state.activity["s1"]?.prompt == "Fix the cache")
}

@Test func aTurnKnowsWhatItWasAskedAndWhatItIsThinking() {
    var state = state(after: [
        // Queued while the last turn ran: its words come with the queueing, its id with the delivery.
        wire("session.inbox.enqueued", ["sessionID": "s1", "inboxID": "msg_q", "item": ["type": "user", "payload": ["text": "Fix the cache"], "delivery": "queue"]]),
        wire("session.inbox.enqueued", ["sessionID": "s1", "inboxID": "msg_c", "item": ["type": "compaction", "payload": [:]]]),
        wire("session.inbox.delivered", ["sessionID": "s1", "inboxID": "msg_q"]),
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("session.reasoning.started", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0]),
        wire("session.reasoning.delta", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0, "delta": "The key is "]),
        wire("session.reasoning.delta", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0, "delta": "the title"]),
    ])
    #expect(state.activity["s1"]?.promptID == "msg_q")
    #expect(state.activity["s1"]?.prompt == "Fix the cache")
    #expect(state.activity["s1"]?.queuedPrompts.isEmpty == true)
    #expect(state.activity["s1"]?.reasoning == "The key is the title")

    // The ended thought is the whole of it; a call starting puts it away, and
    // a late delta does not bring it back.
    state.apply(ActivityWire.event(from: wire("session.reasoning.ended", ["sessionID": "s1", "assistantMessageID": "msg_a", "ordinal": 0, "text": "The key is the title.\n"]), now: t0)!)
    #expect(state.activity["s1"]?.reasoning == "The key is the title.")
    state.apply(.toolStarted(sessionID: "s1", callID: "c1", name: "read"))
    state.apply(.reasoningStreamed(sessionID: "s1", delta: "late"))
    #expect(state.activity["s1"]?.reasoning == nil)

    // A prompt looked up later brings its words along.
    state.apply(.promptDelivered(sessionID: "s1", messageID: "msg_n", text: "Now the tests"))
    #expect(state.activity["s1"]?.prompt == "Now the tests")
    // After a missed enqueue, the history supplies the verified user message.
    state.apply(.promptDelivered(sessionID: "s2", messageID: "msg_x"))
    #expect(state.activity["s2"]?.promptID == nil)
    state.recover(RecoveredTurn(promptID: "msg_user", prompt: "Retry", calls: []), sessionID: "s2")
    #expect(state.activity["s2"]?.promptID == "msg_user")
}

@Test func tokenCountsReadAtAGlance() {
    #expect(Formatting.tokens(870) == "870")
    #expect(Formatting.tokens(412_000) == "412k")
    #expect(Formatting.tokens(999_600) == "1M")
    #expect(Formatting.tokens(1_048_576) == "1M")
    #expect(Formatting.tokens(1_500_000) == "1.5M")
}

@Test func anyOtherEventAboutASessionCountsAsHearingFromIt() {
    let event = ActivityWire.event(from: wire("session.tool.input.delta", ["sessionID": "s1", "delta": "{"]), now: t0)
    #expect(event == .heard(sessionID: "s1"))
    #expect(event?.sessionID == "s1")
    // Without a session there is nothing to hear from.
    #expect(ActivityWire.event(from: wire("vcs.status.changed", [:]), now: t0) == nil)
}

@Test func aHeadlineIsTheFirstSentenceWithoutMarkdown() {
    #expect(Formatting.headline(from: "Switched `formatDate` to UTC. Then added a test.") == "switched formatDate to UTC")
    #expect(Formatting.headline(from: "UTC everywhere now\nmore below") == "UTC everywhere now")
    #expect(Formatting.headline(from: "   ") == nil)
    #expect(Formatting.headline(from: String(repeating: "word ", count: 30), limit: 20)?.count == 20)
    #expect(Formatting.list(["a", "b", "c"]) == "a, b and c")
    #expect(Formatting.list(["a"]) == "a")
}

@Test func finishedCallsReadInThePastTense() {
    #expect(Narration(call: ToolCall(id: "c", name: "bash", target: "pnpm test", mark: .succeeded)).pastVerb == "Ran")
    #expect(Narration(call: ToolCall(id: "c", name: "edit", target: "a.swift", mark: .failed)).pastVerb == "Edited")
}

@Test func theNewestWordsOfALongMessageShow() {
    let text = String(repeating: "word ", count: 60) + "end"
    let tail = Formatting.tail(text, limit: 20)
    #expect(tail.hasPrefix("…"))
    #expect(tail.hasSuffix("end"))
    #expect(tail.count <= 21)
    #expect(Formatting.tail("short") == "short")
    #expect(Formatting.duration(6_120) == "1h 42m")
    #expect(Formatting.duration(2_520) == "42m")
}

@Test func lastWordsDrawTheirMarkdownAndFollowNoLink() {
    let text = Formatting.inlineMarkdown("`formatDate` in **src/format.ts**, see [the PR](https://example.com/1)")
    #expect(String(text.characters) == "formatDate in src/format.ts, see the PR")
    #expect(text.runs.allSatisfy { $0.link == nil })
    #expect(text.runs.contains { $0.inlinePresentationIntent == .code })
}

@Test func permissionsReadAsVerbs() {
    #expect(Formatting.permissionVerb("bash") == "run")
    #expect(Formatting.permissionVerb("edit") == "edit")
    #expect(Formatting.permissionVerb("external_directory") == "external directory")
}

@Test func shellBlocksReadAsTheCommandInside() {
    #expect(Narration.command("for i in 1 2 3; do swift test; done") == "swift test")
    #expect(Narration.command("if [ -f x ]; then make build; fi") == "make build")
    #expect(Narration.command("while true; do sleep 5; done") == "sleep 5")
    // A loop over lines, and a message before the work: the work.
    #expect(Narration.command("for f in a b; do\n  printf \"%s\" \"$f\"\ndone\ngit diff --stat | tail -1") == "git diff")
    #expect(Narration.command("echo \"Probando\" && git log --oneline -5") == "git log")
}

@Test func theHoverCardGetsTheCallInFull() {
    let state = state(after: [
        wire("session.tool.called", ["sessionID": "s1", "id": "c1", "name": "bash", "input": ["command": "for f in a b; do\n  swift test\ndone\n"]]),
        wire("session.tool.called", ["sessionID": "s1", "id": "c2", "name": "edit", "input": ["filePath": "/r/app/Sources/App/Views.swift"]]),
    ])
    let calls = state.activity["s1"]?.calls ?? []
    #expect(calls.first?.target == "for f in a b; do")
    #expect(calls.first?.detail == "for f in a b; do\n  swift test\ndone")
    #expect(calls.first.map(Narration.init(call:))?.object == "swift test")
    #expect(calls.last?.target == "Views.swift")
    #expect(Formatting.shortPath(calls.last?.detail ?? "", in: "/r/app") == "Sources/App/Views.swift")
    #expect(Formatting.shortPath("/elsewhere/x.swift", in: "/r/app") == "/elsewhere/x.swift")
}

@Test func aFailedTurnCarriesOpenCodesError() {
    let failed = ActivityWire.event(from: wire("session.execution.failed", ["sessionID": "s1", "error": ["type": "ProviderAuthError", "message": "token expired"]]), now: t0)
    #expect(failed == .executionEnded(sessionID: "s1", outcome: .failed, at: t0, error: "ProviderAuthError: token expired"))
    let bare = ActivityWire.event(from: wire("session.execution.failed", ["sessionID": "s1"]), now: t0)
    #expect(bare == .executionEnded(sessionID: "s1", outcome: .failed, at: t0, error: nil))
}

@Test func aFormReadsAsItsFirstQuestionNotItsHeader() {
    let event = ActivityWire.event(from: wire("form.created", ["form": [
        "id": "f1", "sessionID": "s1", "title": "Questions",
        "fields": [["key": "a", "title": "Prueba", "description": "¿Se vio la tarjeta?"], ["key": "b", "title": "¿Y la otra?"]],
    ]]), now: t0)
    guard case let .formCreated(form) = event else { Issue.record("no form: \(String(describing: event))"); return }
    #expect(form.title == "¿Se vio la tarjeta?")
    #expect(form.moreQuestions == 1)

    let bare = ActivityWire.event(from: wire("form.created", ["form": ["id": "f2", "sessionID": "s1", "title": "Pick one", "fields": [["key": "a"]]]]), now: t0)
    guard case let .formCreated(header) = bare else { Issue.record("no form"); return }
    #expect(header.title == "Pick one")
}

@Test func leadTurnsStayQuietOnAutonomousWakesAndShowAsUpdatesWhenPrompted() {
    let leadMeta: [String: Any] = ["openchamber": ["lead": ["at": ms(t0)]]]
    var state = state(after: [
        wire("session.created", ["sessionID": "lead", "title": "Migration lead", "location": ["directory": "/r/app"], "metadata": leadMeta]),
        wire("session.created", ["sessionID": "sub", "title": "Explore", "parentID": "lead", "location": ["directory": "/r/app"], "metadata": leadMeta]),
    ])
    #expect(state.sessions["lead"]?.isLead == true)
    // A subagent copies its lead's metadata, so a session with a parent is never a lead.
    #expect(state.sessions["sub"]?.isLead == false)

    // A rename keeps the lead mark; clearing lead metadata removes it.
    state.apply(ActivityWire.event(from: wire("session.renamed", ["sessionID": "lead", "title": "TypeScript migration"]), now: t0)!)
    #expect(state.sessions["lead"]?.isLead == true)

    // 1. Autonomous wake (child report): silent, no finishing flash, out of Recent.
    let autoEnd = t0.addingTimeInterval(20)
    for payload in [
        wire("session.synthetic", ["sessionID": "lead", "text": "<openchamber-session>done</openchamber-session>", "metadata": ["source": "openchamber-session"]]),
        wire("session.execution.started", at: t0.addingTimeInterval(5), ["sessionID": "lead"]),
        wire("session.text.ended", at: t0.addingTimeInterval(15), ["sessionID": "lead", "text": "Strand 1 merged."]),
        wire("session.execution.succeeded", at: autoEnd, ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(state.activity["lead"]?.fromUser == false)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .none)
    #expect(state.phase(at: autoEnd.addingTimeInterval(0.5)) == .idle)
    #expect(state.recentSessionIDs.isEmpty)

    // 2. User prompt: shows as a lead update, still never flashes green "Done", appears in Recent.
    let userEnd = t0.addingTimeInterval(50)
    for payload in [
        wire("session.inbox.enqueued", at: t0.addingTimeInterval(30), ["sessionID": "lead", "inboxID": "u1", "item": ["type": "user", "payload": ["text": "Where do we stand?"]]]),
        wire("session.inbox.delivered", at: t0.addingTimeInterval(31), ["sessionID": "lead", "inboxID": "u1"]),
        wire("session.execution.started", at: t0.addingTimeInterval(32), ["sessionID": "lead"]),
        wire("session.text.ended", at: t0.addingTimeInterval(45), ["sessionID": "lead", "text": "Two of three strands are merged."]),
        wire("session.execution.succeeded", at: userEnd, ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(state.activity["lead"]?.fromUser == true)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .leadUpdate)
    #expect(state.phase(at: userEnd.addingTimeInterval(0.5)) == .idle)
    #expect(state.recentSessionIDs == ["lead"])

    // 3. A subsequent autonomous wake clears the previous user flag and stays silent again.
    let autoEnd2 = t0.addingTimeInterval(80)
    for payload in [
        wire("session.inbox.enqueued", at: t0.addingTimeInterval(60), ["sessionID": "lead", "inboxID": "w1", "item": ["type": "synthetic", "payload": ["text": "Timer fired", "metadata": ["source": "openchamber-wait"]]]]),
        wire("session.inbox.delivered", at: t0.addingTimeInterval(61), ["sessionID": "lead", "inboxID": "w1"]),
        wire("session.execution.started", at: t0.addingTimeInterval(62), ["sessionID": "lead"]),
        wire("session.text.ended", at: t0.addingTimeInterval(75), ["sessionID": "lead", "text": "CI is still running."]),
        wire("session.execution.succeeded", at: autoEnd2, ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(state.activity["lead"]?.fromUser == false)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .none)
    #expect(state.recentSessionIDs.isEmpty)

    // 4. An autonomous failure still announces as failed and appears in Recent.
    let failEnd = t0.addingTimeInterval(100)
    for payload in [
        wire("session.execution.started", at: t0.addingTimeInterval(90), ["sessionID": "lead"]),
        wire("session.execution.failed", at: failEnd, ["sessionID": "lead", "error": ["message": "quota exceeded"]]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .failed) == .failed)
    #expect(state.recentSessionIDs == ["lead"])

    // 5. Removing the lead mark turns it back into an ordinary session.
    state.apply(ActivityWire.event(from: wire("session.metadata.updated", ["sessionID": "lead", "metadata": ["openchamber": [String: Any]()]]), now: t0)!)
    #expect(state.sessions["lead"]?.isLead == false)
    state.apply(.executionStarted(sessionID: "lead", at: t0.addingTimeInterval(110)))
    state.apply(.executionEnded(sessionID: "lead", outcome: .succeeded, at: t0.addingTimeInterval(120)))
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .done)
}

@Test func leadDigestAnswerCountsAsUserTurnAndNewQuestionsSuppressUpdateCard() {
    func leadMeta(questions: [[String: Any]] = []) -> [String: Any] {
        ["openchamber": ["lead": ["at": ms(t0), "digest": ["updatedAt": ms(t0), "questions": questions]]]]
    }
    var state = state(after: [
        wire("session.created", ["sessionID": "lead", "title": "Lead", "location": ["directory": "/r/app"], "metadata": leadMeta()]),
    ])

    // Answering a digest question wakes the lead as a user turn.
    let end1 = t0.addingTimeInterval(10)
    for payload in [
        wire("session.synthetic", ["sessionID": "lead", "metadata": ["openchamberLeadAnswer": ["answers": [["question": "Ship?", "answer": "Yes"]]]]]),
        wire("session.execution.started", at: t0.addingTimeInterval(1), ["sessionID": "lead"]),
        wire("session.text.ended", at: t0.addingTimeInterval(8), ["sessionID": "lead", "text": "Shipping now."]),
        wire("session.execution.succeeded", at: end1, ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .leadUpdate)

    // If the lead opens a new digest question during a user turn, the question card speaks for it.
    let q1: [[String: Any]] = [["id": "auth", "at": 1, "question": "OAuth or API key?"]]
    for payload in [
        wire("session.inbox.enqueued", ["sessionID": "lead", "inboxID": "u2", "item": ["type": "user", "payload": ["text": "Start auth"]]]),
        wire("session.inbox.delivered", ["sessionID": "lead", "inboxID": "u2"]),
        wire("session.execution.started", at: t0.addingTimeInterval(20), ["sessionID": "lead"]),
        ["type": "openchamber:session-metadata", "properties": ["sessionID": "lead", "metadata": leadMeta(questions: q1)]],
        wire("session.text.ended", at: t0.addingTimeInterval(25), ["sessionID": "lead", "text": "Added a question to the digest."]),
        wire("session.execution.succeeded", at: t0.addingTimeInterval(26), ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(state.activity["lead"]?.askedQuestion == true)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .none)

    // A later user turn that leaves the existing question untouched still posts an update card.
    for payload in [
        wire("session.inbox.enqueued", ["sessionID": "lead", "inboxID": "u3", "item": ["type": "user", "payload": ["text": "What branch is strand 2 on?"]]]),
        wire("session.inbox.delivered", ["sessionID": "lead", "inboxID": "u3"]),
        wire("session.execution.started", at: t0.addingTimeInterval(40), ["sessionID": "lead"]),
        ["type": "openchamber:session-metadata", "properties": ["sessionID": "lead", "metadata": leadMeta(questions: q1)]],
        wire("session.text.ended", at: t0.addingTimeInterval(45), ["sessionID": "lead", "text": "It is on fix/auth."]),
        wire("session.execution.succeeded", at: t0.addingTimeInterval(46), ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(state.activity["lead"]?.askedQuestion == false)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .leadUpdate)

    // Recovered history distinguishes autonomous wakes from user-authored synthetic answers.
    let autonomous = ActivityWire.turn(from: [
        ["type": "assistant", "id": "a2", "content": [["type": "text", "text": "Merged."]]],
        ["type": "synthetic", "id": "syn", "metadata": ["source": "openchamber-session"]],
        ["type": "idle", "id": "i1"],
        ["type": "user", "id": "u0", "text": "Earlier prompt"],
    ], sessionID: "lead")
    #expect(!autonomous.fromUser)

    let digestAnswer = ActivityWire.turn(from: [
        ["type": "assistant", "id": "a3", "content": [["type": "text", "text": "Switched to OAuth."]]],
        ["type": "synthetic", "id": "ans", "metadata": ["openchamberLeadAnswer": ["answers": []]]],
        ["type": "idle", "id": "i2"],
    ], sessionID: "lead")
    #expect(digestAnswer.fromUser)
}

@Test func interruptedUserTurnDoesNotLeakIntoNextAutonomousLeadTurn() {
    let leadMeta: [String: Any] = ["openchamber": ["lead": ["at": ms(t0)]]]
    let state = state(after: [
        wire("session.created", ["sessionID": "lead", "title": "Lead", "location": ["directory": "/r/app"], "metadata": leadMeta]),
        wire("session.inbox.enqueued", ["sessionID": "lead", "inboxID": "u1", "item": ["type": "user", "payload": ["text": "Check status"]]]),
        wire("session.inbox.delivered", ["sessionID": "lead", "inboxID": "u1"]),
        wire("session.execution.started", ["sessionID": "lead"]),
        wire("session.execution.interrupted", at: t0.addingTimeInterval(5), ["sessionID": "lead", "reason": "user"]),
        wire("session.execution.started", at: t0.addingTimeInterval(10), ["sessionID": "lead"]),
        wire("session.execution.succeeded", at: t0.addingTimeInterval(20), ["sessionID": "lead"]),
    ])
    #expect(state.activity["lead"]?.fromUser == false)
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .none)
}

@Test func queuedUserInputForLeadAppliesOnlyToItsOwnTurn() {
    let leadMeta: [String: Any] = ["openchamber": ["lead": ["at": ms(t0)]]]
    var state = state(after: [
        wire("session.created", ["sessionID": "lead", "title": "Lead", "location": ["directory": "/r/app"], "metadata": leadMeta]),
        wire("session.execution.started", ["sessionID": "lead"]),
        wire("session.inbox.enqueued", ["sessionID": "lead", "inboxID": "ans1", "item": ["type": "synthetic", "payload": ["metadata": ["openchamberLeadAnswer": ["answers": []]]]]]),
        wire("session.execution.succeeded", at: t0.addingTimeInterval(10), ["sessionID": "lead"]),
    ])
    // Queued while the autonomous turn ran: that turn still ends silently.
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .none)

    // Delivered for the next turn: now the lead's reply is an update.
    for payload in [
        wire("session.inbox.delivered", at: t0.addingTimeInterval(11), ["sessionID": "lead", "inboxID": "ans1"]),
        wire("session.execution.started", at: t0.addingTimeInterval(12), ["sessionID": "lead"]),
        wire("session.execution.succeeded", at: t0.addingTimeInterval(20), ["sessionID": "lead"]),
    ] {
        if let event = ActivityWire.event(from: payload, now: t0) { state.apply(event) }
    }
    #expect(OpenchamberDroplet.endAnnouncement(for: state.sessions["lead"], activity: state.activity["lead"], outcome: .succeeded) == .leadUpdate)
}

@Test @MainActor func ordinarySessionsStillAnnounceDoneAndKeepQuickReplies() {
    let session = SessionInfo(id: "s1", title: "Fix cache", directory: "/r/app")
    var activity = SessionActivity()
    activity.finishedAt = t0
    #expect(OpenchamberDroplet.endAnnouncement(for: session, activity: activity, outcome: .succeeded) == .done)
    #expect(OpenchamberDroplet.endAnnouncement(for: session, activity: activity, outcome: .failed) == .failed)
    #expect(OpenchamberDroplet.endAnnouncement(for: session, activity: activity, outcome: .interrupted) == .none)
}

@Test func aWorkflowWaitsOnYouUntilItRunsAndLeavesWhenItEnds() {
    func run(_ state: String, agents: [String] = []) -> [String: Any] {
        ["type": "openchamber:workflow-run", "properties": ["run": [
            "id": "r1", "name": "Audit routes", "state": state, "parentSessionId": "s1",
            "phases": ["Read", "Check"], "currentPhase": "Check", "agents": agents.map { ["state": $0] },
        ] as [String: Any]]]
    }
    let waiting = state(after: [run("awaiting-approval")])
    #expect(waiting.pendingCount == 1)
    #expect(waiting.waitingSessionIDs == ["s1"])

    let running = state(after: [run("awaiting-approval"), run("running", agents: ["completed", "failed", "running"])])
    #expect(running.pendingCount == 0)
    let live = running.workflows["r1"]
    #expect(live?.phase == 2)
    #expect(live?.agents == 3 && live?.agentsDone == 1 && live?.agentsFailed == 1)

    #expect(state(after: [run("running"), run("completed")]).workflows.isEmpty)
}

@Test func aHeldRequestKeepsItsReasonUntilItIsAnswered() {
    let held: [String: Any] = ["type": "openchamber:routing.permission-held",
                               "properties": ["permissionId": "p1", "sessionId": "s1", "score": 0.9, "kind": "deletes_data"]]
    #expect(state(after: [held]).heldReasons["p1"] == "Held: deletes data")
    var settled = state(after: [held])
    settled.apply(.permissionSettled(sessionID: "s1", requestID: "p1"))
    #expect(settled.heldReasons.isEmpty)
}

@Test func aFailoverNamesWhatItMovedTo() {
    let model = ActivityWire.event(from: ["type": "openchamber:limit-failover", "properties": [
        "kind": "model", "sessionId": "s1", "providerId": "anthropic", "modelId": "opus", "toProviderId": "openai", "toModelId": "gpt",
    ]], now: t0)
    #expect(model == .limitFailover(LimitFailover(sessionID: "s1", providerID: "anthropic", change: .model(from: "opus", toProvider: "openai", to: "gpt"))))
    let account = ActivityWire.event(from: ["type": "openchamber:limit-failover", "properties": [
        "kind": "account", "sessionId": "s1", "providerId": "anthropic", "fromAccount": NSNull(), "toAccount": "Work",
    ]], now: t0)
    #expect(account == .limitFailover(LimitFailover(sessionID: "s1", providerID: "anthropic", change: .account(from: nil, to: "Work"))))
}

@Test func aRereadKeepsTheFolderEachRequestCameWithSoItsCardStillAnswersIt() {
    let machine = "/nodes/f3b16232c208/home/me/app"
    var state = state(after: [
        wire("permission.asked", directory: machine, ["id": "p1", "sessionID": "w1", "action": "bash", "resources": ["ls"]]),
        wire("form.created", directory: machine, ["form": ["id": "f1", "sessionID": "w1", "title": "Which?"]]),
    ])
    // What the card was drawn with.
    let card = state.permissions[0]
    let form = state.forms[0]
    #expect(card.directory == machine)

    // The hub's snapshot names no folder.
    state.apply(ActivityWire.seed(from: [
        "pending": ["w1": [
            "permissions": [["id": "p1", "sessionID": "w1", "action": "bash", "resources": ["ls"]]],
            "forms": [["id": "f1", "sessionID": "w1", "title": "Which?"]],
        ]],
        "serverTime": ms(t0),
    ], now: t0))
    #expect(state.permissions.map(\.directory) == [machine])
    #expect(state.forms.map(\.directory) == [machine])
    #expect(state.permissions.matching(card) == card)
    #expect(state.forms.matching(form) == form)

    // Seeded first, heard after: the event fills the folder in.
    var seededFirst = ActivityState()
    seededFirst.apply(.seeded(busy: [:], permissions: [PendingPermission(id: "p2", sessionID: "w1", action: "bash", resources: [], directory: nil)], forms: []))
    seededFirst.apply(.permissionAsked(PendingPermission(id: "p2", sessionID: "w1", action: "bash", resources: [], directory: machine)))
    #expect(seededFirst.permissions.map(\.directory) == [machine])

    // Same id, another session: not the card's request.
    let other = PendingPermission(id: "p1", sessionID: "elsewhere", action: "bash", resources: ["ls"], directory: machine)
    #expect(state.permissions.matching(other) == nil)
}

@Test func anIncompleteSnapshotOnlyAdds() {
    var state = state(after: [
        wire("session.execution.started", ["sessionID": "s1"]),
        wire("permission.asked", ["id": "p1", "sessionID": "s1", "action": "bash", "resources": []]),
    ])
    // OpenChamber has not finished reading its own sessions back yet.
    state.apply(ActivityWire.seed(from: [
        "sessions": ["s2": ["status": "busy"]],
        "pending": ["s2": ["permissions": [["id": "p2", "sessionID": "s2", "action": "edit", "resources": []]]]],
        "complete": false,
        "serverTime": ms(t0),
    ], now: t0))
    #expect(state.busySessionIDs.sorted() == ["s1", "s2"])
    #expect(state.permissions.map(\.id).sorted() == ["p1", "p2"])

    // The complete one replaces.
    state.apply(ActivityWire.seed(from: [
        "sessions": ["s2": ["status": "busy"]],
        "pending": ["s2": ["permissions": [["id": "p2", "sessionID": "s2", "action": "edit", "resources": []]]]],
        "complete": true,
        "serverTime": ms(t0),
    ], now: t0))
    #expect(state.busySessionIDs == ["s2"])
    #expect(state.permissions.map(\.id) == ["p2"])
}

@Test func aHeldRequestSaysWhyInTheRequestItself() {
    let asked = state(after: [
        wire("permission.asked", ["id": "p1", "sessionID": "s1", "action": "bash", "resources": ["rm -rf build"], "message": "Held by safety net · deletes_data"]),
        wire("permission.asked", ["id": "p2", "sessionID": "s1", "action": "bash", "resources": [], "message": "Held by safety net"]),
        wire("permission.asked", ["id": "p3", "sessionID": "s1", "action": "bash", "resources": [], "message": "Allow this?"]),
    ])
    #expect(asked.heldReasons == ["p1": "Held: deletes data", "p2": "Held for review"])

    var seeded = ActivityState()
    seeded.apply(ActivityWire.seed(from: [
        "pending": ["s1": ["permissions": [["id": "p1", "sessionID": "s1", "action": "bash", "resources": [], "message": "Held by safety net · git_history"]]]],
        "serverTime": ms(t0),
    ], now: t0))
    #expect(seeded.heldReasons == ["p1": "Held: rewrites git history"])
}
