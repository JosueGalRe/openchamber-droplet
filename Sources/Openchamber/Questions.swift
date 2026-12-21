import Foundation

extension FormChoice {
    static func initialValues(_ value: Any?) -> [String] {
        if let value = value as? String { return [value] }
        return value as? [String] ?? []
    }
}

extension PendingForm {
    static func workflowQuestions(_ run: [String: Any], id: String) -> [PendingForm] {
        let panel = run["origin"] as? String == "panel"
        guard let session = run["parentSessionId"] as? String ?? (panel ? "workflow-run:\(id)" : nil) else { return [] }
        let prefix = panel ? "workflow:panel:" : "workflow:"
        return (run["questions"] as? [[String: Any]] ?? []).compactMap { question in
            guard question["answer"] == nil, let key = question["key"] as? String,
                  let title = question["question"] as? String else { return nil }
            let options = (question["choices"] as? [String] ?? []).map {
                FormChoice.Option(value: $0, label: $0, recommended: false)
            }
            return PendingForm(id: "\(prefix)\(id):\(key)", sessionID: session, title: title,
                               directory: run["directory"] as? String, source: .page,
                               fields: [FormChoice(key: key, options: options, custom: false, title: title, required: false)],
                               workflowID: id)
        }
    }

    static func rendered(_ input: [String: Any], sessionID: String, callID: String) -> PendingForm? {
        let args = input["parameters"] as? [String: Any] ?? input
        let later = args["answerLater"] as? Bool == true
        guard later || args["awaitAnswer"] as? Bool == true, args["share"] == nil,
              args["html"] is String || args["ui"] is String else { return nil }
        var page = PendingForm(id: callID, sessionID: sessionID, title: args["title"] as? String ?? "",
                               source: later ? .later : .page)
        if let ui = args["ui"] as? String, page.readQuestions(ui) { return page }
        // HTML and richer layouts also accept a note by itself. Never run page scripts in Droppy.
        page.context = "Open in OpenChamber to see the full page, or send a note here."
        return page
    }

    /// Waiting events name only the session and call. A secret or a workflow
    /// question can look identical, so never infer a render page from its title.
    func rendered(in messages: [[String: Any]]) -> PendingForm? {
        for message in messages where message["type"] as? String == "assistant" {
            for part in message["content"] as? [[String: Any]] ?? [] {
                guard let input = renderInput(in: part) else { continue }
                guard var page = Self.rendered(input, sessionID: sessionID, callID: id), page.source == source else { return nil }
                if page.title.isEmpty { page.title = title }
                page.directory = directory
                return page
            }
        }
        return nil
    }

    private func renderInput(in part: [String: Any]) -> [String: Any]? {
        guard part["type"] as? String == "tool", let state = part["state"] as? [String: Any] else { return nil }
        switch part["name"] as? String {
        case "openchamber_render" where part["id"] as? String == id:
            return state["input"] as? [String: Any]
        case "execute":
            // Code Mode gives each nested page its own ID, distinct from the script's.
            let metadata = state["metadata"] as? [String: Any]
            let calls = metadata?["toolCalls"] as? [[String: Any]]
            let call = calls?.first {
                $0["tool"] as? String == "openchamber_render"
                    && ($0["metadata"] as? [String: Any])?["openchamberCallID"] as? String == id
            }
            return call?["input"] as? [String: Any]
        default:
            return nil
        }
    }

    static func laterPages(_ rows: [[String: Any]]) -> [PendingForm] {
        rows.compactMap { row in
            guard row["status"] as? String == "open" else { return nil }
            return ActivityWire.page(id: row["callID"], sessionID: row["sessionID"], title: row["title"], directory: nil, source: .later)
        }
    }

    static func reply(in text: String, sessionID: String, messageID: String) -> PendingForm? {
        guard text.contains("```openui-lang") else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for match in normalized.matches(of: /(?m)^```openui-lang[ \t]*\n([\s\S]*?)\n```[ \t]*$/) {
            // Streamdown passes the final newline to uiBlockKey, which hashes JS UTF-16 units.
            let code = String(match.1) + "\n"
            let hash = code.utf16.reduce(UInt32(0x811c9dc5)) { ($0 ^ UInt32($1)) &* 0x01000193 }
            let block = String(hash, radix: 36)
            var reply = PendingForm(id: "\(messageID):\(block)", sessionID: sessionID, title: "Answer",
                                    source: .reply(messageID: messageID, block: block))
            if reply.readQuestions(code) { return reply }
        }
        return nil
    }

    /// Decode the question subset of OpenUI as data. Follow references from root,
    /// rejecting cycles, missing nodes and unknown controls instead of sending a partial form.
    private mutating func readQuestions(_ code: String) -> Bool {
        guard code.utf8.count <= 200_000 else { return false }
        var nodes: [String: String] = [:]
        for line in code.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /\s*(\w+)\s*=\s*(\w+\s*\(.*\))\s*;?\s*/),
                  nodes.count < 128, nodes[String(match.1)] == nil else { return false }
            nodes[String(match.1)] = String(match.2)
        }
        var pending = [("root", "")]
        var questions: [FormChoice] = []
        var notes: [String] = []
        var titles = Set<String>()
        let inline: Bool
        if case .reply = source { inline = true } else { inline = false }
        var visited = 0
        while let (name, card) = pending.popLast() {
            visited += 1
            guard visited <= 128, let expression = name.contains("(") ? name : nodes.removeValue(forKey: name),
                  let match = expression.wholeMatch(of: /(\w+)\s*\((.*)\)/) else { return false }
            let kind = String(match.1), body = String(match.2)
            if ["Stack", "Row", "Card"].contains(kind) {
                guard let list = body.wholeMatch(of: #/\s*(?:("(?:[^"\\]|\\.)*")\s*,\s*)?\[(.*)\]\s*/#) else { return false }
                var group = card
                if kind == "Card" {
                    guard let raw = list.1, let title = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else { return false }
                    guard !inline || titles.insert(title).inserted else { return false }
                    group = title
                    notes.append(title)
                }
                // Children may be references or inline calls with commas of their own.
                var children = list.2[...]
                var depth = 0
                var quoted = false, escaped = false
                var items: [String] = []
                for i in list.2.indices {
                    let char = list.2[i]
                    if escaped { escaped = false; continue }
                    if quoted && char == "\\" { escaped = true; continue }
                    if char == "\"" { quoted.toggle(); continue }
                    if quoted { continue }
                    if char == "(" { depth += 1 }
                    if char == ")" { depth -= 1 }
                    if depth < 0 || depth > 16 { return false }
                    if char == ",", depth == 0 {
                        items.append(children[..<i].trimmingCharacters(in: .whitespaces))
                        children = children[children.index(after: i)...]
                    }
                }
                guard !quoted, depth == 0 else { return false }
                items.append(children.trimmingCharacters(in: .whitespaces))
                for item in items.reversed() where !item.isEmpty { pending.append((item, group)) }
                continue
            }
            guard let args = try? JSONSerialization.jsonObject(with: Data("[\(body)]".utf8), options: .json5Allowed) as? [Any],
                  let first = args.first as? String, !first.isEmpty else { return false }
            func string(_ index: Int) -> String? { args.indices.contains(index) ? args[index] as? String : nil }
            switch kind {
            case "Text", "Callout", "Badge":
                notes.append(first)
            case "Input":
                questions.append(FormChoice(key: first, options: [], custom: true, title: string(1) ?? first,
                                            initial: FormChoice.initialValues(string(4))))
            case "Choice":
                guard args.count > 1, let list = args[1] as? [Any], !list.isEmpty else { return false }
                var options: [FormChoice.Option] = []
                for item in list {
                    let object = item as? [String: Any]
                    guard let label = item as? String ?? object?["label"] as? String, !label.isEmpty else { return false }
                    options.append(.init(value: label, label: label, recommended: label.localizedCaseInsensitiveContains("(recommended)"),
                                         detail: object?["description"] as? String))
                }
                questions.append(FormChoice(key: first, options: options, custom: false, title: string(2) ?? first,
                                            multiple: args.count > 3 && args[3] as? Bool == true,
                                            initial: args.count > 4 ? FormChoice.initialValues(args[4]) : []))
            case "Button":
                let key = inline ? (card.isEmpty ? string(2) ?? "" : card) : ""
                if !questions.contains(where: { $0.buttons && $0.key == key }) {
                    questions.append(FormChoice(key: key, options: [], custom: inline, title: card.isEmpty ? (title.isEmpty ? "Choose an action" : title) : card,
                                                buttons: true, required: false))
                }
                guard let index = questions.firstIndex(where: { $0.buttons && $0.key == key }) else { return false }
                questions[index].options.append(.init(value: first, label: first, recommended: string(1) == "primary", buttonValue: string(2)))
            default:
                return false
            }
        }
        guard nodes.isEmpty, !questions.isEmpty, Set(questions.map(\.key)).count == questions.count,
              questions.allSatisfy({ Set($0.options.map(\.value)).count == $0.options.count }) else { return false }
        let extra = notes.filter { note in !questions.contains { $0.title == note } }
        let first = questions[0]
        if first.buttons && !notes.contains(first.title) {
            title = extra.first ?? first.title
        } else if !first.buttons && first.title == first.key {
            title = extra.first ?? (inline || title.isEmpty ? first.key : title)
            if extra.isEmpty { questions[0].title = title }
        } else {
            title = first.title
        }
        fields = questions
        moreQuestions = questions.count - 1
        if !extra.isEmpty { context = extra.joined(separator: "\n") }
        return true
    }
}

struct QuestionAnswers: Equatable, Sendable {
    var picks: [String: [String]] = [:]
    var text: [String: String] = [:]
    var notes: [String: String] = [:]
    var note = ""
    // Keep the same input id on retry. OpenChamber reads its timestamp from the first 12 hex digits.
    let messageID: String = {
        let stamp = (UInt64(Date().timeIntervalSince1970 * 1000) << 12 | 1) & 0xffff_ffff_ffff
        return String(format: "msg_%012llx", stamp) + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(14)
    }()

    static func initial(for form: PendingForm) -> Self {
        var answers = Self()
        for field in form.fields where !field.initial.isEmpty {
            let options = Set(field.options.map(\.value))
            answers.picks[field.key] = field.initial.filter(options.contains)
            if field.custom {
                answers.text[field.key] = field.initial.first { !options.contains($0) }
            }
        }
        return answers
    }

    mutating func toggle(_ option: FormChoice.Option, in field: FormChoice) {
        var values = picks[field.key] ?? []
        if values.contains(option.value) {
            values.removeAll { $0 == option.value }
        } else if field.multiple {
            guard values.count < (field.maximum ?? Int.max) else { return }
            values.append(option.value)
        } else {
            values = [option.value]
            if field.leadRevision == nil && !field.buttons { text[field.key] = nil }
        }
        picks[field.key] = values
    }

    func values(for field: FormChoice) -> [String] {
        let selected = picks[field.key] ?? []
        guard field.custom, let extra = text[field.key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !extra.isEmpty, !selected.contains(extra) else { return selected }
        return field.multiple ? selected + [extra] : [extra]
    }

    func ready(for form: PendingForm) -> Bool {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var answered = form.isPage && !note.isEmpty || !fieldNotes.isEmpty
        for field in form.fields {
            let values = values(for: field)
            let count = values.count
            if count == 0 && !field.required { continue }
            guard count >= max(1, field.minimum), count <= (field.maximum ?? Int.max) else { return false }
            if let number = field.number {
                guard let value = Double(values[0]), value.isFinite, !number.integer || Int(values[0]) != nil,
                      value >= (number.minimum ?? -.infinity), value <= (number.maximum ?? .infinity) else { return false }
            }
            answered = true
        }
        return answered && !tooLong(for: form)
    }

    func tooLong(for form: PendingForm) -> Bool {
        guard form.isPage else { return false }
        if form.workflowID != nil { return note.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 5_000 }
        // The render endpoint measures JSON.stringify(data).length, including escapes.
        guard let data = try? JSONSerialization.data(withJSONObject: pageData(form), options: .withoutEscapingSlashes) else { return true }
        return data.count > 16_000 && String(decoding: data, as: UTF8.self).utf16.count > 16_000
    }

    func formValues(_ form: PendingForm) -> [String: Any] {
        var result: [String: Any] = [:]
        for field in form.fields where !field.buttons {
            let values = values(for: field)
            guard let first = values.first else { continue }
            if field.multiple { result[field.key] = values }
            else if field.boolean { result[field.key] = first == "true" }
            else if let number = field.number {
                if number.integer { result[field.key] = Int(first) }
                else { result[field.key] = Double(first) }
            }
            else { result[field.key] = first }
        }
        return result
    }

    private var fieldNotes: [String: String] {
        notes.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
    }

    func workflowBody(_ field: FormChoice) -> [String: Any] {
        var body: [String: Any] = ["key": field.key, "note": note.trimmingCharacters(in: .whitespacesAndNewlines)]
        body["choice"] = picks[field.key]?.first
        return body
    }

    private func pageData(_ form: PendingForm) -> [String: Any] {
        var data: [String: Any] = ["values": formValues(form)]
        if !fieldNotes.isEmpty { data["notes"] = fieldNotes }
        if let buttons = form.fields.first(where: \.buttons), let choice = picks[buttons.key]?.first {
            data["button"] = choice
            data["value"] = buttons.options.first { $0.value == choice }?.buttonValue
        }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { data["note"] = note }
        return data
    }

    func pageBody(_ form: PendingForm) -> [String: Any] {
        let data = pageData(form)
        var lines: [String] = []
        for field in form.fields {
            if let note = fieldNotes[field.key] { lines.append("\(field.title) · Note: \(note)") }
            let values = values(for: field)
            guard let first = values.first else { continue }
            if field.buttons {
                lines.append([first, data["value"] as? String].compactMap { $0 }.joined(separator: " · "))
            } else {
                lines.append("\(field.title): \(values.joined(separator: ", "))")
            }
        }
        if let note = data["note"] as? String { lines.append(note) }
        let summary = lines.joined(separator: "\n")
        var short = summary
        if summary.utf16.count > 500 {
            let units = summary.utf16.prefix(499)
            short = String(decoding: units.dropLast(units.last.map(UTF16.isLeadSurrogate) == true ? 1 : 0), as: UTF16.self) + "…"
        }
        return ["sessionId": form.sessionID, "callId": form.id, "data": data, "summary": short]
    }

    func syntheticBody(_ form: PendingForm) -> [String: Any] {
        var lines: [String] = []
        var answers: [[String: Any]] = []
        var skipped: [String] = []
        for field in form.fields {
            let picked = picks[field.key]?.first
            let note = text[field.key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let note = fieldNotes[field.key] { lines.append("- \(field.title) · Note: \(note)") }
            guard picked != nil || !note.isEmpty else {
                if field.buttons { skipped.append(field.key) }
                continue
            }
            var entry: [String: Any] = [:]
            if let at = field.leadRevision {
                entry = ["id": field.key, "at": at, "question": field.title]
                entry["answer"] = picked
            } else if field.buttons {
                if !field.key.isEmpty { entry["value"] = field.key }
                entry["button"] = picked
            }
            if !entry.isEmpty || field.buttons {
                if !note.isEmpty { entry["note"] = note }
                answers.append(entry)
            }
            let value = (picks[field.key] ?? []).joined(separator: ", ")
            lines.append("- \(field.title): \([value, note].filter { !$0.isEmpty }.joined(separator: " · "))")
        }
        let metadata: [String: Any]
        if case let .reply(messageID, block) = form.source {
            var answer: [String: Any] = ["values": formValues(form), "picks": answers, "skipped": skipped]
            if !fieldNotes.isEmpty { answer["notes"] = fieldNotes }
            metadata = ["openchamberUiBlockAnswer": ["messageId": messageID, "block": block, "answer": answer]]
            lines.insert("The user answered the UI block in your previous reply:", at: 0)
            if !skipped.isEmpty { lines.append("They sent it without a choice for: \(skipped.joined(separator: ", ")).") }
        } else {
            metadata = ["openchamberLeadAnswer": ["answers": answers, "suggestions": []]]
            lines.insert("The user replied to your digest. Answers to your questions:", at: 0)
        }
        return ["id": messageID, "resume": true, "metadata": metadata, "text": lines.joined(separator: "\n")]
    }
}

extension PendingForm {
    var isPage: Bool { source == .page || source == .later }
    var canAnswer: Bool { !fields.isEmpty || (isPage && context != nil) }
    func acceptsNote(for field: FormChoice) -> Bool {
        source != .form && source != .lead && workflowID == nil && !field.buttons && !field.multiple && !field.options.isEmpty
    }
}
