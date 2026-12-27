//
//  ActivityState.swift
//  Openchamber
//
//  Everything the droplet shows, as one value, and the pure function that
//  folds OpenChamber's events into it. No networking and no SwiftUI here, so
//  the tests can drive it with plain JSON.
//

import Foundation

/// A session as OpenCode lists it.
struct SessionInfo: Equatable, Sendable {
    let id: String
    var title: String
    var directory: String
    var parentID: String?
    /// The session's model, as OpenCode records it: `anthropic`, `openai`, `opencode`, …
    var providerID: String? = nil
    var modelID: String? = nil
    /// The agent profile the session runs as: `build`, `plan`, or one of your own.
    var agent: String? = nil
    /// How hard the model reasons: `xhigh`, `medium`, `default`, …
    var variant: String? = nil
    /// The project an OpenCode worktree belongs to, from the server's catalog.
    var projectName: String? = nil
    var links = SessionLinks()
    var isArchived = false

    /// The session this one works for: a subagent's, or the one that handed it work.
    var ownerID: String? { parentID ?? links.ownerID }

    /// A lead owns a direction of work across turns; subagents copy its
    /// metadata, so a session with a parent is never one.
    var isLead: Bool { parentID == nil && links.isLead }

    /// How OpenChamber's sidebar names a project: its folder, the project's
    /// for an OpenCode worktree, and `Chat` for one of its chats, whose folder is only an id.
    var project: String { isChat ? "Chat" : projectName ?? folder }

    var folder: String { (directory as NSString).lastPathComponent }

    /// One of OpenChamber's chats rather than a project: it gives each its
    /// own folder, `<chats root>/2026-10-24/session-<uuid>`, wherever the root is.
    var isChat: Bool {
        let folder = directory as NSString
        return folder.lastPathComponent.hasPrefix("session-")
            && (folder.deletingLastPathComponent as NSString).lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }
}

/// What OpenChamber keeps about a session in its metadata.
struct SessionLinks: Equatable, Sendable {
    /// The session that started this one for part of its own work (`ownWork`),
    /// or the session or run a workflow's agent works for. Unlike a subagent,
    /// it runs whether or not its owner does.
    var ownerID: String? = nil
    /// Marked as a lead in OpenChamber's metadata.
    var isLead = false
    /// What a lead asks you, all its open questions as one.
    var question: PendingForm? = nil
}

/// One tool call in the strip of recent calls a session row shows.
enum ToolMark: Equatable, Sendable {
    case running, succeeded, failed
}

struct ToolCall: Equatable, Sendable {
    let id: String
    var name: String
    /// What the call acts on: a file name, a command, a host.
    var target: String?
    var mark: ToolMark
    /// The same in full, for the hover card: the path, every line of the command, the URL.
    var detail: String? = nil
    var page: PendingForm?
}

/// A session's latest turn from its message history, as far back as one page reaches.
struct RecoveredTurn: Equatable, Sendable {
    var promptID: String?
    var prompt: String?
    /// Oldest first.
    var calls: [ToolCall] = []
    var lastText: String?
    var replyForm: PendingForm?
    var fromUser = false
}

struct Retry: Equatable, Sendable {
    var attempt: Int
    var scheduled: Date
    var at: Date
}

/// What one session is doing right now.
struct SessionActivity: Equatable, Sendable {
    var busySince: Date?
    var retry: Retry?
    /// Recent calls, oldest first, capped at ``ActivityState/recentCallLimit``.
    var calls: [ToolCall] = []
    var finishedAt: Date?
    var failedAt: Date?
    var failureMessage: String?
    var endedAt: Date? { failedAt ?? finishedAt }
    /// The assistant's latest finished block of text in this turn.
    var lastText: String?
    var replyForm: PendingForm?
    /// Tool calls in this turn, all of them; `calls` keeps only the last few.
    var steps = 0
    /// The block of text the agent is writing now, as far as it got.
    var liveText: String?
    /// Tokens the context held after the latest step, until a compaction changes it.
    var contextTokens: Int?
    var compacting = false
    /// The user message the turn answers, which the turn's diff is measured from.
    var promptID: String?
    /// What that message asked, when it was heard or looked up.
    var prompt: String?
    /// Messages queued for the session and not delivered yet, by id.
    var queuedPrompts: [String: String] = [:]
    /// User-authored synthetic inbox items waiting for delivery, by id.
    var queuedUserInputs: Set<String> = []
    /// Whether the user started or steered this turn, rather than a child report or wait.
    var fromUser = false
    /// Set when a user input arrived before the turn's start event.
    var pendingUserTurn = false
    /// Whether a lead added or revised a digest question during this turn.
    var askedQuestion = false
    /// The agent's thinking since its latest call or words began, as far as
    /// it got; nil when it has not thought since.
    var reasoning: String?

    var isBusy: Bool { busySince != nil }

    /// A passing rerun supersedes an earlier failure in the same turn.
    var testsFailed: Bool {
        let test = calls.last { call in
            let invocation = Narration(call: call)
            guard invocation.verb == "Running", let command = invocation.object else { return false }
            let words = command.split(separator: " ")
            guard let program = words.first else { return false }
            if ["pytest", "vitest", "jest", "xctest"].contains(program) { return true }
            if ["npm", "pnpm", "yarn", "bun"].contains(program), words.last == "run" {
                return (call.detail ?? call.target ?? "").contains("run test")
            }
            return ["swift", "xcodebuild", "go", "cargo", "npm", "pnpm", "yarn", "bun", "make", "dotnet"].contains(program)
                && ["test", "tests", "vitest", "jest"].contains(words.last ?? "")
        }
        if let test { return test.mark == .failed }
        let error = failureMessage?.lowercased() ?? ""
        return error.contains("tests failed") || error.contains("test failed")
    }

    /// Delivery and reconnect snapshots can reveal a new turn before its start event.
    mutating func clearResult() {
        guard endedAt != nil else { return }
        finishedAt = nil
        failedAt = nil
        failureMessage = nil
        lastText = nil
        replyForm = nil
        promptID = nil
        prompt = nil
        fromUser = false
        askedQuestion = false
        calls = []
        steps = 0
    }

    /// The call the session is in, if it is in one.
    var currentCall: ToolCall? { calls.last(where: { $0.mark == .running }) ?? (isBusy ? calls.last : nil) }

    /// The command or file this turn keeps failing on, and how often: the same
    /// call failing three times or more, and failing still on its latest try.
    var repeatedFailure: (call: Narration, failures: Int)? {
        let finished = calls.filter { $0.mark != .running }
        guard let last = finished.last(where: { $0.mark == .failed }) else { return nil }
        let same = finished.filter { $0.name == last.name && $0.target == last.target }
        let failures = same.filter { $0.mark == .failed }.count
        guard failures >= 3, same.last?.mark == .failed else { return nil }
        return (Narration(call: last), failures)
    }

    /// What the session is doing, in words, while it is busy.
    var narration: Narration? {
        if let running = calls.last(where: { $0.mark == .running }) { return Narration(call: running) }
        guard isBusy else { return nil }
        if compacting { return .compacting }
        return liveText == nil ? .thinking : .writing
    }
}

/// A tool call as a person would say it: "Editing Views.swift", "Running swift test".
struct Narration: Equatable, Sendable {
    let verb: String
    let object: String?

    static let thinking = Narration(verb: "Thinking…", object: nil)
    static let writing = Narration(verb: "Writing…", object: nil)
    static let compacting = Narration(verb: "Compacting context…", object: nil)

    /// "Editing Views.swift", for a line with no room for weights.
    var sentence: String { [verb, object].compactMap { $0 }.joined(separator: " ") }

    /// The verb once the call is over: "Read", "Ran", "Edited".
    var pastVerb: String {
        let past = ["Reading": "Read", "Editing": "Edited", "Writing": "Wrote", "Running": "Ran", "Searching": "Searched",
                    "Listing": "Listed", "Fetching": "Fetched", "Searching the web": "Searched the web",
                    "Delegating": "Delegated", "Planning": "Planned", "Using": "Used"]
        return past[verb] ?? verb
    }

    init(verb: String, object: String?) {
        self.verb = verb
        self.object = object
    }

    init(call: ToolCall) {
        var name = call.name.lowercased()
        // `mcp__opencode__shell` is the `shell` tool of an MCP server.
        if name.hasPrefix("mcp__"), let last = name.components(separatedBy: "__").last, !last.isEmpty { name = last }
        switch name {
        case "read", "view", "cat": self.init(verb: "Reading", object: call.target)
        case "edit", "multiedit", "patch", "apply_patch", "str_replace": self.init(verb: "Editing", object: call.target)
        case "write", "create": self.init(verb: "Writing", object: call.target)
        case "bash", "shell", "exec", "run", "terminal": self.init(verb: "Running", object: (call.detail ?? call.target).flatMap(Self.command))
        case "grep", "glob", "search", "find", "codesearch": self.init(verb: "Searching", object: call.target)
        case "list", "ls": self.init(verb: "Listing", object: call.target)
        case "webfetch", "fetch": self.init(verb: "Fetching", object: call.target)
        case "websearch": self.init(verb: "Searching the web", object: nil)
        case "task", "subagent", "agent": self.init(verb: "Delegating", object: call.target)
        case "todowrite", "todoread", "todo", "plan": self.init(verb: "Planning", object: nil)
        default: self.init(verb: "Using", object: name)
        }
    }

    /// `swift test` out of `cd ~/x && swift test 2>&1 | tail`: the first part
    /// that is not setup or a message, as its program and subcommand, without
    /// flags, redirections, pipes or heredocs. Lines count as parts.
    static func command(_ line: String) -> String? {
        let setup: Set = ["cd", "export", "source", ".", "set", "pushd", "env", "time", "sudo", "echo", "printf",
                          "for", "case", "select", "done", "fi", "esac", "true", "false", ":", "[", "[["]
        // `for i in …; do swift test; done`: the words that open a block are not the command.
        let keywords: Set = ["do", "then", "else", "elif", "if", "while", "until", "!", "{"]
        let parts = line
            .components(separatedBy: CharacterSet(charactersIn: ";\n"))
            .flatMap { $0.components(separatedBy: "&&") }
            .flatMap { $0.components(separatedBy: "||") }
        for part in parts {
            var words: [String] = []
            for token in part.split(separator: " ").map(String.init) {
                if words.isEmpty, token.contains("="), !token.hasPrefix("-") { continue } // FOO=bar cmd
                if words.isEmpty, keywords.contains(token) { continue }
                if token.hasPrefix("-") || token.contains(where: { "|<>&$(`\"'".contains($0) }) { break }
                words.append(words.isEmpty ? (token as NSString).lastPathComponent : token)
                if words.count == 2 { break }
            }
            guard let program = words.first, !setup.contains(program) else { continue }
            return words.joined(separator: " ")
        }
        return nil
    }
}

struct PendingPermission: Equatable, Identifiable, Sendable {
    let id: String
    let sessionID: String
    /// The tool asking, for example `bash` or `edit`.
    var action: String
    /// What it wants to act on, for example the command.
    var resources: [String]
    var directory: String?
    /// Why OpenChamber's safety net left it to you, in words.
    var heldReason: String? = nil
}

struct PendingForm: Equatable, Identifiable, Sendable {
    enum Source: Equatable, Sendable {
        case form, page, later, lead
        case reply(messageID: String, block: String)
    }

    let id: String
    let sessionID: String
    /// What it asks: the first question, not the form's header.
    var title: String
    var directory: String?
    /// Questions after the first, answered in the same form.
    var moreQuestions = 0
    var source: Source = .form
    var fields: [FormChoice] = []
    var context: String?
    var workflowID: String?

    var requestID: String { "\(sessionID):\(id)" }

    /// Only offer a one-click answer when it is the whole decision.
    var choice: FormChoice? {
        guard fields.count == 1, let field = fields.first, !field.multiple, !field.options.isEmpty else { return nil }
        return field
    }
}

/// A request waiting on the user: one per session and id, whatever else changed.
protocol PendingItem {
    var id: String { get }
    var sessionID: String { get }
    var directory: String? { get set }
}

extension PendingPermission: PendingItem {}
extension PendingForm: PendingItem {}

extension Array where Element: PendingItem {
    func matching(_ item: some PendingItem) -> Element? {
        first { $0.id == item.id && $0.sessionID == item.sessionID }
    }

    /// A reread's requests over the ones known: a reread names no folder, so
    /// each keeps the one its event gave. An incomplete one (the server still
    /// settling) only adds.
    func reread(_ fresh: [Element], complete: Bool) -> [Element] {
        let kept = fresh.map { item in
            var item = item
            item.directory = item.directory ?? matching(item)?.directory
            return item
        }
        return complete ? kept : kept + filter { kept.matching($0) == nil }
    }
}

/// A selection follows a particular request, even if the same session has several.
enum PendingRequest: Identifiable, Equatable {
    case permission(PendingPermission)
    case question(PendingForm)
    case workflow(WorkflowRun)

    var id: String {
        switch self {
        case let .permission(item): "permission:\(item.sessionID):\(item.id)"
        case let .question(item): "question:\(item.sessionID):\(item.id)"
        case let .workflow(run): "workflow:\(run.id)"
        }
    }

    var sessionID: String? {
        switch self {
        case let .permission(item): item.sessionID
        case let .question(item): item.sessionID
        case let .workflow(run): run.parentSessionID
        }
    }
}

/// One question in a form, page or lead digest.
struct FormChoice: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let value: String
        /// Without the agent's "(recommended)" marker.
        let label: String
        let recommended: Bool
        var detail: String?
        var buttonValue: String?
    }

    /// The field the answer goes under.
    let key: String
    /// The recommended option first.
    var options: [Option]
    /// Whether the form also takes an answer of the user's own.
    let custom: Bool
    var title = ""
    var multiple = false
    var boolean = false
    var number: Number?
    struct Number: Equatable, Sendable {
        let integer: Bool
        let minimum: Double?
        let maximum: Double?
    }
    var buttons = false
    var required = false
    var minimum = 0
    var maximum: Int?
    var leadRevision: Int?
    var initial: [String] = []
}

enum ExecutionOutcome: String, Equatable, Sendable {
    case succeeded, failed, interrupted
}

/// The facts the reducer understands, already lifted out of the wire format.
enum ActivityEvent: Equatable, Sendable {
    /// `/api/sessions/status`: replaces what is busy, with when each turn
    /// started, and what is pending. Only adds while not `complete`.
    case seeded(busy: [String: Date], permissions: [PendingPermission], forms: [PendingForm], pages: [PendingForm] = [], complete: Bool = true)
    case sessionsListed([SessionInfo])
    case executionStarted(sessionID: String, at: Date)
    /// `error` is OpenCode's, as `ProviderAuthError: token expired`, on a failure.
    case executionEnded(sessionID: String, outcome: ExecutionOutcome, at: Date, error: String? = nil)
    case retryScheduled(sessionID: String, attempt: Int, at: Date, scheduled: Date)
    case toolStarted(sessionID: String, callID: String, name: String)
    case toolCalled(sessionID: String, callID: String, name: String?, target: String?, detail: String? = nil, page: PendingForm? = nil)
    case toolFinished(sessionID: String, callID: String, succeeded: Bool)
    case textEnded(sessionID: String, text: String, messageID: String? = nil)
    case replySettled(sessionID: String, replyID: String)
    case syntheticReceived(sessionID: String, replyID: String?, fromUser: Bool)
    /// A new block of text begins; the deltas that follow are its words.
    case textStarted(sessionID: String)
    case textStreamed(sessionID: String, delta: String)
    /// A step ended, with what the context holds after it.
    case stepEnded(sessionID: String, contextTokens: Int?)
    case compaction(sessionID: String, running: Bool)
    /// The user sent the session a message; it waits until the session takes it.
    case promptQueued(sessionID: String, messageID: String, text: String)
    /// A user-authored synthetic message (e.g. a lead digest answer) waiting in the inbox.
    case userInputQueued(sessionID: String, messageID: String)
    /// The user's message reached the session: the turn it starts is measured
    /// from it. `text` is set when it was looked up rather than heard queued.
    case promptDelivered(sessionID: String, messageID: String, text: String? = nil)
    case reasoningStarted(sessionID: String)
    case reasoningStreamed(sessionID: String, delta: String)
    case reasoningEnded(sessionID: String, text: String)
    case branchChanged(directory: String, branch: String?)
    /// Any other event about the session, reasoning deltas included: proof
    /// it is alive, which is all a stuck check needs. The reducer ignores it.
    case heard(sessionID: String)
    /// `session.created`, `session.renamed`, `session.model.selected` and the
    /// like: whatever changed, nil for what did not.
    case sessionChanged(SessionChange)
    case permissionAsked(PendingPermission)
    case permissionSettled(sessionID: String, requestID: String)
    case formCreated(PendingForm)
    case formSettled(sessionID: String, formID: String)
    /// OpenChamber's `openchamber:page-waiting` and `openchamber:page-settled`.
    case pageWaiting(PendingForm)
    case pageSettled(sessionID: String, pageID: String)
    /// A seed's pages alone, from a machine whose sessions This Mac's hub lists.
    case pagesListed([PendingForm])
    /// OpenChamber's own `openchamber:session-status`, the backstop for a
    /// session whose execution events were missed while disconnected.
    case statusChanged(sessionID: String, busy: Bool, at: Date)
    case sessionDeleted(String)
    /// OpenChamber's `openchamber:routing.permission-held` and
    /// `routing.safety-skipped`: why auto-approval left a request to you.
    case permissionHeld(sessionID: String, requestID: String, reason: String)
    /// OpenChamber's `openchamber:limit-failover`: a session moved to another
    /// account or model when one ran out.
    case limitFailover(LimitFailover)
    /// OpenChamber's `openchamber:workflow-run`: a workflow run as it stands.
    case workflowChanged(WorkflowRun)
    /// `GET /api/openchamber/workflows` on connect: the runs still going.
    case workflowsListed([WorkflowRun])
}

struct LimitFailover: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case account(from: String?, to: String)
        case model(from: String, toProvider: String, to: String)
    }

    let sessionID: String
    let providerID: String
    let change: Change
}

struct WorkflowRun: Equatable, Sendable {
    enum State: String, Sendable {
        case awaitingApproval = "awaiting-approval", running, waiting, completed, failed, stopped, declined
    }

    let id: String
    var parentSessionID: String?
    var name: String
    var state: State
    var phases: [String]
    /// 1-based, nil before the first phase starts.
    var phase: Int?
    var agents = 0
    var agentsDone = 0
    var agentsFailed = 0
    var error: String?
    var resultPreview: String?
    /// The project it was started from, as the server that runs it names it.
    var directory: String? = nil

    var questions: [PendingForm] = []
    var isActive: Bool { state == .awaitingApproval || state == .running || state == .waiting }
}

extension ActivityEvent {
    /// The session the event is about, when it is about one.
    var sessionID: String? {
        switch self {
        case let .executionStarted(id, _), let .executionEnded(id, _, _, _), let .retryScheduled(id, _, _, _),
             let .toolStarted(id, _, _), let .toolCalled(id, _, _, _, _, _), let .toolFinished(id, _, _),
             let .textEnded(id, _, _), let .replySettled(id, _), let .syntheticReceived(id, _, _), let .textStarted(id), let .textStreamed(id, _), let .stepEnded(id, _),
             let .compaction(id, _), let .promptQueued(id, _, _), let .userInputQueued(id, _), let .promptDelivered(id, _, _), let .permissionSettled(id, _),
             let .reasoningStarted(id), let .reasoningStreamed(id, _), let .reasoningEnded(id, _),
             let .formSettled(id, _), let .pageSettled(id, _), let .statusChanged(id, _, _), let .sessionDeleted(id), let .heard(id),
             let .permissionHeld(id, _, _):
            return id
        case let .permissionAsked(permission): return permission.sessionID
        case let .formCreated(form), let .pageWaiting(form): return form.sessionID
        case let .sessionChanged(change): return change.sessionID
        case let .limitFailover(failover): return failover.sessionID
        case .seeded, .sessionsListed, .pagesListed, .branchChanged, .workflowChanged, .workflowsListed: return nil
        }
    }

    /// What This Mac's hub does not bring from its machines (OpenChamber
    /// 2.10): pages, workflow runs, auto-approval's reasons and failovers ride
    /// only on a machine's own stream, so they are all the droplet takes from it.
    var hubLeavesOut: Bool {
        switch self {
        case .pageWaiting, .pageSettled, .pagesListed, .workflowChanged, .workflowsListed, .permissionHeld, .limitFailover: true
        default: false
        }
    }
}

struct SessionChange: Equatable, Sendable {
    let sessionID: String
    var title: String?
    var directory: String?
    var parentID: String?
    var providerID: String?
    var modelID: String?
    var agent: String?
    var variant: String? = nil
    var links: SessionLinks? = nil
    var isArchived: Bool? = nil
}

/// The one thing the notch says, derived from the whole state.
enum ActivityPhase: Equatable, Sendable {
    case idle
    case working(sessions: Int, since: Date)
    case retrying(attempt: Int, scheduled: Date, at: Date)
    case finishing(from: Date, until: Date)
    case waiting(count: Int)
    case failed(sessionID: String)
}

struct ActivityState: Equatable, Sendable {
    var sessions: [String: SessionInfo] = [:]
    var activity: [String: SessionActivity] = [:]
    /// Oldest first: "approve the oldest" acts on `permissions.first`.
    var permissions: [PendingPermission] = []
    var forms: [PendingForm] = []
    /// Waiting pages include secret cards. Only a matching render call can supply fields.
    var pages: [PendingForm] = []
    var laterPages: [PendingForm] = []
    /// The git branch each project is on, by directory.
    var branches: [String: String] = [:]
    /// Each project's name, by id, from `GET /api/project`.
    var projectNames: [String: String] = [:]
    /// Why OpenChamber's auto-approval held a pending request, by request id.
    var heldReasons: [String: String] = [:]
    /// Workflow runs waiting for approval or running, by run id.
    var workflows: [String: WorkflowRun] = [:]

    static let recentCallLimit = 12
    /// OpenChamber's own busy-to-idle cooldown (`SESSION_COOLDOWN_DURATION_MS`).
    static let finishingWindow: TimeInterval = 2
    /// How long a failure keeps the notch before it stands down on its own.
    static let failureTTL: TimeInterval = 10 * 60

    var pendingCount: Int { permissions.count + questions.count + workflowsAwaitingApproval.count }

    var requests: [PendingRequest] {
        permissions.map(PendingRequest.permission)
            + (forms + pages).map(PendingRequest.question)
            + workflowsAwaitingApproval.map(PendingRequest.workflow)
            + otherQuestions.map(PendingRequest.question)
    }

    /// Sessions that cannot go on without you, permissions first, each once.
    var blockedSessionIDs: [String] {
        var seen = Set<String>()
        return (permissions.map(\.sessionID) + forms.map(\.sessionID) + pages.map(\.sessionID)
            + workflowsAwaitingApproval.compactMap(\.parentSessionID)).filter { seen.insert($0).inserted }
    }

    /// Blocked sessions first, then questions that allow work to continue.
    var waitingSessionIDs: [String] {
        var seen = Set<String>()
        return (blockedSessionIDs + otherQuestions.map(\.sessionID)).filter { seen.insert($0).inserted }
    }

    /// What each lead asks. A subagent copies its lead's metadata, so a
    /// session with a parent is never one.
    var leadQuestions: [PendingForm] {
        sessions.values.filter { $0.isLead && !$0.isArchived }.compactMap(\.links.question).sorted { $0.id < $1.id }
    }

    /// A chat card can be answered once the turn finishes. A child reports to its owner.
    private var otherQuestions: [PendingForm] {
        let replies = activity.compactMap { id, turn -> PendingForm? in
            guard turn.finishedAt != nil, sessions[id]?.ownerID == nil, sessions[id]?.isArchived != true else { return nil }
            return turn.replyForm
        }
        return replies.sorted { $0.id < $1.id } + leadQuestions + laterPages
    }

    var questions: [PendingForm] { forms + pages + otherQuestions }

    func question(for id: String) -> PendingForm? {
        questions.first { $0.sessionID == id }
    }

    func questionSource(_ form: PendingForm) -> String {
        if let session = sessions[form.sessionID], session.title != "Untitled session" { return session.title }
        if let id = form.workflowID, let run = workflows[id] { return run.name }
        return "Session …\(form.sessionID.suffix(6))"
    }

    func details(for page: PendingForm) -> PendingForm? {
        if page.id.hasPrefix("workflow:") {
            return workflows.values.lazy.compactMap { $0.questions.matching(page) }.first
        }
        let call = activity[page.sessionID]?.calls.first { $0.id == page.id }
        guard var detail = call?.page, detail.source == page.source else { return nil }
        detail.directory = page.directory
        if detail.title.isEmpty { detail.title = page.title }
        return detail
    }

    func current(_ form: PendingForm) -> PendingForm? {
        questions.first { $0.source == form.source && $0.id == form.id && $0.sessionID == form.sessionID }
    }

    /// What needs you first, then the rest of what is running.
    var liveSessionIDs: [String] {
        let waiting = waitingSessionIDs
        return waiting + busySessionIDs.filter { !waiting.contains($0) }
    }

    var runningSessionIDs: [String] {
        let waiting = Set(waitingSessionIDs)
        return busySessionIDs.filter { !waiting.contains($0) }
    }

    /// Only turns this droplet actually heard finish. Keep their words in memory.
    /// A lead's autonomous wakes stay out of Recent unless they failed.
    var recentSessionIDs: [String] {
        let waiting = Set(waitingSessionIDs)
        return activity.compactMap { id, turn -> (String, Date)? in
            guard !turn.isBusy, let end = turn.endedAt, !waiting.contains(id),
                  let session = sessions[id], !session.isArchived, session.ownerID == nil else { return nil }
            if session.isLead, turn.failedAt == nil, !turn.fromUser { return nil }
            return (id, end)
        }.sorted { ($0.1, $0.0) > ($1.1, $1.0) }.prefix(10).map(\.0)
    }

    func otherSessionIDs(at now: Date, stuck: Set<String>, pinned: String? = nil) -> [String] {
        let waiting = Set(waitingSessionIDs)
        let failed = recentFailures(at: now).filter { !waiting.contains($0) }
        let running = runningSessionIDs
        var priority = failed + running.filter(stuck.contains)
        if let pinned, sessions[pinned]?.isArchived == false, !waiting.contains(pinned), !priority.contains(pinned) {
            priority.append(pinned)
        }
        let placed = Set(priority)
        return priority + running.filter { !placed.contains($0) }
    }

    private func recentFailures(at now: Date) -> [String] {
        activity.compactMap { id, session -> (String, Date)? in
            guard !session.isBusy, let at = session.failedAt, now.timeIntervalSince(at) < Self.failureTTL else { return nil }
            return (id, at)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Every server's state as one, for the notch. Each server keeps its own
    /// state so a seed from one never wipes another's pending requests.
    static func merged(_ states: [ActivityState]) -> ActivityState {
        var result = ActivityState()
        for state in states {
            result.sessions.merge(state.sessions) { current, _ in current }
            result.activity.merge(state.activity) { current, _ in current }
            result.permissions += state.permissions
            result.forms += state.forms
            result.pages += state.pages
            result.laterPages += state.laterPages
            result.branches.merge(state.branches) { current, _ in current }
            result.heldReasons.merge(state.heldReasons) { current, _ in current }
            result.workflows.merge(state.workflows) { current, _ in current }
        }
        // Deferred pages outlive archived and deleted sessions. The hub may supply
        // the session after its machine has supplied the page.
        result.laterPages.removeAll { result.sessions[$0.sessionID]?.isArchived != false }
        return result
    }


    var runningWorkflows: [WorkflowRun] {
        workflows.values.filter { $0.state == .running }.sorted { $0.name < $1.name }
    }

    /// Runs waiting for you to approve them, in name order.
    var workflowsAwaitingApproval: [WorkflowRun] {
        workflows.values.filter { $0.state == .awaitingApproval }.sorted { $0.name < $1.name }
    }

    /// Sessions that are busy now, longest-running first. A subagent is left
    /// out while a session above it is busy, which already counts; a background
    /// one whose parent went idle waiting for it is the only sign of the work.
    var busySessionIDs: [String] {
        activity
            .filter { $0.value.isBusy && !hasBusyAncestor($0.key) }
            .sorted { ($0.value.busySince ?? .distantPast, $0.key) < ($1.value.busySince ?? .distantPast, $1.key) }
            .map(\.key)
    }

    private func hasBusyAncestor(_ id: String) -> Bool {
        var seen: Set<String> = [id]
        var parent = sessions[id]?.parentID
        while let current = parent, seen.insert(current).inserted {
            if activity[current]?.isBusy == true { return true }
            parent = sessions[current]?.parentID
        }
        return false
    }

    /// Ids we have events for but no title yet.
    var unknownSessionIDs: Set<String> {
        let referenced = Set(activity.keys)
            .union(permissions.map(\.sessionID))
            .union(forms.map(\.sessionID))
            .union(pages.map(\.sessionID))
            .union(laterPages.map(\.sessionID))
        return referenced.subtracting(sessions.keys).filter { !$0.hasPrefix("workflow-run:") }
    }

    func phase(at now: Date) -> ActivityPhase {
        if pendingCount > 0 {
            let standalone = workflowsAwaitingApproval.filter { $0.parentSessionID == nil }.count
            return .waiting(count: waitingSessionIDs.count + standalone)
        }

        if let failed = recentFailures(at: now).first { return .failed(sessionID: failed) }

        let busy = busySessionIDs
        if let retry = busy.compactMap({ activity[$0]?.retry }).first(where: { $0.at > now }) {
            return .retrying(attempt: retry.attempt, scheduled: retry.scheduled, at: retry.at)
        }
        if let first = busy.first, let since = activity[first]?.busySince {
            return .working(sessions: busy.count, since: since)
        }

        if let finished = activity.compactMap({ id, turn in sessions[id]?.isLead == true ? nil : turn.finishedAt }).max(),
           now.timeIntervalSince(finished) < Self.finishingWindow {
            return .finishing(from: finished, until: finished.addingTimeInterval(Self.finishingWindow))
        }
        return .idle
    }

    mutating func apply(_ event: ActivityEvent) {
        switch event {
        case let .seeded(busy, permissions, forms, pages, complete):
            for (id, since) in busy { markBusy(id, since: since) }
            for (id, value) in activity where complete && value.isBusy && busy[id] == nil {
                activity[id]?.busySince = nil
                activity[id]?.retry = nil
                activity[id]?.fromUser = false
                activity[id]?.pendingUserTurn = false
                activity[id]?.askedQuestion = false
            }
            self.permissions = self.permissions.reread(permissions, complete: complete)
            self.forms = self.forms.reread(forms, complete: complete)
            self.pages = self.pages.reread(pages, complete: complete)
            restorePanelQuestions()
            let pending = Set(self.permissions.map(\.id))
            heldReasons = heldReasons.filter { pending.contains($0.key) }
            for permission in permissions { heldReasons[permission.id] = permission.heldReason ?? heldReasons[permission.id] }

        case let .permissionHeld(_, requestID, reason):
            heldReasons[requestID] = reason

        case .limitFailover:
            break

        case let .workflowChanged(run):
            // Only runs still going stay; the droplet reads the end from the event.
            workflows[run.id] = run.isActive ? run : nil
            if run.parentSessionID == nil { restorePanelQuestions() }

        case let .workflowsListed(runs):
            workflows = Dictionary(runs.filter(\.isActive).map { ($0.id, $0) }) { _, latest in latest }
            restorePanelQuestions()

        case let .sessionsListed(list):
            for var info in list {
                info.projectName = projectName(of: info.directory)
                sessions[info.id] = info
            }

        case let .executionStarted(id, at):
            var session = activity[id, default: SessionActivity()]
            let wasBusy = session.isBusy
            session.clearResult()
            session.busySince = session.busySince ?? at
            session.retry = nil
            if !wasBusy {
                session.fromUser = session.pendingUserTurn
                session.askedQuestion = false
            } else if session.pendingUserTurn {
                session.fromUser = true
            }
            session.pendingUserTurn = false
            // A new turn: last turn's words no longer describe what it is doing.
            session.lastText = nil
            session.replyForm = nil
            session.liveText = nil
            session.reasoning = nil
            session.compacting = false
            session.steps = 0
            activity[id] = session

        case let .executionEnded(id, outcome, at, error):
            var session = activity[id, default: SessionActivity()]
            if session.pendingUserTurn {
                session.fromUser = true
                session.pendingUserTurn = false
            } else if !session.isBusy, session.endedAt != nil {
                session.fromUser = false
                session.askedQuestion = false
            }
            session.busySince = nil
            session.retry = nil
            session.liveText = nil
            session.reasoning = nil
            session.compacting = false
            for index in session.calls.indices where session.calls[index].mark == .running {
                session.calls[index].mark = outcome == .succeeded ? .succeeded : .failed
            }
            session.finishedAt = outcome == .succeeded ? at : nil
            session.failedAt = outcome == .failed ? at : nil
            session.failureMessage = outcome == .failed ? error ?? "The turn failed." : nil
            if outcome == .interrupted {
                session.fromUser = false
                session.askedQuestion = false
            }
            activity[id] = session

        case let .retryScheduled(id, attempt, at, scheduled):
            var session = activity[id, default: SessionActivity()]
            session.clearResult()
            session.busySince = session.busySince ?? scheduled
            session.retry = Retry(attempt: attempt, scheduled: scheduled, at: at)
            activity[id] = session

        case let .toolStarted(id, callID, name):
            upsertCall(sessionID: id, callID: callID) { $0.name = name }
            activity[id]?.reasoning = nil

        case let .toolCalled(id, callID, name, target, detail, page):
            upsertCall(sessionID: id, callID: callID) { call in
                if let name { call.name = name }
                if call.name == "openchamber_render" { call.page = page }
                if let target { call.target = target }
                if let detail { call.detail = detail }
            }

        case let .toolFinished(id, callID, succeeded):
            guard let index = activity[id]?.calls.firstIndex(where: { $0.id == callID }) else { return }
            activity[id]?.calls[index].mark = succeeded ? .succeeded : .failed

        case let .sessionChanged(change):
            let previousQuestions = Self.leadQuestionKeys(of: sessions[change.sessionID]?.links.question)
            var info = sessions[change.sessionID]
                ?? SessionInfo(id: change.sessionID, title: "Untitled session", directory: change.directory ?? "", parentID: change.parentID)
            if let title = change.title, !title.isEmpty { info.title = title }
            if let directory = change.directory { info.directory = directory }
            if let parentID = change.parentID { info.parentID = parentID }
            if let providerID = change.providerID { info.providerID = providerID }
            if let modelID = change.modelID {
                info.modelID = modelID
                // A new model brings its own variant, or none.
                info.variant = change.variant
            }
            if let agent = change.agent { info.agent = agent }
            if let links = change.links { info.links = links }
            if let isArchived = change.isArchived { info.isArchived = isArchived }
            info.projectName = projectName(of: info.directory)
            // Only a session we know, or one being created, gets a record:
            // a rename of a session we never listed waits for the lookup.
            if sessions[change.sessionID] != nil || change.directory != nil {
                sessions[change.sessionID] = info
                if info.isLead, activity[change.sessionID]?.isBusy == true || activity[change.sessionID]?.pendingUserTurn == true {
                    let currentQuestions = Self.leadQuestionKeys(of: info.links.question)
                    if !currentQuestions.subtracting(previousQuestions).isEmpty {
                        activity[change.sessionID]?.askedQuestion = true
                    }
                }
            }

        case let .textEnded(id, text, messageID):
            activity[id, default: SessionActivity()].lastText = text
            activity[id]?.replyForm = messageID.flatMap { PendingForm.reply(in: text, sessionID: id, messageID: $0) }
            activity[id]?.liveText = nil

        case let .replySettled(id, replyID):
            if activity[id]?.replyForm?.id == replyID { activity[id]?.replyForm = nil }

        case let .syntheticReceived(id, replyID, fromUser):
            if let replyID, activity[id]?.replyForm?.id == replyID { activity[id]?.replyForm = nil }
            if fromUser {
                var session = activity[id, default: SessionActivity()]
                session.clearResult()
                if session.isBusy {
                    session.fromUser = true
                } else {
                    session.pendingUserTurn = true
                }
                activity[id] = session
            }

        case let .textStarted(id):
            activity[id, default: SessionActivity()].liveText = ""
            activity[id]?.reasoning = nil

        case let .textStreamed(id, delta):
            activity[id, default: SessionActivity()].liveText = (activity[id]?.liveText ?? "") + delta

        case let .stepEnded(id, tokens):
            if let tokens { activity[id, default: SessionActivity()].contextTokens = tokens }

        case let .compaction(id, running):
            activity[id, default: SessionActivity()].compacting = running
            // The window holds the summary now; the next step says how much that is.
            if !running { activity[id]?.contextTokens = nil }

        case let .promptQueued(id, messageID, text):
            activity[id, default: SessionActivity()].queuedPrompts[messageID] = text

        case let .userInputQueued(id, messageID):
            activity[id, default: SessionActivity()].queuedUserInputs.insert(messageID)

        case let .promptDelivered(id, messageID, text):
            var session = activity[id, default: SessionActivity()]
            // Delivery has no type. Only a user enqueue or recovered prompt can anchor a diff or undo.
            let queued = session.queuedPrompts.removeValue(forKey: messageID)
            let userSynthetic = session.queuedUserInputs.remove(messageID) != nil
            guard text != nil || queued != nil || userSynthetic else { return }
            if let prompt = text ?? queued {
                if session.promptID != messageID { session.clearResult() }
                session.promptID = messageID
                session.prompt = prompt
            } else {
                session.clearResult()
            }
            if session.isBusy {
                session.fromUser = true
            } else {
                session.pendingUserTurn = true
            }
            activity[id] = session

        case let .reasoningStarted(id):
            activity[id, default: SessionActivity()].reasoning = ""

        case let .reasoningStreamed(id, delta):
            // Only into a thought still open: words that arrive after a call
            // or text began belong to nothing on screen.
            if let reasoning = activity[id]?.reasoning { activity[id]?.reasoning = reasoning + delta }

        case let .reasoningEnded(id, text):
            activity[id, default: SessionActivity()].reasoning = text

        case let .branchChanged(directory, branch):
            branches[directory] = branch

        case .heard:
            break

        case let .permissionAsked(permission):
            heldReasons[permission.id] = permission.heldReason ?? heldReasons[permission.id]
            if let index = permissions.firstIndex(where: { $0.id == permission.id }) {
                permissions[index].directory = permissions[index].directory ?? permission.directory
            } else {
                permissions.append(permission)
            }

        case let .permissionSettled(sessionID, requestID):
            permissions.removeAll { $0.id == requestID && $0.sessionID == sessionID }
            heldReasons[requestID] = nil

        case let .formCreated(form):
            if let index = forms.firstIndex(where: { $0.id == form.id && $0.sessionID == form.sessionID }) {
                forms[index].directory = forms[index].directory ?? form.directory
            } else {
                forms.append(form)
            }

        case let .formSettled(sessionID, formID):
            forms.removeAll { $0.id == formID && $0.sessionID == sessionID }

        case let .pageWaiting(page):
            guard pages.matching(page) == nil else { return }
            pages.append(page)

        case let .pageSettled(sessionID, pageID):
            pages.removeAll { $0.id == pageID && $0.sessionID == sessionID }
            laterPages.removeAll { $0.id == pageID && $0.sessionID == sessionID }
            if sessionID.hasPrefix("workflow-run:") {
                workflows[String(sessionID.dropFirst("workflow-run:".count))]?.questions.removeAll { $0.id == pageID }
            }

        case let .pagesListed(list):
            pages = list
            restorePanelQuestions()

        case let .statusChanged(id, busy, at):
            if busy {
                markBusy(id, since: at)
            } else if activity[id]?.isBusy == true {
                activity[id]?.busySince = nil
                activity[id]?.retry = nil
            }

        case let .sessionDeleted(id):
            sessions[id] = nil
            activity[id] = nil
            permissions.removeAll { $0.sessionID == id }
            forms.removeAll { $0.sessionID == id }
            pages.removeAll { $0.sessionID == id }
            laterPages.removeAll { $0.sessionID == id }
        }
    }

    /// A panel run has no session in the pending snapshot and sends no waiting event on restore.
    private mutating func restorePanelQuestions() {
        pages.removeAll { $0.sessionID.hasPrefix("workflow-run:") }
        for run in workflows.values.sorted(by: { $0.id < $1.id }) where run.parentSessionID == nil {
            pages += run.questions
        }
    }

    /// A turn running since `since`: an earlier start corrects one taken from
    /// when the droplet first saw it, and a later one never moves it on.
    private mutating func markBusy(_ id: String, since: Date) {
        var session = activity[id, default: SessionActivity()]
        let wasBusy = session.isBusy
        session.clearResult()
        if !wasBusy {
            session.fromUser = session.pendingUserTurn
            session.askedQuestion = false
        } else if session.pendingUserTurn {
            session.fromUser = true
        }
        session.pendingUserTurn = false
        let current = session.busySince ?? since
        session.busySince = min(current, since)
        activity[id] = session
    }

    private static func leadQuestionKeys(of form: PendingForm?) -> Set<String> {
        guard let form else { return [] }
        return Set(form.fields.map { "\($0.key)@\($0.leadRevision ?? 0)" })
    }

    /// A project catalog, which names OpenCode's worktrees: the server's, and
    /// through This Mac's hub each machine's too.
    mutating func learnProjects(_ names: [String: String]) {
        projectNames.merge(names) { _, latest in latest }
        for (id, info) in sessions {
            let name = projectName(of: info.directory)
            sessions[id]?.projectName = name
        }
    }

    /// OpenCode keeps a project's worktrees in `<data>/worktree/<project id>/<name>`.
    private func projectName(of directory: String) -> String? {
        projectNames[((directory as NSString).deletingLastPathComponent as NSString).lastPathComponent]
    }

    /// A turn that began before the droplet was listening, as the server's
    /// history has it, under whatever was heard live since.
    mutating func recover(_ turn: RecoveredTurn, sessionID id: String) {
        var session = activity[id, default: SessionActivity()]
        if let prompt = session.promptID, turn.promptID != prompt { return }
        let heard = Set(session.calls.map(\.id))
        let earlier = turn.calls.filter { !heard.contains($0.id) }
        session.calls = Array((earlier + session.calls).suffix(Self.recentCallLimit))
        session.steps += earlier.count
        if session.lastText == nil, session.liveText == nil {
            session.lastText = turn.lastText
            session.replyForm = turn.replyForm
        }
        if session.prompt == nil, let prompt = turn.prompt {
            session.promptID = turn.promptID
            session.prompt = prompt
        }
        if turn.fromUser { session.fromUser = true }
        activity[id] = session
    }

    private mutating func upsertCall(sessionID: String, callID: String, _ update: (inout ToolCall) -> Void) {
        var session = activity[sessionID, default: SessionActivity()]
        if let index = session.calls.firstIndex(where: { $0.id == callID }) {
            update(&session.calls[index])
        } else {
            var call = ToolCall(id: callID, name: "tool", target: nil, mark: .running)
            update(&call)
            session.calls.append(call)
            session.steps += 1
            if session.calls.count > Self.recentCallLimit {
                session.calls.removeFirst(session.calls.count - Self.recentCallLimit)
            }
        }
        activity[sessionID] = session
    }
}

// MARK: - Wire format

/// Lifts OpenChamber's JSON into ``ActivityEvent``s. Anything it does not
/// recognise is dropped, so a newer OpenCode adding events costs nothing.
enum ActivityWire {
    /// One `payload` from a global WebSocket `event` frame.
    static func event(from payload: [String: Any], now: Date) -> ActivityEvent? {
        guard let type = payload["type"] as? String else { return nil }

        // OpenChamber's synthetic events carry `properties`, not `data`.
        if type == "openchamber:session-status" {
            guard let properties = payload["properties"] as? [String: Any],
                  let id = properties["sessionID"] as? String,
                  let status = properties["status"] as? String else { return nil }
            let busy = status == "busy" || status == "retry"
            let at = date(fromMilliseconds: properties["timestamp"]) ?? now
            // A busy status carries its turn's start once OpenChamber knows it.
            return .statusChanged(sessionID: id, busy: busy, at: busy ? date(fromMilliseconds: properties["turnStartedAt"]) ?? at : at)
        }
        if type == "openchamber:page-waiting" {
            let properties = payload["properties"] as? [String: Any]
            let page = properties?["page"] as? [String: Any] ?? [:]
            return self.page(id: page["id"], sessionID: properties?["sessionID"], title: page["title"],
                             directory: properties?["directory"] as? String).map(ActivityEvent.pageWaiting)
        }
        if type == "openchamber:page-settled" {
            guard let properties = payload["properties"] as? [String: Any],
                  let sessionID = properties["sessionID"] as? String, let pageID = properties["pageID"] as? String else { return nil }
            return .pageSettled(sessionID: sessionID, pageID: pageID)
        }
        if type == "openchamber:routing.permission-held" || type == "openchamber:routing.safety-skipped" {
            guard let properties = payload["properties"] as? [String: Any],
                  let sessionID = properties["sessionId"] as? String, let requestID = properties["permissionId"] as? String else { return nil }
            let reason = type.hasSuffix("safety-skipped") ? "Auto-approval could not check it" : heldReason(properties["kind"] as? String)
            return .permissionHeld(sessionID: sessionID, requestID: requestID, reason: reason)
        }
        if type == "openchamber:limit-failover" {
            guard let properties = payload["properties"] as? [String: Any],
                  let sessionID = properties["sessionId"] as? String, let providerID = properties["providerId"] as? String else { return nil }
            let change: LimitFailover.Change
            if properties["kind"] as? String == "model" {
                guard let from = properties["modelId"] as? String, let toProvider = properties["toProviderId"] as? String,
                      let to = properties["toModelId"] as? String else { return nil }
                change = .model(from: from, toProvider: toProvider, to: to)
            } else {
                guard let to = properties["toAccount"] as? String else { return nil }
                change = .account(from: properties["fromAccount"] as? String, to: to)
            }
            return .limitFailover(LimitFailover(sessionID: sessionID, providerID: providerID, change: change))
        }
        if type == "openchamber:session-metadata" || type == "openchamber:session-archived" {
            guard let properties = payload["properties"] as? [String: Any], let id = properties["sessionID"] as? String else { return nil }
            return .sessionChanged(SessionChange(
                sessionID: id,
                links: properties["metadata"].map { links(from: $0, sessionID: id) },
                isArchived: properties["archivedAt"].map { $0 is NSNumber }
            ))
        }
        if type == "openchamber:workflow-run" {
            guard let run = (payload["properties"] as? [String: Any])?["run"] as? [String: Any] else { return nil }
            return workflowRun(from: run).map(ActivityEvent.workflowChanged)
        }

        guard let data = payload["data"] as? [String: Any] else { return nil }
        let at = date(fromMilliseconds: payload["created"]) ?? now
        let directory = (payload["location"] as? [String: Any])?["directory"] as? String
        let sessionID = data["sessionID"] as? String

        switch type {
        case "session.execution.started":
            return sessionID.map { .executionStarted(sessionID: $0, at: at) }
        case "session.execution.succeeded":
            return sessionID.map { .executionEnded(sessionID: $0, outcome: .succeeded, at: at) }
        case "session.execution.failed":
            let error = data["error"] as? [String: Any]
            let text = [error?["type"] as? String, error?["message"] as? String]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: ": ")
            return sessionID.map { .executionEnded(sessionID: $0, outcome: .failed, at: at, error: text.isEmpty ? nil : text) }
        case "session.execution.interrupted":
            // OpenCode shutting down is not the session's doing.
            guard data["reason"] as? String != "shutdown" else { return nil }
            return sessionID.map { .executionEnded(sessionID: $0, outcome: .interrupted, at: at) }
        case "session.retry.scheduled":
            guard let sessionID, let retryAt = date(fromMilliseconds: data["at"]) else { return nil }
            return .retryScheduled(sessionID: sessionID, attempt: data["attempt"] as? Int ?? 1, at: retryAt, scheduled: at)
        case "session.tool.input.started":
            guard let sessionID, let callID = data["id"] as? String, let name = data["name"] as? String else { return nil }
            return .toolStarted(sessionID: sessionID, callID: callID, name: name)
        case "session.tool.called":
            guard let sessionID, let callID = data["id"] as? String else { return nil }
            let input = data["input"] as? [String: Any] ?? [:]
            return .toolCalled(sessionID: sessionID, callID: callID, name: data["name"] as? String, target: target(of: input),
                               detail: detail(of: input), page: PendingForm.rendered(input, sessionID: sessionID, callID: callID))
        case "session.archived", "session.unarchived":
            return sessionID.map { .sessionChanged(SessionChange(sessionID: $0, isArchived: type == "session.archived")) }
        case "session.created", "session.renamed", "session.agent.selected", "session.model.selected", "session.metadata.updated":
            guard let sessionID else { return nil }
            let model = data["model"] as? [String: Any]
            return .sessionChanged(SessionChange(
                sessionID: sessionID,
                title: data["title"] as? String,
                directory: type == "session.created" ? ((data["location"] as? [String: Any])?["directory"] as? String ?? directory) : nil,
                parentID: data["parentID"] as? String,
                providerID: model?["providerID"] as? String,
                modelID: model?["id"] as? String,
                agent: data["agent"] as? String,
                variant: model?["variant"] as? String,
                links: data["metadata"].map { links(from: $0, sessionID: sessionID) }
            ))
        case "session.text.ended":
            guard let sessionID, let text = (data["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return .textEnded(sessionID: sessionID, text: text, messageID: data["assistantMessageID"] as? String)
        case "session.text.started":
            return sessionID.map(ActivityEvent.textStarted)
        case "session.text.delta":
            guard let sessionID, let delta = data["delta"] as? String else { return nil }
            return .textStreamed(sessionID: sessionID, delta: delta)
        case "session.step.ended":
            return sessionID.map { .stepEnded(sessionID: $0, contextTokens: contextTokens(of: data["tokens"])) }
        case "session.compaction.started", "session.compaction.ended", "session.compaction.failed":
            return sessionID.map { .compaction(sessionID: $0, running: type == "session.compaction.started") }
        case "session.synthetic":
            guard let sessionID else { return nil }
            let reply = replyID(in: data)
            let fromUser = isUserSynthetic(data["metadata"])
            if reply != nil || fromUser { return .syntheticReceived(sessionID: sessionID, replyID: reply, fromUser: fromUser) }
            return .heard(sessionID: sessionID)
        case "session.inbox.enqueued":
            guard let sessionID, let messageID = data["inboxID"] as? String, let item = data["item"] as? [String: Any] else {
                return sessionID.map(ActivityEvent.heard)
            }
            let payload = item["payload"] as? [String: Any]
            if item["type"] as? String == "user" {
                return .promptQueued(sessionID: sessionID, messageID: messageID, text: payload?["text"] as? String ?? "")
            }
            if item["type"] as? String == "synthetic", isUserSynthetic(payload?["metadata"]) {
                return .userInputQueued(sessionID: sessionID, messageID: messageID)
            }
            return .heard(sessionID: sessionID)
        case "session.inbox.delivered":
            guard let sessionID, let messageID = data["inboxID"] as? String else { return nil }
            return .promptDelivered(sessionID: sessionID, messageID: messageID)
        case "session.reasoning.started":
            return sessionID.map(ActivityEvent.reasoningStarted)
        case "session.reasoning.delta":
            guard let sessionID, let delta = data["delta"] as? String else { return nil }
            return .reasoningStreamed(sessionID: sessionID, delta: delta)
        case "session.reasoning.ended":
            guard let sessionID else { return nil }
            return .reasoningEnded(sessionID: sessionID, text: (data["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        case "vcs.branch.updated":
            return directory.map { .branchChanged(directory: $0, branch: data["branch"] as? String) }
        case "session.tool.success", "session.tool.failed":
            guard let sessionID, let callID = data["id"] as? String else { return nil }
            return .toolFinished(sessionID: sessionID, callID: callID, succeeded: type == "session.tool.success")
        case "permission.asked":
            return permission(from: data, directory: directory).map(ActivityEvent.permissionAsked)
        case "permission.replied":
            guard let sessionID, let requestID = data["requestID"] as? String ?? data["id"] as? String else { return nil }
            return .permissionSettled(sessionID: sessionID, requestID: requestID)
        case "form.created":
            return (data["form"] as? [String: Any]).flatMap { form(from: $0, directory: directory) }.map(ActivityEvent.formCreated)
        case "form.replied", "form.cancelled":
            guard let sessionID, let formID = data["id"] as? String ?? data["formID"] as? String else { return nil }
            return .formSettled(sessionID: sessionID, formID: formID)
        case "session.deleted":
            return sessionID.map(ActivityEvent.sessionDeleted)
        default:
            return sessionID.map(ActivityEvent.heard)
        }
    }

    /// `GET /api/sessions/status`.
    static func seed(from body: [String: Any], now: Date) -> ActivityEvent {
        let statuses = body["sessions"] as? [String: [String: Any]] ?? [:]
        let serverTime = date(fromMilliseconds: body["serverTime"]) ?? now
        var busy: [String: Date] = [:]
        for (id, value) in statuses where ["busy", "retry"].contains(value["status"] as? String) {
            // A turn that started before the droplet connected keeps its real start.
            busy[id] = date(fromMilliseconds: value["turnStartedAt"]) ?? serverTime
        }
        var permissions: [PendingPermission] = []
        var forms: [PendingForm] = []
        var pages: [PendingForm] = []
        for (_, entry) in body["pending"] as? [String: [String: Any]] ?? [:] {
            for item in entry["permissions"] as? [[String: Any]] ?? [] {
                if let permission = permission(from: item, directory: nil) { permissions.append(permission) }
            }
            for item in entry["forms"] as? [[String: Any]] ?? [] {
                if let form = form(from: item, directory: nil) { forms.append(form) }
            }
            for item in entry["pages"] as? [[String: Any]] ?? [] {
                if let page = page(id: item["id"], sessionID: item["sessionID"], title: item["title"], directory: nil) { pages.append(page) }
            }
        }
        return .seeded(busy: busy, permissions: permissions, forms: forms, pages: pages, complete: body["complete"] as? Bool ?? true)
    }

    /// OpenChamber 2.10's safety net says why it held a request in the
    /// request itself, as `Held by safety net · deletes_data`.
    static func safetyHold(_ message: String?) -> String? {
        guard let match = message?.wholeMatch(of: /Held by safety net(?: · ([a-z_]+))?/) else { return nil }
        return heldReason(match.1.map(String.init))
    }

    /// What OpenChamber's safety check found in a request it held
    /// (`SAFETY_KINDS` in its routing defaults), in words.
    static func heldReason(_ kind: String?) -> String {
        switch kind {
        case "read_only": "Held for review: reads only"
        case "writes_project": "Held: writes to the project"
        case "git_history": "Held: rewrites git history"
        case "deletes_data": "Held: deletes data"
        case "system_change": "Held: changes the system"
        case "external_side_effect": "Held: acts outside this Mac"
        case "data_exfiltration": "Held: could send data out"
        default: "Held for review"
        }
    }

    /// One run from `openchamber:workflow-run` or `GET /api/openchamber/workflows`.
    static func workflowRun(from run: [String: Any]) -> WorkflowRun? {
        guard let id = run["id"] as? String, let name = run["name"] as? String,
              let state = (run["state"] as? String).flatMap(WorkflowRun.State.init) else { return nil }
        let phases = run["phases"] as? [String] ?? []
        let agents = (run["agents"] as? [[String: Any]] ?? []).compactMap { $0["state"] as? String }
        return WorkflowRun(
            id: id,
            parentSessionID: run["parentSessionId"] as? String,
            name: name,
            state: state,
            phases: phases,
            phase: (run["currentPhase"] as? String).flatMap { phases.firstIndex(of: $0) }.map { $0 + 1 },
            agents: agents.count,
            agentsDone: agents.filter { $0 == "completed" }.count,
            agentsFailed: agents.filter { $0 == "failed" }.count,
            error: run["error"] as? String,
            resultPreview: run["resultPreview"] as? String,
            directory: (run["directory"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            questions: PendingForm.workflowQuestions(run, id: id)
        )
    }

    static func page(id: Any?, sessionID: Any?, title: Any?, directory: String?, source: PendingForm.Source = .page) -> PendingForm? {
        guard let id = id as? String, let sessionID = sessionID as? String else { return nil }
        let title = (title as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Waiting for your input"
        return PendingForm(id: id, sessionID: sessionID, title: title, directory: directory, source: source)
    }

    /// One session record from `GET /api/session` or `GET /api/session/:id`.
    static func session(from record: [String: Any]) -> SessionInfo? {
        guard let id = record["id"] as? String else { return nil }
        let directory = (record["location"] as? [String: Any])?["directory"] as? String
            ?? record["directory"] as? String
            ?? ""
        let title = (record["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled session"
        let model = record["model"] as? [String: Any]
        return SessionInfo(
            id: id,
            title: title,
            directory: directory,
            parentID: record["parentID"] as? String,
            providerID: model?["providerID"] as? String,
            modelID: model?["id"] as? String,
            agent: record["agent"] as? String,
            variant: model?["variant"] as? String,
            links: links(from: record["metadata"], sessionID: id),
            isArchived: (record["time"] as? [String: Any])?["archived"] is NSNumber
        )
    }

    /// The `openchamber` part of a session's metadata.
    static func links(from metadata: Any?, sessionID: String) -> SessionLinks {
        let openchamber = (metadata as? [String: Any])?["openchamber"] as? [String: Any]
        let isOwned = ["operator-child", "workflow-agent"].contains(openchamber?["kind"] as? String)

        let lead = openchamber?["lead"] as? [String: Any]
        let answered = lead?["answered"] as? [String] ?? []
        var keys: [String] = []
        var fields: [FormChoice] = []
        for question in (lead?["digest"] as? [String: Any])?["questions"] as? [[String: Any]] ?? [] {
            guard let id = question["id"] as? String, let at = question["at"] as? Int, !answered.contains("\(id)@\(at)"),
                  let text = [question["question"], question["title"]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) else { continue }
            keys.append("\(id)@\(at)")
            let options = (question["options"] as? [[String: Any]] ?? []).compactMap { option -> FormChoice.Option? in
                guard let label = option["label"] as? String else { return nil }
                return .init(value: label, label: label, recommended: label == question["recommended"] as? String,
                             detail: option["effect"] as? String)
            }
            fields.append(FormChoice(key: id, options: options, custom: true, title: text, required: false, leadRevision: at))
        }
        return SessionLinks(
            ownerID: isOwned ? openchamber?["parentID"] as? String : nil,
            isLead: lead != nil,
            // Named after its questions, so another one is a new card.
            question: fields.first.map {
                PendingForm(id: "\(sessionID):\(keys.joined(separator: ","))", sessionID: sessionID, title: $0.title,
                            moreQuestions: fields.count - 1, source: .lead, fields: fields)
            }
        )
    }

    /// Synthetic inputs that come from the user rather than a child report,
    /// wait or workflow, matching OpenChamber's own `USER_SYNTHETIC_*` list.
    static func isUserSynthetic(_ metadata: Any?) -> Bool {
        guard let metadata = metadata as? [String: Any] else { return false }
        if metadata["openchamberLeadAnswer"] != nil
            || metadata["openchamberUiBlockAnswer"] != nil
            || metadata["openchamberContext"] != nil {
            return true
        }
        guard let source = metadata["source"] as? String else { return false }
        return ["openchamber-page-answer", "openchamber-lead-handover"].contains(source)
    }

    private static func replyID(in message: [String: Any]) -> String? {
        guard let metadata = message["metadata"] as? [String: Any],
              let answer = metadata["openchamberUiBlockAnswer"] as? [String: Any],
              let messageID = answer["messageId"] as? String, let block = answer["block"] as? String else { return nil }
        return "\(messageID):\(block)"
    }

    /// `GET /api/session/:id/message?order=desc`, newest first: the latest
    /// turn back to the user message it answers, or as far as the page goes.
    static func turn(from messages: [[String: Any]], sessionID: String) -> RecoveredTurn {
        var turn = RecoveredTurn()
        var calls: [ToolCall] = []
        var answered = Set<String>()
        var began = false
        walk: for message in messages {
            switch message["type"] as? String {
            case "user":
                turn.promptID = message["id"] as? String
                turn.prompt = message["text"] as? String
                turn.fromUser = true
                break walk
            case "synthetic":
                if let id = replyID(in: message) { answered.insert(id) }
                if isUserSynthetic(message["metadata"]) { turn.fromUser = true }
                continue
            case "assistant":
                began = true
                for part in (message["content"] as? [[String: Any]] ?? []).reversed() {
                    if part["type"] as? String == "text", turn.lastText == nil,
                       let text = (part["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        turn.lastText = text
                        if let messageID = message["id"] as? String,
                           let reply = PendingForm.reply(in: text, sessionID: sessionID, messageID: messageID), !answered.contains(reply.id) {
                            turn.replyForm = reply
                        }
                    }
                    guard part["type"] as? String == "tool", let id = part["id"] as? String else { continue }
                    let state = part["state"] as? [String: Any] ?? [:]
                    let input = state["input"] as? [String: Any] ?? [:]
                    let mark: ToolMark = switch state["status"] as? String {
                    case "completed": .succeeded
                    case "error": .failed
                    default: .running
                    }
                    calls.append(ToolCall(id: id, name: part["name"] as? String ?? "tool", target: target(of: input), mark: mark, detail: detail(of: input)))
                }
            default:
                // An `idle` ends a turn: past the latest turn's own messages, the one before it.
                if began { break walk }
            }
        }
        turn.calls = calls.reversed()
        return turn
    }

    /// `GET /api/project`: each project's id and the name of its folder.
    static func projectNames(from projects: [[String: Any]]) -> [String: String] {
        var names: [String: String] = [:]
        for project in projects {
            // `global` and other folderless projects are `/`.
            guard let id = project["id"] as? String, let canonical = project["canonical"] as? String, canonical != "/" else { continue }
            names[id] = (canonical as NSString).lastPathComponent
        }
        return names
    }

    /// What the context holds after a step: the server's `total` for the last
    /// round trip when it sends one, else the sum of the parts, which is how
    /// OpenChamber reads it.
    static func contextTokens(of value: Any?) -> Int? {
        guard let tokens = value as? [String: Any] else { return nil }
        if let total = (tokens["total"] as? NSNumber)?.intValue, total > 0 { return total }
        let cache = tokens["cache"] as? [String: Any] ?? [:]
        let sum = [tokens["input"], tokens["output"], tokens["reasoning"], cache["read"], cache["write"]]
            .compactMap { ($0 as? NSNumber)?.intValue }
            .reduce(0, +)
        return sum > 0 ? sum : nil
    }

    static func permission(from data: [String: Any], directory: String?) -> PendingPermission? {
        guard let id = data["id"] as? String, let sessionID = data["sessionID"] as? String else { return nil }
        return PendingPermission(
            id: id,
            sessionID: sessionID,
            action: data["action"] as? String ?? "permission",
            resources: data["resources"] as? [String] ?? [],
            directory: directory,
            heldReason: safetyHold(data["message"] as? String)
        )
    }

    static func form(from data: [String: Any], directory: String?) -> PendingForm? {
        guard let id = data["id"] as? String, let sessionID = data["sessionID"] as? String else { return nil }
        // A v2 form's title is a header such as "Questions"; the ask is its
        // first field's description, else that field's title, which is how
        // OpenChamber's own notifications read it.
        let fields = data["fields"] as? [[String: Any]] ?? []
        let ask = [fields.first?["description"], fields.first?["title"], data["title"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let choices = fields.compactMap(choice)
        let supported = choices.count == fields.count && Set(choices.map(\.key)).count == fields.count
        return PendingForm(id: id, sessionID: sessionID, title: ask ?? "A question", directory: directory,
                           moreQuestions: max(0, fields.count - 1), fields: supported ? choices : [])
    }

    static func choice(_ field: [String: Any]) -> FormChoice? {
        guard let type = field["type"] as? String, ["string", "multiselect", "boolean", "number", "integer"].contains(type),
              field["hidden"] as? Bool != true, field["when"] == nil || (field["when"] as? [Any])?.isEmpty == true,
              let key = field["key"] as? String, !key.isEmpty else { return nil }
        let title = [field["description"], field["title"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? key
        let required = field["required"] as? Bool ?? false
        if type == "number" || type == "integer" {
            let value = (field["default"] as? Int).map(String.init) ?? (field["default"] as? NSNumber)?.stringValue
            return FormChoice(key: key, options: [], custom: true, title: title,
                              number: .init(integer: type == "integer", minimum: field["minimum"] as? Double,
                                            maximum: field["maximum"] as? Double), required: required, initial: [value].compactMap { $0 })
        }
        if type == "boolean" {
            return FormChoice(key: key, options: [.init(value: "true", label: "Yes", recommended: false),
                                                  .init(value: "false", label: "No", recommended: false)],
                              custom: false, title: title, boolean: true, required: required,
                              initial: [field["default"] as? Bool == true ? "true" : "false"])
        }
        // OpenChamber's own marker: the agent writes it into the label.
        let marker = /\s*\(recommended\)\s*/.ignoresCase()
        let options = (field["options"] as? [[String: Any]] ?? []).compactMap { option -> FormChoice.Option? in
            guard let value = option["value"] as? String else { return nil }
            let label = option["label"] as? String ?? value
            return FormChoice.Option(
                value: value,
                label: label.replacing(marker, with: " ").trimmingCharacters(in: .whitespaces),
                recommended: label.contains(marker), detail: option["description"] as? String
            )
        }
        guard type == "string" || !options.isEmpty, Set(options.map(\.value)).count == options.count else { return nil }
        return FormChoice(key: key, options: options.filter(\.recommended) + options.filter { !$0.recommended },
                          custom: options.isEmpty || field["custom"] as? Bool == true, title: title,
                          multiple: type == "multiselect", required: required,
                          minimum: field["minItems"] as? Int ?? 0, maximum: field["maxItems"] as? Int,
                          initial: FormChoice.initialValues(field["default"]))
    }

    /// The part of a tool's input worth a glance: a file name, a command, a host.
    static func target(of input: [String: Any]) -> String? {
        if let path = input["filePath"] as? String ?? input["path"] as? String {
            return (path as NSString).lastPathComponent
        }
        // A command's first line: a heredoc's body is not something to read in a notch.
        if let command = input["command"] as? String {
            return command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? command
        }
        if let url = input["url"] as? String { return URL(string: url)?.host ?? url }
        if let pattern = input["pattern"] as? String ?? input["query"] as? String { return pattern }
        return input["description"] as? String
    }

    /// The target in full where the glance cuts it: the whole path, every
    /// line of the command, the URL. Capped: a heredoc can be a whole file.
    static func detail(of input: [String: Any]) -> String? {
        let full = input["filePath"] as? String ?? input["path"] as? String ?? input["command"] as? String ?? input["url"] as? String
        return full.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000)) }
    }

    /// OpenCode stamps events in epoch milliseconds; seconds are accepted too
    /// so a unit change upstream shows up as a wrong time, not a 1970 one.
    static func date(fromMilliseconds value: Any?) -> Date? {
        let number: Double
        switch value {
        case let value as Double: number = value
        case let value as Int: number = Double(value)
        case let value as NSNumber: number = value.doubleValue
        case let value as String:
            if let parsed = ISO8601DateFormatter().date(from: value) { return parsed }
            guard let parsed = Double(value) else { return nil }
            number = parsed
        default: return nil
        }
        return Date(timeIntervalSince1970: number > 1e11 ? number / 1000 : number)
    }
}
