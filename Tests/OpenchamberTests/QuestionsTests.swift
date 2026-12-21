import Foundation
import Testing
@testable import Openchamber

@Test @MainActor func questionButtonsKeepWholeChoicesOnTheIsland() {
    func buttons(_ labels: [String], presenting: Bool = false) -> QuestionButtons {
        let options = labels.map { FormChoice.Option(value: $0, label: $0, recommended: false) }
        let field = FormChoice(key: "target", options: options, custom: true)
        let form = PendingForm(id: "f", sessionID: "s", title: "Run tests?", fields: [field])
        return QuestionButtons(OpenchamberDroplet().answerActions(for: form), presenting: presenting)
    }

    let short = buttons(["Yes", "No"])
    #expect(short.rows.map { $0.map(\.title) } == [["Yes", "No", "More…"]])
    let labels = ["Run tests on this Mac", "Run tests on Devbox", "Skip this time"]
    let long = buttons(labels)
    #expect(long.rows.count > 1)
    #expect(long.rows.flatMap { $0.map(\.title) } == labels + ["More…"])
    #expect(long.height > short.height)
    #expect(buttons(labels, presenting: true).height == short.height)

    for label in [String(repeating: "W", count: 60), "Run tests\nand deploy"] {
        let overflow = buttons(["Run tests", label])
        #expect(overflow.rows.isEmpty)
        #expect(overflow.editor.title == "Answer…")
    }
}

@Test func mixedFormKeepsTypesAndRequiresEveryRequiredAnswer() throws {
    let fields: [[String: Any]] = [
        ["key": "tests", "type": "multiselect", "minItems": 2, "maxItems": 2, "custom": true,
         "options": [["value": "a", "label": "First"], ["value": "b", "label": "Second"]], "required": true],
        ["key": "publish", "type": "boolean", "required": true],
        ["key": "attempts", "type": "integer", "minimum": 1.0, "maximum": 10.0, "required": true],
        ["key": "title", "type": "string"],
    ]
    let form = try #require(ActivityWire.form(from: ["id": "f", "sessionID": "s", "fields": fields], directory: nil))
    try #require(form.fields.count == 4)
    var answers = QuestionAnswers(text: ["title": "  Ready ", "attempts": "3"])
    let tests = form.fields[0]
    answers.toggle(tests.options[0], in: tests)
    answers.toggle(form.fields[1].options[1], in: form.fields[1])
    #expect(!answers.ready(for: form))
    answers.text["tests"] = "extra"
    #expect(answers.ready(for: form))
    let body = answers.formValues(form)
    #expect(body["tests"] as? [String] == ["a", "extra"])
    #expect(body["publish"] as? Bool == false)
    #expect(body["attempts"] as? Int == 3)
    #expect(body["title"] as? String == "Ready")
    for invalid in ["0", "11", "NaN", "1.2"] {
        answers.text["attempts"] = invalid
        #expect(!answers.ready(for: form))
    }
    for unsupported in [["key": "secret", "type": "password"], ["key": "file", "type": "external"]] {
        let other = try #require(ActivityWire.form(from: ["id": "f", "sessionID": "s", "fields": fields + [unsupported]], directory: nil))
        #expect(!other.canAnswer)
    }
}

@Test func editorPreservesDefaultsAndLetsYouChangeThem() throws {
    let fields: [[String: Any]] = [
        ["key": "suite", "type": "string", "options": [["value": "ui", "label": "UI"]], "default": "ui"],
        ["key": "retry", "type": "integer", "default": 3],
        ["key": "report", "type": "boolean"],
        ["key": "branch", "type": "string", "default": "main"],
    ]
    let form = try #require(ActivityWire.form(from: ["id": "f", "sessionID": "s", "fields": fields], directory: nil))
    let values = QuestionAnswers.initial(for: form).formValues(form)
    #expect(values["suite"] as? String == "ui")
    #expect(values["retry"] as? Int == 3)
    #expect(values["report"] as? Bool == false)
    #expect(values["branch"] as? String == "main")

    let code = """
    root = Stack([Choice("tests", ["Unit","UI"], "Tests", true, ["Unit"]), Input("why", "Reason", "", false, "Release")])
    """
    let page = try #require(PendingForm.rendered(["ui": code, "awaitAnswer": true], sessionID: "s", callID: "c"))
    let field = try #require(page.fields.first)
    var answers = QuestionAnswers.initial(for: page)
    answers.toggle(try #require(field.options.last), in: field)
    #expect(answers.values(for: field) == ["Unit", "UI"])
    #expect(answers.text["why"] == "Release")
}

private let page = PendingForm(id: "call", sessionID: "s", title: "Tests", directory: "/repo", source: .page)
private let ui = """
root = Stack([question, tests, Input("why", "Reason"), send])
question = Text("Pick a suite")
tests = Choice("suites", [{label:"Unit", description:"Fast, local"}, "UI"], "Tests", true)
send = Button("Run", "primary", "run")
"""

@Test func renderedPageMatchesTheCallAndSendsOneStructuredAnswer() throws {
    func messages(_ tool: String, _ args: [String: Any]) -> [[String: Any]] {
        [["type": "assistant", "content": [["type": "tool", "id": "call", "name": tool, "state": ["input": ["parameters": args]]]]]]
    }
    let args: [String: Any] = ["ui": ui, "awaitAnswer": true]
    let form = try #require(page.rendered(in: messages("openchamber_render", args)))
    #expect(form.fields.map(\.key) == ["suites", "why", ""])
    #expect(form.fields.first?.options.first?.detail == "Fast, local")
    #expect(form.directory == "/repo")
    var answers = QuestionAnswers(picks: ["suites": ["Unit", "UI"], "": ["Run"]], text: ["why": "release"], note: " now ")
    let body = answers.pageBody(form)
    #expect(body["sessionId"] as? String == "s")
    #expect(body["callId"] as? String == "call")
    let data = try #require(body["data"] as? [String: Any])
    let values = try #require(data["values"] as? [String: Any])
    #expect(values["suites"] as? [String] == ["Unit", "UI"])
    #expect(values["why"] as? String == "release")
    #expect(data["button"] as? String == "Run")
    #expect(data["value"] as? String == "run")
    #expect(data["note"] as? String == "now")
    answers.note = String(repeating: "😀", count: 600)
    let summary = try #require(answers.pageBody(form)["summary"] as? String)
    #expect(summary.utf16.count <= 500 && summary.hasSuffix("…") && !summary.contains("�"))
    #expect(answers.ready(for: form))
    answers.note = String(repeating: "😀", count: 8_000)
    #expect(!answers.ready(for: form))
    answers.note = String(repeating: "\"", count: 8_000)
    #expect(!answers.ready(for: form))
    #expect(page.rendered(in: messages("openchamber_secret", args)) == nil)
    #expect(page.rendered(in: messages("openchamber_render", ["ui": ui, "answerLater": true])) == nil)
    #expect(!page.canAnswer)
    for content in [["html": "<script>bad()</script>"], ["ui": "root = Stack([root])"],
                    ["ui": "root = Stack([Input(\"why\"), Unknown(\"bad\")])"]] {
        var input: [String: Any] = content
        input["awaitAnswer"] = true
        let note = try #require(page.rendered(in: messages("openchamber_render", input)))
        #expect(note.fields.isEmpty)
        #expect(!QuestionAnswers().ready(for: note))
        #expect(QuestionAnswers(note: "Instead…").ready(for: note))
    }
}

@Test func deferredCardInsideExecuteUsesTheNestedCallID() throws {
    let pending = try #require(PendingForm.laterPages([["sessionID": "s", "callID": "child", "status": "open"]]).first)
    #expect(pending.title == "Waiting for your input")
    let ui = """
    root = Stack([card])
    card = Card("Build", [badge, summary, choice])
    badge = Badge("Ready", "success")
    summary = Text("Checks passed.")
    choice = Choice("target", [{label: "Local", description: "This Mac"}, {label: "CI", description: "Remote runner"}], "Where should I run the tests?")
    """
    func call(_ id: String, _ tool: String = "openchamber_render", content: String) -> [String: Any] {
        ["tool": tool, "metadata": ["openchamberCallID": id],
         "input": ["parameters": ["answerLater": true, "title": "Build ready", "ui": content]]]
    }
    let calls = [call("other", content: #"root = Stack([Input("why", "Why?")])"#),
                 call("secret", "openchamber_secret", content: ui), call("child", content: ui)]
    let part: [String: Any] = ["type": "tool", "name": "execute", "id": "parent", "state": ["metadata": ["toolCalls": calls]]]
    let messages: [[String: Any]] = [["type": "assistant", "content": [part]]]
    for id in ["secret", "parent", "unknown"] {
        #expect(PendingForm(id: id, sessionID: "s", title: "", source: .later).rendered(in: messages) == nil)
    }
    #expect(PendingForm(id: "child", sessionID: "s", title: "", source: .page).rendered(in: messages) == nil)
    let form = try #require(pending.rendered(in: messages))
    #expect(form.title == "Where should I run the tests?")
    #expect(form.context == "Build\nReady\nChecks passed.")
    #expect(form.choice?.options.map(\.label) == ["Local", "CI"])
    #expect(form.choice?.options.last?.detail == "Remote runner")
    let body = QuestionAnswers(picks: ["target": ["CI"]]).pageBody(form)
    #expect(body["callId"] as? String == "child")
}

@Test func aLiveRenderRequiresTheRightToolAndSession() throws {
    var state = ActivityState()
    let input: [String: Any] = ["parameters": ["awaitAnswer": true, "ui": ui]]
    for tool in ["openchamber_secret", "openchamber_render"] {
        state.apply(.toolStarted(sessionID: "s", callID: "call", name: tool))
        let data: [String: Any] = ["sessionID": "s", "id": "call", "input": input]
        state.apply(try #require(ActivityWire.event(from: ["type": "session.tool.called", "data": data], now: Date())))
        #expect((state.details(for: page) != nil) == (tool == "openchamber_render"))
    }
    #expect(state.details(for: PendingForm(id: "call", sessionID: "other", title: "Tests", source: .page)) == nil)
    state.apply(.pageWaiting(page))
    state.apply(.pageSettled(sessionID: "s", pageID: "call"))
    #expect(state.current(page) == nil)
}

@Test func laterPagesStayOutOfTheBlockingQueue() throws {
    let event = UIEvent(sseData: """
    {"type":"openchamber:render-later.updated","properties":{"sessionID":"s","pages":[
      {"status":"open","sessionID":"s","callID":"a"},{"status":"answered","sessionID":"s","callID":"b"}]}}
    """)
    guard case let .laterPages(_, pages) = event else { Issue.record("Missing update"); return }
    var state = ActivityState()
    state.laterPages = pages
    #expect(state.blockedSessionIDs.isEmpty)
    #expect(state.waitingSessionIDs == ["s"])
    #expect(state.questions.map(\.id) == ["a"])
    state.apply(.pageSettled(sessionID: "s", pageID: "a"))
    #expect(state.pendingCount == 0)
}

@Test func deferredQuestionsWaitForTheirSessionAcrossServers() {
    var machine = ActivityState(), hub = ActivityState()
    machine.laterPages = PendingForm.laterPages([
        ["status": "open", "sessionID": "ses_0123456789", "callID": "old"],
        ["status": "open", "sessionID": "s", "callID": "one"],
        ["status": "open", "sessionID": "s", "callID": "two"],
    ])
    func merged() -> ActivityState { .merged([machine, hub]) }
    #expect(merged().pendingCount == 0)
    #expect(machine.unknownSessionIDs == ["ses_0123456789", "s"])
    hub.apply(.sessionsListed([SessionInfo(id: "s", title: "Build", directory: "/repo", isArchived: true)]))
    #expect(merged().phase(at: Date()) == .idle)
    hub.apply(.sessionChanged(SessionChange(sessionID: "s", isArchived: false)))
    #expect(merged().waitingSessionIDs == ["s"])
    #expect(merged().questions.map(\.id) == ["one", "two"])
    #expect(merged().questionSource(machine.laterPages[1]) == "Build")
    #expect(merged().questionSource(machine.laterPages[0]) == "Session …456789")
    hub.apply(.sessionChanged(SessionChange(sessionID: "s", isArchived: true)))
    #expect(merged().requests.isEmpty)
    hub.apply(.sessionDeleted("s"))
    #expect(merged().requests.isEmpty)
}

@Test func deferredCardShowsTheQuestionInsteadOfTheIntroduction() throws {
    let input: [String: Any] = ["answerLater": true, "title": "Build settings", "ui": """
    root = Stack([intro, target])
    intro = Callout("The build is ready.")
    target = Choice("target", ["Local", "CI"], "Where should I run the tests?")
    """]
    let form = try #require(PendingForm.rendered(input, sessionID: "s", callID: "c"))
    #expect(form.title == "Where should I run the tests?")
    #expect(form.context == "The build is ready.")

    var unlabeled = input
    unlabeled["ui"] = #"root = Stack([Choice("target", ["Local", "CI"])])"#
    #expect(PendingForm.rendered(unlabeled, sessionID: "s", callID: "c")?.title == "Build settings")

    let text = """
    ```openui-lang
    root = Stack([Callout("Ready."), Card("Run tests?", [Button("Yes"), Button("No")])])
    ```
    """
    #expect(PendingForm.reply(in: text, sessionID: "s", messageID: "m")?.title == "Run tests?")
}

@Test func aWorkflowAskMatchesTheExactRunAndKey() throws {
    let run = try #require(ActivityWire.workflowRun(from: [
        "id": "run", "parentSessionId": "s", "origin": "panel", "name": "Build", "state": "waiting",
        "questions": [["key": "q", "question": "Where?", "choices": ["Mac", "CI"]]],
    ]))
    var state = ActivityState()
    state.apply(.workflowChanged(run))
    let pending = PendingForm(id: "workflow:panel:run:q", sessionID: "s", title: "Where?", source: .page)
    let ask = try #require(state.details(for: pending))
    #expect(ask.workflowID == "run")
    #expect(state.questionSource(ask) == "Build")
    let choice = try #require(ask.choice)
    let answers = QuestionAnswers(picks: ["q": ["CI"]], note: "After lunch")
    #expect(answers.workflowBody(choice) as? [String: String] == ["choice": "CI", "key": "q", "note": "After lunch"])
    #expect(!QuestionAnswers(note: String(repeating: "x", count: 5_001)).ready(for: ask))
    #expect(state.details(for: page) == nil)
}

@Test func standaloneWorkflowQuestionsSurviveTheSessionSnapshot() throws {
    let run = try #require(ActivityWire.workflowRun(from: [
        "id": "r", "name": "Tests", "state": "waiting", "origin": "panel",
        "questions": [["key": "where", "question": "Where?"], ["key": "done", "question": "When?", "answer": ["note": "Now"]]],
    ]))
    var state = ActivityState()
    state.apply(.workflowsListed([run]))
    state.apply(.pagesListed([]))
    #expect(state.questions.map(\.id) == ["workflow:panel:r:where"])
    #expect(state.unknownSessionIDs.isEmpty)
    let ask = try #require(state.question(for: "workflow-run:r"))
    #expect(QuestionAnswers(note: "On the Mac").ready(for: ask))
    state.apply(.pageSettled(sessionID: ask.sessionID, pageID: ask.id))
    state.apply(.pagesListed([]))
    #expect(state.pendingCount == 0)
}

@Test func chatCardsUseTheSameBlockKeyAsOpenChamberAndExpireOnTheNextTurn() throws {
    let text = """
    ```openui-lang
    root = Stack([a, b])
    a = Card("Color 🎨", [Button("Blue", "primary", "Color 🎨"), Button("Red")])
    b = Card("Size", [Button("Small"), Button("Large")])
    ```
    """
    var state = ActivityState()
    state.apply(try #require(ActivityWire.event(from: [
        "type": "session.text.ended", "data": ["sessionID": "s", "text": text, "assistantMessageID": "msg_one"],
    ], now: Date())))
    #expect(state.question(for: "s") == nil)
    state.apply(.executionEnded(sessionID: "s", outcome: .succeeded, at: Date()))
    let form = try #require(state.question(for: "s"))
    #expect(state.waitingSessionIDs == ["s"])
    #expect(state.blockedSessionIDs.isEmpty)
    #expect(form.source == .reply(messageID: "msg_one", block: "k2b7v9"))
    let recovered = ActivityWire.turn(from: [
        ["type": "assistant", "id": "msg_one", "content": [["type": "text", "text": text]]],
    ], sessionID: "s")
    #expect(recovered.replyForm == form)
    let answers = QuestionAnswers(picks: ["Color 🎨": ["Blue"]], text: ["Color 🎨": "Dark"])
    let body = answers.syntheticBody(form)
    #expect(body["id"] as? String == answers.messageID)
    #expect(body["resume"] as? Bool == true)
    let metadata = try #require(body["metadata"] as? [String: [String: Any]])
    let answer = try #require(metadata["openchamberUiBlockAnswer"]?["answer"] as? [String: Any])
    #expect(answer["picks"] as? [[String: String]] == [["button": "Blue", "value": "Color 🎨", "note": "Dark"]])
    #expect(answer["skipped"] as? [String] == ["Size"])
    var other = state
    other.apply(.replySettled(sessionID: "s", replyID: "msg_old:k2b7v9"))
    #expect(other.current(form) == form)
    other.apply(try #require(ActivityWire.event(from: [
        "type": "session.synthetic", "data": ["sessionID": "s", "metadata": metadata],
    ], now: Date())))
    #expect(other.pendingCount == 0)
    #expect(ActivityWire.turn(from: [
        ["type": "synthetic", "metadata": metadata],
        ["type": "assistant", "id": "msg_one", "content": [["type": "text", "text": text]]],
    ], sessionID: "s").replyForm == nil)
    state.apply(.statusChanged(sessionID: "s", busy: true, at: Date()))
    state.apply(.executionEnded(sessionID: "s", outcome: .succeeded, at: Date()))
    #expect(state.current(form) == nil)
}

@Test func aLeadReplyOnlyAnswersTheChosenRevision() throws {
    let metadata: [String: Any] = ["openchamber": ["lead": ["digest": ["questions": [
        ["id": "go", "at": 42, "question": "Ready?", "options": [["label": "Yes", "effect": "Run tests"]]],
        ["id": "when", "at": 43, "title": "When?"],
    ]]]]]
    let form = try #require(ActivityWire.links(from: metadata, sessionID: "s").question)
    let answers = QuestionAnswers(picks: ["go": ["Yes"]], text: ["go": "On CI"])
    #expect(answers.ready(for: form))
    let body = answers.syntheticBody(form)
    let meta = try #require(body["metadata"] as? [String: [String: Any]])
    let entries = try #require(meta["openchamberLeadAnswer"]?["answers"] as? [[String: Any]])
    #expect(entries.count == 1)
    #expect(entries.first?["at"] as? Int == 42)
    #expect(entries.first?["answer"] as? String == "Yes")
    #expect(entries.first?["note"] as? String == "On CI")
}
