//
//  Views.swift
//  Openchamber
//
//  Every surface's SwiftUI. Layout follows Droppy's widget rules: no card
//  around the widget, one root padding of `context.contentInsets`, a 12pt
//  header row, leading text and trailing monospaced numbers.
//

import DroppyKit
import SwiftUI
import UniformTypeIdentifiers

enum Formatting {
    /// `4:12`, `1:04:12`.
    static func elapsed(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    /// `12m`, `1h 12m`, `3d 4h`.
    static func countdown(to date: Date?, from now: Date) -> String {
        guard let date else { return "" }
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        if minutes >= 1440 { return "\(minutes / 1440)d \(minutes % 1440 / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    /// Who is doing the work: `Opus 5.5 xhigh · Build · devbox`. The model's id
    /// stands in when the server's catalog has no name for it, and the
    /// provider's name until the session's model is known.
    static func runner(of session: SessionInfo?, model name: String? = nil, server: String?, showsAgent: Bool = true) -> String {
        let base = name ?? session?.modelID.map { ($0 as NSString).lastPathComponent }
            ?? ProviderStyle.displayName(session?.providerID ?? "")
        let model = [base, session?.variant.flatMap { $0 == "default" ? nil : $0 }].compactMap { $0 }.joined(separator: " ")
        let agent = showsAgent ? session?.agent.map { $0.prefix(1).uppercased() + $0.dropFirst() } : nil
        return [model, agent, server].compactMap { $0 }.joined(separator: " · ")
    }

    /// `↳ Port NVR Administration 2b.2`: the session this one works for,
    /// where a main session shows its project.
    static func parent(of session: SessionInfo?, in state: ActivityState) -> String? {
        session?.ownerID.map { "↳ " + (state.sessions[$0]?.title ?? "Subagent") }
    }

    /// `5-hour limit`, `Weekly · all models`, `Weekly · Fable`.
    /// What a run waiting for approval would do: `3 phases: Read, Fix, Check`.
    static func workflowPlan(_ run: WorkflowRun) -> String {
        guard !run.phases.isEmpty else { return "Waits for your approval" }
        return "\(run.phases.count == 1 ? "1 phase" : "\(run.phases.count) phases"): \(run.phases.joined(separator: ", "))"
    }

    /// How far a run's agents got: `Phase 2 of 3 · 5 of 12 agents`.
    static func workflowTally(_ run: WorkflowRun) -> String {
        var parts: [String] = []
        if let phase = run.phase, !run.phases.isEmpty { parts.append("Phase \(phase) of \(run.phases.count)") }
        if run.agents > 0 {
            parts.append("\(run.agentsDone) of \(run.agents) agents" + (run.agentsFailed > 0 ? ", \(run.agentsFailed) failed" : ""))
        }
        return parts.isEmpty ? "Starting" : parts.joined(separator: " · ")
    }

    static func windowLabel(_ window: QuotaWindow, in provider: ProviderQuota) -> String {
        let base: String
        switch window.name.lowercased() {
        case "5h": base = "5-hour limit"
        case "7d", "weekly", "week": base = "Weekly"
        case "1d", "24h", "daily", "day": base = "Daily"
        case "30d", "monthly", "month": base = "Monthly"
        case "extra_usage": base = "Extra usage"
        default:
            let words = window.name.replacingOccurrences(of: "_", with: " ")
            base = words.prefix(1).uppercased() + words.dropFirst()
        }
        if let model = window.model { return "\(base) · \(model)" }
        let perModel = provider.windows.contains { $0.model != nil && $0.name == window.name }
        return perModel ? "\(base) · all models" : base
    }

    /// `Resets in 4 hr 21 min` within a day, the date after that.
    static func resetText(_ date: Date?, now: Date) -> String {
        guard let date else { return "" }
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "Resetting" }
        guard seconds >= 86_400 else {
            let minutes = Int(seconds / 60)
            return minutes >= 60 ? "Resets in \(minutes / 60) hr \(minutes % 60) min" : "Resets in \(minutes) min"
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// `Runs out in 2h 10m` within a day, `Runs out Thu` after that.
    static func runsOut(_ date: Date, now: Date) -> String {
        guard date.timeIntervalSince(now) >= 60 else { return "Ran out" }
        guard date.timeIntervalSince(now) >= 86_400 else { return "Runs out in \(countdown(to: date, from: now))" }
        return "Runs out \(date.formatted(.dateTime.weekday(.abbreviated)))"
    }

    /// `1h 42m`, `42m`: time spent, where `elapsed` is time on a clock.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    /// `a.swift, b.swift and c.swift`.
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// A message's first sentence, its markdown dropped, short enough for one
    /// row; nil for nothing to say.
    static func headline(from text: String?, limit: Int = 70) -> String? {
        guard let text else { return nil }
        let plain = String(inlineMarkdown(text).characters)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'")))
        guard !plain.isEmpty else { return nil }
        let line = plain.split(whereSeparator: \.isNewline).first.map(String.init) ?? plain
        let sentence = line.range(of: #"[.!?](\s|$)"#, options: .regularExpression).map { String(line[..<$0.lowerBound]) } ?? line
        // It follows the title in a row: "Fix the test — switched to UTC". An
        // acronym keeps its capitals.
        let first = sentence.dropFirst().first?.isLowercase == true ? sentence.prefix(1).lowercased() + sentence.dropFirst() : sentence
        return first.count > limit ? String(first.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : first
    }

    /// A path inside the session's project without the project's folder, and
    /// `~` for the home folder; anything else as it is.
    static func shortPath(_ text: String, in directory: String?) -> String {
        if let directory, !directory.isEmpty, text.hasPrefix(directory + "/") { return String(text.dropFirst(directory.count + 1)) }
        let home = NSHomeDirectory()
        return text.hasPrefix(home + "/") ? "~" + text.dropFirst(home.count) : text
    }

    /// `870k`, `1M`, `1.5M`: a token count at a glance.
    static func tokens(_ count: Int) -> String {
        let thousands = Int((Double(count) / 1_000).rounded())
        if thousands < 1_000 { return count < 1_000 ? "\(count)" : "\(thousands)k" }
        let millions = (Double(count) / 100_000).rounded() / 10
        return millions == millions.rounded() ? "\(Int(millions))M" : "\(millions)M"
    }

    /// The end of text still being written, where the new words are.
    static func tail(_ text: String, limit: Int = 160) -> String {
        guard text.count > limit else { return text }
        let end = text.suffix(limit)
        return "…" + (end.firstIndex(of: " ").map { end[end.index(after: $0)...] } ?? end)
    }

    /// An agent's words with their inline markdown drawn: `code` in mono,
    /// **bold**, a link as its text. Nothing in the notch follows a link.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        guard var attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        for range in attributed.runs.filter({ $0.link != nil }).map(\.range) { attributed[range].link = nil }
        return attributed
    }

    /// What a permission asks to do, as a verb: `run`, `edit`, `fetch`.
    static func permissionVerb(_ action: String) -> String {
        switch action {
        case "bash", "shell": return "run"
        case "webfetch": return "fetch"
        default: return action.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func usageColor(_ percent: Double?) -> Color {
        switch percent ?? 0 {
        case 95...: return .red
        case 80...: return .orange
        default: return AdaptiveColors.notchSurfacePrimaryText
        }
    }
}

// MARK: - Live activity

struct CompactGlyph: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let size: CGFloat

    var body: some View {
        // The agent's own mascot while it works or waits, as Agents shows it;
        // the cube for everything else, whose ring tells retry, done and failed.
        let kind = { (provider: String?) in provider.flatMap(AgentMascot.Kind.init(provider:)) }
        let (mascot, mood): (AgentMascot.Kind?, AgentMascot.Mood) = switch droplet.phase {
        case .working: (kind(droplet.leadProvider), .working)
        case .waiting: (kind(droplet.leadProvider), .still)
        case .finishing: (kind(droplet.lastFinishedProvider), .done)
        case let .failed(id): (kind(droplet.state.sessions[id]?.providerID), .failed)
        case .idle, .retrying: (nil, .still)
        }
        Group {
            if let mascot {
                AgentMascot(kind: mascot, size: size, isAnimating: droplet.seat.isPresented, mood: mood)
            } else {
                ChamberGlyph(motion: droplet.glyphMotion, size: size, isAnimating: droplet.seat.isPresented)
            }
        }
        .overlay {
            // A session let run: a yellow ring that empties as its time runs out.
            if let run = droplet.autoRuns.values.min(by: { $0.until < $1.until }) {
                AutoRunRing(until: run.until).padding(-3)
            }
        }
        .id("\(mascot?.rawValue ?? "cube").\(mood)")
        .transition(DroppyTransition.compactContent)
    }
}

/// What is left of a session's run without asking, as a ring.
struct AutoRunRing: View {
    let until: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let left = max(0, min(1, until.timeIntervalSince(timeline.date) / OpenchamberDroplet.autoRunLength))
            Circle()
                .trim(from: 0, to: left == 0 ? 1 : left)
                .stroke(left == 0 ? Color.orange : Color.yellow, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityHidden(true)
    }
}

/// `auto 11:32`: a session let run, and for how much longer. A click ends it.
struct AutoRunBadge: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let run: OpenchamberDroplet.AutoRun

    var body: some View {
        Button { droplet.endAutoRun(run) } label: {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let left = run.until.timeIntervalSince(timeline.date)
                Text(verbatim: left > 0 ? "auto \(Formatting.elapsed(left))" : "Restore pending")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.yellow)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(run.until > Date() ? "Approving everything until then. Click to ask again." : "Auto-approval may still be on. Click to retry.")
    }
}

struct CompactLabel: View {
    @ObservedObject var droplet: OpenchamberDroplet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let (symbol, text, color) = label(at: timeline.date)
            // The wing gives the label 48 points: dots and a time fit while the
            // turn is under ten minutes and two run. Past that the dots give way
            // to a count (working, they are all white and say only how many),
            // then the time to the dots. The count's size is explicit:
            // ViewThatFits measures text unscaled.
            ViewThatFits(in: .horizontal) {
                row(symbol: symbol, text: text, dots: dots)
                if let dots {
                    if !text.isEmpty {
                        row(symbol: symbol, text: "\(dots.count)\u{2009}·\u{2009}\(text)", dots: nil, size: DroppyLiveActivityMetrics.labelFontSize - 2)
                    }
                    row(symbol: symbol, text: "", dots: dots)
                }
            }
            .foregroundStyle(color)
            .lineLimit(1)
            .id(kind)
            .transition(DroppyTransition.compactContent)
        }
    }

    private func row(symbol: String?, text: String, dots: [Bool]?, size: CGFloat = DroppyLiveActivityMetrics.labelFontSize) -> some View {
        HStack(spacing: 3) {
            if let dots {
                // One per session, orange for one that waits on you: who needs
                // you reads without a number.
                HStack(spacing: 3) {
                    ForEach(dots.indices, id: \.self) { index in
                        Circle()
                            .fill(dots[index] ? Color.orange : AdaptiveColors.notchSurfacePrimaryText)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.trailing, 2)
            }
            if let symbol {
                // A lone symbol (the green check) stands in for a word, so it is drawn larger.
                Image(systemName: symbol).font(.system(size: DroppyLiveActivityMetrics.labelFontSize + (text.isEmpty ? 3 : -2), weight: .semibold))
            }
            Text(verbatim: text)
                .font(.system(size: size, weight: .medium, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.75)
        }
    }

    /// Changes only when the label means something else, so the swap
    /// transition plays on "working" to "waiting", not on every second.
    private var kind: String {
        switch droplet.phase {
        case .idle: return "idle"
        case .working: return "working"
        case .retrying: return "retrying"
        case .finishing: return "finishing"
        case .waiting: return "waiting"
        case .failed: return "failed"
        }
    }

    /// Dots while two to four sessions work or wait, else the count says it.
    private var dots: [Bool]? {
        switch droplet.phase {
        case .working, .waiting: return droplet.sessionDots
        default: return nil
        }
    }

    /// The wing is 70pt at rest, so every label fits in about eight characters.
    private func label(at now: Date) -> (symbol: String?, text: String, color: Color) {
        let primary = AdaptiveColors.notchSurfacePrimaryText
        switch droplet.phase {
        case .idle: return (nil, "", primary)
        case let .working(sessions, since):
            let elapsed = Formatting.elapsed(now.timeIntervalSince(since))
            return (nil, sessions > 1 && dots == nil ? "\(sessions)\u{2009}·\u{2009}\(elapsed)" : elapsed, primary)
        case let .retrying(_, _, at): return ("arrow.clockwise", Formatting.elapsed(at.timeIntervalSince(now)), primary)
        case .finishing: return ("checkmark.circle.fill", "", .green)
        case let .waiting(count): return ("hand.raised.fill", dots == nil ? "\(count)" : "", .orange)
        case .failed: return ("exclamationmark.triangle.fill", "failed", .red)
        }
    }
}

// MARK: - Widget

extension ShelfWidgetContext {
    /// Droppy marks every widget in a shared row compact, however wide its
    /// share of the row is; a share as wide as a solo widget gets the full layout.
    var isNarrow: Bool { isCompact && availableSize.width < 360 }
}

/// The one widget: a Sessions page and a Usage page. The header says how
/// things stand; the switch at its end changes the page.
struct OpenchamberWidget: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    @State private var showingRecent = false

    var body: some View {
        if let question = droplet.draft?.question {
            QuestionEditor(droplet: droplet, form: question, context: context)
                .id(question.requestID)
                .transition(DroppyTransition.element)
        } else if let draft = droplet.draft {
            QuickPrompt(droplet: droplet, draft: draft, context: context)
                .transition(DroppyTransition.element)
        } else {
            pages
        }
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(status: status, wrap: context.notchWrap) {
                if droplet.presenting {
                    // A mode that is on takes the accent.
                    Button { droplet.setPresenting(false) } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, tone: .accent(.orange),
                                                                 usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                        .help("Commands and messages are hidden. Click to show them.")
                        .accessibilityLabel("Show commands and messages")
                }
                if droplet.tab == .sessions, droplet.connection != .noServers {
                    if showingRecent || !droplet.state.recentSessionIDs.isEmpty {
                        Button { showingRecent.toggle() } label: {
                            Image(systemName: showingRecent ? "xmark" : "clock.arrow.circlepath")
                        }
                        .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row,
                                                                 usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                        .help(showingRecent ? "Back to sessions" : "Recent sessions")
                        .accessibilityLabel(showingRecent ? "Back to sessions" : "Recent sessions")
                    }
                    if let restore = droplet.pendingRestore {
                        Button { droplet.endAutoRun(restore) } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, tone: .accent(.orange),
                                                                     usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                            .help("Auto-approval may still be on. Retry restoring permissions.")
                            .accessibilityLabel("Retry restoring permissions")
                    } else {
                        NewSessionButton(droplet: droplet, context: context)
                    }
                }
                let quiet = droplet.quietUntil
                Button { droplet.toggleQuiet() } label: { Image(systemName: quiet == nil ? "moon" : "moon.fill") }
                    .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, tone: quiet == nil ? .neutral : .accent(.indigo),
                                                             usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                    .help(quiet.map { "Focus until \($0.formatted(date: .omitted, time: .shortened)). Click to end." }
                          ?? "Focus for 30 minutes. Only requests that need you will interrupt.")
                    .accessibilityLabel(quiet == nil ? "Focus for 30 minutes" : "End focus")
                PageSwitch(droplet: droplet, context: context, showingRecent: $showingRecent)
            }
                .padding(.bottom, DroppySpacing.smd)
            if droplet.connection == .noServers {
                NoServersMessage(droplet: droplet, context: context)
                Spacer(minLength: 0)
            } else if droplet.tab == .usage {
                UsageRings(droplet: droplet, context: context)
            } else if showingRecent {
                RecentSessions(droplet: droplet, context: context)
                    .transition(DroppyTransition.element)
            } else {
                SessionsPage(droplet: droplet, context: context)
            }
        }
        .padding(context.contentInsets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(!context.isShelfTransitioning)
    }

    private var status: HeaderStatus {
        if droplet.pendingRestore != nil {
            return HeaderStatus(symbol: "exclamationmark.triangle.fill", title: context.isNarrow ? "Auto pending" : "Auto · Restore pending",
                                tint: .orange, shortTitle: "Auto pending")
        }
        if droplet.actions.values.contains(.failed) {
            return HeaderStatus(symbol: "exclamationmark.triangle.fill", title: "Action failed", tint: .red)
        }
        if let confirmed = droplet.actions.values.first(where: \.succeeded) {
            return HeaderStatus(symbol: "checkmark", title: confirmed.rawValue, tint: .green)
        }
        guard droplet.tab == .sessions else {
            let count = droplet.usage.count
            return HeaderStatus(symbol: "gauge.with.dots.needle.33percent", title: count > 1 ? "Usage · \(count)" : "Usage")
        }
        if showingRecent { return HeaderStatus(symbol: "clock", title: "Recent") }
        let busy = droplet.state.runningSessionIDs.count
        switch droplet.phase {
        case let .waiting(count):
            let running = busy > 0 && !context.isNarrow ? " · \(busy) running" : ""
            return HeaderStatus(symbol: "hand.raised.fill", title: "\(count) waiting" + running, tint: .orange,
                                shortTitle: "\(count) waiting")
        case .working:
            return HeaderStatus(symbol: "play.fill", title: busy == 1 ? "Working" : "\(busy) running")
        case .retrying:
            return HeaderStatus(symbol: "arrow.clockwise", title: "Retrying")
        case .finishing:
            return HeaderStatus(symbol: "checkmark", title: "Done", tint: .green)
        case .failed:
            return HeaderStatus(symbol: "exclamationmark.triangle.fill", title: "Failed", tint: .red)
        case .idle:
            if !droplet.state.runningWorkflows.isEmpty {
                return HeaderStatus(symbol: "square.stack.3d.up.fill", title: "Working")
            }
            if let pinned = droplet.pinnedSessionID, droplet.state.sessions[pinned]?.isArchived == false {
                return HeaderStatus(symbol: "pin.fill", title: "Pinned")
            }
            return HeaderStatus(symbol: "calendar", title: "Today")
        }
    }
}

struct HeaderStatus: Equatable {
    var symbol: String
    var title: String
    var tint: Color = AdaptiveColors.notchSurfaceSecondaryText
    /// What the title keeps beside the camera when the whole of it does not fit.
    var shortTitle: String? = nil
}

private struct WidgetHeader<Trailing: View>: View {
    let status: HeaderStatus
    /// The bands beside the camera, when the host wrapped the widget around it.
    var wrap: ShelfWidgetNotchWrap? = nil
    @ViewBuilder let trailing: Trailing

    var body: some View {
        Group {
            if let wrap {
                ShelfWidgetNotchWrapRow(wrap) {
                    // The title drops its words before it reaches the camera.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DroppySpacing.xsm) { symbol; title(status.title) }
                        if let short = status.shortTitle {
                            HStack(spacing: DroppySpacing.xsm) { symbol; title(short) }
                        }
                        symbol
                    }
                } trailing: {
                    HStack(spacing: DroppyWashChoiceButtonStyle.spacing) { trailing }
                }
            } else {
                HStack(spacing: DroppySpacing.xsm) {
                    symbol
                    ViewThatFits(in: .horizontal) {
                        title(status.title)
                        if let short = status.shortTitle { title(short) }
                        Color.clear.frame(width: 0, height: 0)
                    }
                    Spacer(minLength: DroppySpacing.sm)
                    trailing
                }
                .frame(height: Self.height)
            }
        }
        .foregroundStyle(status.tint)
    }

    /// The classic row: as tall as its controls, the choice pills.
    static var height: CGFloat { DroppyWashChoiceButtonStyle.height }

    private var symbol: some View {
        Image(systemName: status.symbol).font(.system(size: 11, weight: .semibold))
            .accessibilityLabel(status.title)
            .help(status.title)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityHidden(true)
    }
}

private struct QuestionEditor: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let form: PendingForm
    let context: ShelfWidgetContext

    var body: some View {
        let status = droplet.actions[.form(form.requestID)]
        let sending = status == .sending
        let ready = droplet.answers.ready(for: form)
        let tooLong = !ready && droplet.answers.tooLong(for: form)
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            WidgetHeader(status: HeaderStatus(symbol: "questionmark.bubble", title: "Answer"), wrap: context.notchWrap) {
                Button { droplet.openSession(form.sessionID) } label: { Image(systemName: "arrow.up.right") }
                    .accessibilityLabel("Open in OpenChamber")
                Button { droplet.cancelDraft() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Discard answer")
                    .disabled(sending)
            }
            .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
            if droplet.presenting {
                HiddenWhilePresenting()
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                        if form.fields.isEmpty { title(form.title) }
                        if let context = form.context {
                            Text(Formatting.inlineMarkdown(context)).foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                        }
                        ForEach(form.fields, id: \.key) { field in
                            title(field.title + (field.required && form.fields.count > 1 ? " *" : ""))
                            ForEach(field.options, id: \.value) { option in
                                optionButton(option, field: field)
                            }
                            if field.custom {
                                TextField(field.options.isEmpty ? "Your answer" : field.buttons || form.source == .lead ? "Add a note" : "Your own answer",
                                          text: Binding(get: { droplet.answers.text[field.key] ?? "" }, set: { value in
                                    droplet.answers.text[field.key] = value
                                    if !value.isEmpty, !field.multiple, !field.buttons, form.source != .lead {
                                        droplet.answers.picks[field.key] = nil
                                    }
                                }), axis: .vertical)
                                .modifier(AnswerInput(droplet: droplet, context: context, autofocus: form.fields.count == 1 && field.options.isEmpty))
                            } else if form.acceptsNote(for: field), form.fields.count > 1 || !form.isPage {
                                TextField("Note for this question", text: Binding(get: { droplet.answers.notes[field.key] ?? "" },
                                          set: { droplet.answers.notes[field.key] = $0 }), axis: .vertical)
                                    .modifier(AnswerInput(droplet: droplet, context: context))
                            }
                        }
                        if form.isPage {
                            let freeText = form.workflowID != nil && form.fields.first?.options.isEmpty == true
                            TextField(freeText ? "Your answer" : "Add a note", text: $droplet.answers.note, axis: .vertical)
                                .modifier(AnswerInput(droplet: droplet, context: context, autofocus: freeText || form.fields.isEmpty))
                        }
                    }
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(sending)
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack(spacing: DroppySpacing.sm) {
                    Text(verbatim: tooLong ? "Answer too long" : status == .failed ? "Failed" : droplet.state.questionSource(form))
                        .font(.system(size: 12)).lineLimit(1)
                        .foregroundStyle(tooLong || status == .failed ? Color.red : AdaptiveColors.notchSurfaceTertiaryText)
                    Spacer(minLength: 0)
                    Button(sending ? "Sending…" : status == .failed ? "Retry" : "Send") { droplet.submitDraft() }
                        .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.row, tone: .accent(.orange),
                                                              usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                        .disabled(sending || !ready)
                }
            }
        }
        .padding(context.contentInsets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(!context.isShelfTransitioning)
        .onExitCommand { if !sending { droplet.cancelDraft() } }
        .onAppear { if !context.isPreview { droplet.holdShelfOpen(true) } }
        .onDisappear { if !context.isPreview { droplet.holdShelfOpen(false) } }
    }

    private func title(_ text: String) -> some View {
        Text(Formatting.inlineMarkdown(text)).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
    }

    private func optionButton(_ option: FormChoice.Option, field: FormChoice) -> some View {
        let picked = droplet.answers.picks[field.key]?.contains(option.value) == true
        return Button { droplet.answers.toggle(option, in: field) } label: {
            HStack(alignment: .firstTextBaseline, spacing: DroppySpacing.xsm) {
                Image(systemName: field.multiple ? (picked ? "checkmark.square.fill" : "square") : (picked ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(picked ? Color.orange : AdaptiveColors.notchSurfaceSecondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: option.label).foregroundStyle(option.recommended ? Color.orange : AdaptiveColors.notchSurfacePrimaryText)
                    if let detail = option.detail {
                        Text(verbatim: detail).foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

private struct AnswerInput: ViewModifier {
    let droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    var autofocus = false

    func body(content: Content) -> some View {
        content
            .lineLimit(1...3)
            .dropletGlassTextField(height: 30, leadingInset: 10, trailingInset: 10, usesFlatChrome: true)
            .modifier(ShelfInputFocus(droplet: droplet, context: context, autofocus: autofocus))
    }
}

private struct ShelfInputFocus: ViewModifier {
    let droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    let autofocus: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .task(id: context.isShelfTransitioning) {
                guard autofocus, !context.isPreview, !context.isShelfTransitioning else { return }
                // A visible widget's descriptor refresh can trail the editor by one tick.
                if droplet.host?.shelf.requestKeyboardFocus() != true {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, droplet.host?.shelf.requestKeyboardFocus() == true else { return }
                }
                focused = true
            }
            .simultaneousGesture(TapGesture().onEnded { _ = droplet.host?.shelf.requestKeyboardFocus() })
    }
}

private struct QuickPrompt: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let draft: OpenchamberDroplet.PromptDraft
    let context: ShelfWidgetContext

    var body: some View {
        let status = droplet.actions[draft.action]
        let sending = status == .sending
        let queued = draft.sessionID.flatMap { droplet.state.activity[$0] }?.isBusy == true
        let machine = droplet.placeLabel(serverID: draft.serverID, directory: draft.directory)
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            WidgetHeader(status: HeaderStatus(symbol: "square.and.pencil", title: draft.isNew ? "New session" : "Reply"),
                         wrap: context.notchWrap) {
                Button { droplet.cancelDraft() } label: { Image(systemName: "xmark") }
                    .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                    .accessibilityLabel("Discard draft")
                    .help("Discard draft")
                    .disabled(sending)
            }
            HStack(spacing: DroppySpacing.sm) {
                Text(verbatim: draft.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                Spacer(minLength: 0)
                if let machine {
                    Text(verbatim: machine).font(.system(size: 12)).foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                        .layoutPriority(1)
                }
            }
            .lineLimit(1)
            if droplet.presenting {
                HiddenWhilePresenting()
                Spacer(minLength: 0)
            } else {
                TextField("Message the agent", text: $droplet.draftText, axis: .vertical)
                    .font(.system(size: 13))
                    .lineLimit(2, reservesSpace: true)
                    .dropletGlassTextField(height: 48, leadingInset: 16, trailingInset: 16, usesFlatChrome: true)
                    .onSubmit { droplet.submitDraft() }
                    .modifier(ShelfInputFocus(droplet: droplet, context: context, autofocus: true))
                    .disabled(sending)
                    .onExitCommand { if !sending { droplet.cancelDraft() } }
                Spacer(minLength: 0)
                HStack(spacing: DroppySpacing.sm) {
                    if status == .failed {
                        Text("Failed").foregroundStyle(.red)
                    } else if queued {
                        Text("After this turn").foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                    }
                    Spacer(minLength: 0)
                    Button(sending ? "Sending…" : status == .failed ? "Retry" : queued ? "Queue" : "Send") { droplet.submitDraft() }
                        .buttonStyle(DroppyWashPillButtonStyle(height: context.washControlSize, tone: .accent(.orange),
                                                              usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                        .disabled(sending || droplet.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.system(size: 12))
            }
        }
        .padding(context.contentInsets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(!context.isShelfTransitioning)
        .onAppear { if !context.isPreview { droplet.holdShelfOpen(true) } }
        .onDisappear { if !context.isPreview { droplet.holdShelfOpen(false) } }
    }
}

private struct NewSessionButton: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext

    var body: some View {
        DroppyKitLiquidMenuButton(title: "New session", items: {
            let projects = droplet.recentProjects
            guard !projects.isEmpty else {
                return [DropletLiquidMenuItem(title: "No projects yet", systemImage: "folder", isEnabled: false)]
            }
            let voice = projects.map { project in
                DropletLiquidMenuItem(id: "voice:" + project.serverID + project.directory, title: project.name, systemImage: "mic") {
                    droplet.startVoiceSession(directory: project.directory, serverID: project.serverID)
                }
            }
            if droplet.presenting { return voice }
            return projects.map { project in
                DropletLiquidMenuItem(id: project.serverID + project.directory, title: project.name, systemImage: "folder") {
                    droplet.composeNew(in: project.directory, on: project.serverID)
                }
            } + [DropletLiquidMenuItem(title: "Dictate instead", systemImage: "mic", beginsGroup: true, children: voice)]
        }) {
            DroppyKitLiquidMenuCircleTrigger(systemImage: "plus", diameter: DroppyWashSize.row,
                                              usesAdaptiveForegrounds: context.usesAdaptiveForegrounds)
        }
        .help("New session")
        .accessibilityLabel("New session")
    }
}

/// Droppy's choice pills as two discs, Pomodoro's Focus / Break: the page
/// that is showing is green, as in Agents.
private struct PageSwitch: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    @Binding var showingRecent: Bool

    var body: some View {
        HStack(spacing: DroppyWashChoiceButtonStyle.spacing) {
            segment(.sessions, symbol: "checklist", label: "Sessions")
            segment(.usage, symbol: "gauge.with.dots.needle.33percent", label: "Usage")
        }
    }

    private func segment(_ tab: OpenchamberDroplet.WidgetTab, symbol: String, label: String) -> some View {
        let selected = droplet.tab == tab
        let waiting = tab == .sessions && (!selected || showingRecent) && droplet.state.pendingCount > 0
        return Button {
            showingRecent = false
            droplet.select(tab)
        } label: { Image(systemName: symbol) }
        .buttonStyle(DroppyWashChoiceButtonStyle(isSelected: selected, accent: .green, isIconOnly: true,
                                                 usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
        .overlay(alignment: .topTrailing) {
            if waiting { Circle().fill(.orange).frame(width: 6, height: 6).allowsHitTesting(false) }
        }
        .help(waiting ? "Sessions · Requests waiting" : label)
        .accessibilityLabel(waiting ? "Sessions · Requests waiting" : label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Sessions page

/// A pending request first, then sessions and workflows, then today's totals.
private struct SessionsPage: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    @State private var selected: String?

    private var state: ActivityState { droplet.state }

    var body: some View {
        let requests = state.requests
        let busy = state.otherSessionIDs(at: Date(), stuck: Set(droplet.stuck.keys), pinned: droplet.pinnedSessionID)
        let runs = state.runningWorkflows
        if let request = requests.first(where: { $0.id == selected }) ?? requests.first {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    switch request {
                    case let .permission(permission):
                        ApprovalView(droplet: droplet, permission: permission, context: context)
                    case let .question(form):
                        FormView(droplet: droplet, form: form, context: context)
                    case let .workflow(run):
                        WorkflowApproval(droplet: droplet, run: run, context: context)
                    }
                }
                .id(request.id)
                .transition(DroppyTransition.element)
                Spacer(minLength: DroppySpacing.xs)
                requestFooter(request, requests: requests, others: busy)
            }
            .onChange(of: request.id, initial: true) { _, id in selected = id }
        } else if busy.count == 1, runs.isEmpty {
            SessionHero(droplet: droplet, sessionID: busy[0], context: context)
        } else if !busy.isEmpty || !runs.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: DroppySpacing.smd) {
                    ForEach(busy, id: \.self) { id in
                        SessionLine(droplet: droplet, sessionID: id, oneLine: !context.isNarrow && busy.count + runs.count > 3, context: context)
                    }
                    ForEach(runs, id: \.id) { run in
                        WorkflowLine(droplet: droplet, run: run)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            TodayPage(droplet: droplet, context: context)
        }
    }

    private func requestFooter(_ current: PendingRequest, requests: [PendingRequest], others: [String]) -> some View {
        HStack(spacing: context.isNarrow ? DroppySpacing.xs : DroppySpacing.sm) {
            if requests.count > 1 || others.isEmpty {
                if requests.count > 1, let index = requests.firstIndex(of: current) {
                    Text("\(index + 1) of \(requests.count) ·")
                } else {
                    Text("Waiting")
                }
                ElapsedText(since: droplet.requestSince[current.id], size: 11)
            } else if let id = others.first {
                Button { droplet.focus(id) } label: {
                    HStack(spacing: context.isNarrow ? DroppySpacing.xs : DroppySpacing.sm) {
                        Text(state.sessions[id]?.title ?? "Session")
                            .fontWeight(.medium)
                            .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                        let activity = state.activity[id]
                        NarrationText(narration: activity?.narration, failed: activity?.failedAt != nil,
                                      size: 11, stuck: droplet.stuck[id], hidesObject: context.isNarrow || droplet.presenting)
                            .layoutPriority(droplet.stuck[id] == nil ? 0 : 1)
                        if !context.isNarrow, let machine = droplet.serverLabel(forSession: id) {
                            Text(verbatim: "· \(machine)").foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                        }
                    }
                }
                .buttonStyle(.plain)
                .sessionPreview(droplet, id: id)
            }
            Spacer(minLength: 0)
            let count = requests.count + others.count
            if count > 1 {
                DroppyKitLiquidMenuButton(title: "Requests and sessions", items: {
                    requests.enumerated().map { index, request in
                        requestItem(request, number: requests.count > 1 ? index + 1 : nil, selected: request.id == current.id)
                    } + others.map { id in
                        let label = [state.sessions[id]?.title ?? "Session", droplet.serverLabel(forSession: id)].compactMap { $0 }
                        let symbol = state.activity[id]?.failedAt != nil ? "exclamationmark.triangle"
                            : droplet.stuck[id] != nil ? "pause" : droplet.pinnedSessionID == id ? "pin.fill" : "play"
                        return DropletLiquidMenuItem(id: id, title: label.joined(separator: " · "), systemImage: symbol,
                                                     beginsGroup: id == others.first) { droplet.focus(id) }
                    }
                }) {
                    HStack(spacing: DroppySpacing.xs) {
                        Text("All \(count)")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .fixedSize()
                    .padding(.horizontal, DroppySpacing.sm)
                    .frame(height: DroppyWashSize.row)
                    .background(AdaptiveColors.notchSurfaceCardFill, in: Capsule())
                }
                .accessibilityLabel("Show all \(count) requests and sessions")
            }
        }
        .font(.system(size: context.isNarrow ? 11 : 12))
        .lineLimit(1)
        .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
    }

    private func requestItem(_ request: PendingRequest, number: Int?, selected: Bool) -> DropletLiquidMenuItem {
        let session = request.sessionID.flatMap { state.sessions[$0] }
        let machine = request.sessionID.flatMap(droplet.serverLabel(forSession:))
        let (title, symbol, server, group): (String, String, String?, String?) = switch request {
        case let .permission(permission): (session?.title ?? permission.action, "hand.raised", machine, nil)
        case let .question(form) where droplet.presenting: (state.questionSource(form), "questionmark.bubble", machine, nil)
        case let .question(form): (form.title, "questionmark.bubble", machine, state.questionSource(form))
        case let .workflow(run): (run.name, "square.stack.3d.up", droplet.workflowServer(run)?.label, nil)
        }
        let elapsed = droplet.requestSince[request.id].map { Formatting.elapsed(Date().timeIntervalSince($0)) }
        let label = (number.map { "\($0). " } ?? "") + [title, server, elapsed].compactMap { $0 }.joined(separator: " · ")
        return DropletLiquidMenuItem(id: request.id, title: label, systemImage: symbol, isSelected: selected, groupTitle: group) {
            self.selected = request.id
        }
    }
}

/// One session, given the room: its title, what it is doing in words, its
/// last words, and along the bottom the run of steps and who is doing it.
private struct SessionHero: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let sessionID: String
    let context: ShelfWidgetContext
    private var compact: Bool { context.isNarrow }
    @State private var dropTargeted = false

    var body: some View {
        let session = droplet.state.sessions[sessionID]
        let activity = droplet.state.activity[sessionID] ?? SessionActivity()
        let provider = session?.providerID ?? ""
        let failed = activity.failedAt != nil && !activity.isBusy
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DroppySpacing.sm) {
                AgentMark(provider: provider, size: compact ? 16 : 20)
                Text(session?.title ?? "Session")
                    .font(.system(size: compact ? 14 : 15, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
                    .accessibilityValue(droplet.origin(ofSession: sessionID)?.spoken ?? "")
                SessionMarks(droplet: droplet, sessionID: sessionID)
                Spacer(minLength: DroppySpacing.md)
                if let run = droplet.autoRuns[sessionID] {
                    AutoRunBadge(droplet: droplet, run: run)
                }
                if !compact {
                    ElapsedText(since: activity.busySince, size: 13)
                }
                DesktopButton(droplet: droplet, id: sessionID, context: context)
            }
            // What it is doing, its last words and the run of steps: the part
            // with more to read, so the card hangs under all of it and never
            // over the model's row.
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: DroppySpacing.sm) {
                        NarrationText(narration: failed ? nil : activity.narration, failed: failed, size: compact ? 12 : 13,
                                      stuck: droplet.stuck[sessionID], hidesObject: droplet.presenting)
                        if !compact {
                            Spacer(minLength: DroppySpacing.md)
                            Text(Formatting.parent(of: session, in: droplet.state) ?? session?.project ?? "")
                                .font(.system(size: 12))
                                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, compact ? 0 : 28)
                    .padding(.top, DroppySpacing.xs)

                    Spacer(minLength: DroppySpacing.sm)

                    if !compact, droplet.presenting, activity.endedAt != nil || activity.lastText != nil || activity.liveText != nil {
                        HiddenWhilePresenting().padding(.bottom, DroppySpacing.sm)
                    } else if !compact, let text = activity.failureMessage ?? activity.liveText?.nilIfEmpty ?? activity.lastText {
                        AgentWords(text: text, live: activity.liveText?.isEmpty == false)
                            .font(.system(size: 12))
                            .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                            .lineLimit(2)
                            .padding(.leading, DroppySpacing.sm)
                            .overlay(alignment: .leading) {
                                Capsule().fill(AdaptiveColors.notchSurfacePrimaryText.opacity(0.14)).frame(width: 2)
                            }
                            .padding(.bottom, DroppySpacing.sm)
                    }
                }
                HStack(spacing: DroppySpacing.sm) {
                    CallStrip(calls: Array(activity.calls.suffix(compact ? 8 : 12)))
                    // The strip shows the steps; the count only says what it has no room for.
                    if !compact, activity.steps > activity.calls.suffix(12).count {
                        Text(verbatim: "\(activity.steps) steps")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    }
                    if !compact, let share = droplet.contextShare(forSession: sessionID) {
                        ContextMeter(share: share)
                    }
                    Spacer(minLength: DroppySpacing.sm)
                    if compact {
                        ElapsedText(since: activity.busySince, size: 13)
                    } else {
                        let model = droplet.modelName(forSession: sessionID), server = droplet.serverLabel(forSession: sessionID)
                        // The server gives way first, then the agent; the model is cut only when it alone does not fit.
                        ViewThatFits(in: .horizontal) {
                            Text(Formatting.runner(of: session, model: model, server: server))
                            Text(Formatting.runner(of: session, model: model, server: nil))
                            Text(Formatting.runner(of: session, model: model, server: nil, showsAgent: false))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                        .lineLimit(1)
                    }
                }
            }
            .contentShape(Rectangle())
            .sessionPreview(droplet, id: sessionID)
        }
        .contentShape(Rectangle())
        .onTapGesture { droplet.focus(sessionID) }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { droplet.focus(sessionID) }
        .sessionDropTarget(droplet: droplet, sessionID: sessionID, isTargeted: $dropTargeted)
    }
}

extension View {
    /// Files dropped on a session go to it; the row lights up while they hover.
    func sessionDropTarget(droplet: OpenchamberDroplet, sessionID: String, isTargeted: Binding<Bool>) -> some View {
        background(
            AdaptiveColors.notchSurfaceCardFill.opacity(isTargeted.wrappedValue ? 1 : 0),
            in: RoundedRectangle(cornerRadius: DroppyRadius.small, style: .continuous)
        )
        .onDrop(of: [.fileURL], isTargeted: isTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    let url = await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
                    }
                    if let url { urls.append(url) }
                }
                droplet.dropFiles(urls, on: sessionID)
            }
            return true
        }
    }
}

private struct DesktopButton: View {
    let droplet: OpenchamberDroplet
    let id: String
    let context: ShelfWidgetContext

    var body: some View {
        Button { droplet.openSession(id) } label: { Image(systemName: "arrow.up.right") }
            .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.row, usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
            .help("Open in OpenChamber")
            .accessibilityLabel("Open in OpenChamber")
    }
}

private struct SessionLine: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let sessionID: String
    let oneLine: Bool
    /// A narrow row keeps the server, which tells the sessions apart, and drops the project.
    let context: ShelfWidgetContext
    @State private var dropTargeted = false

    var body: some View {
        let session = droplet.state.sessions[sessionID]
        let activity = droplet.state.activity[sessionID] ?? SessionActivity()
        let stuck = droplet.stuck[sessionID]
        let title = Text(session?.title ?? "Session")
            .font(.system(size: 13, weight: oneLine ? .medium : .semibold))
            .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
        let failed = activity.failedAt != nil && !activity.isBusy
        let doing: String? = failed ? "Failed" : stuck.map { droplet.presenting ? $0.headline : $0.sentence }
            ?? activity.narration.map { droplet.presenting ? $0.verb : $0.sentence }
        HStack(spacing: DroppySpacing.xsm) {
            Button { droplet.focus(sessionID) } label: {
                HStack(alignment: .top, spacing: DroppySpacing.sm) {
                    AgentMark(provider: session?.providerID ?? "", size: 16)
                    if oneLine {
                        (Text(verbatim: session?.ownerID == nil ? "" : "↳ ") + title + Text(verbatim: doing.map { "  " + $0 } ?? "")
                            .font(.system(size: 12))
                            .foregroundStyle(failed ? .red : stuck == nil ? AdaptiveColors.notchSurfaceTertiaryText : Color.yellow))
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            title
                            HStack(spacing: DroppySpacing.sm) {
                                NarrationText(narration: activity.narration, failed: failed, size: 12, stuck: stuck, hidesObject: droplet.presenting)
                                    .layoutPriority(stuck != nil || failed ? 1 : 0)
                                Spacer(minLength: 0)
                                let place = [droplet.serverLabel(forSession: sessionID),
                                             context.isNarrow ? nil : Formatting.parent(of: session, in: droplet.state) ?? session?.project]
                                    .compactMap { $0 }.joined(separator: " · ")
                                ViewThatFits(in: .horizontal) {
                                    Text(verbatim: place)
                                    Color.clear.frame(width: 0, height: 0)
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                            }
                        }
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // A one-line row has no room for its machine.
            .accessibilityValue(oneLine ? droplet.origin(ofSession: sessionID)?.spoken ?? "" : "")
            .sessionPreview(droplet, id: sessionID)
            if context.isNarrow {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: DroppySpacing.xs) { SessionMarks(droplet: droplet, sessionID: sessionID) }
                    if let run = droplet.autoRuns[sessionID] {
                        AutoRunBadge(droplet: droplet, run: run)
                    } else {
                        ElapsedText(since: activity.busySince, size: 12)
                    }
                }
            } else {
                SessionMarks(droplet: droplet, sessionID: sessionID)
                if let run = droplet.autoRuns[sessionID] {
                    AutoRunBadge(droplet: droplet, run: run)
                }
                ElapsedText(since: activity.busySince, size: 12)
            }
            DesktopButton(droplet: droplet, id: sessionID, context: context)
        }
        .sessionDropTarget(droplet: droplet, sessionID: sessionID, isTargeted: $dropTargeted)
    }
}

/// **Running** swift test.
private struct NarrationText: View {
    let narration: Narration?
    let failed: Bool
    let size: CGFloat
    /// Said in yellow instead, when the session looks stuck.
    var stuck: OpenchamberDroplet.StuckReason? = nil
    /// Presentation mode: the verb, not the command or the file.
    var hidesObject = false

    var body: some View {
        Group {
            if failed {
                Text("Failed").foregroundStyle(.red)
            } else if let stuck {
                Text(verbatim: hidesObject ? stuck.headline : stuck.sentence).fontWeight(.medium).foregroundStyle(.yellow)
            } else if let narration {
                // The title above is the only white: the verb leads the line by weight alone.
                Text(narration.verb).fontWeight(.medium).foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                    + Text(verbatim: hidesObject ? "" : narration.object.map { " " + $0 } ?? "").foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
            } else {
                Text("Idle").foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            }
        }
        .font(.system(size: size))
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

private struct ElapsedText: View {
    let since: Date?
    let size: CGFloat

    var body: some View {
        if let since {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(verbatim: Formatting.elapsed(timeline.date.timeIntervalSince(since)))
                    .font(.system(size: size, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
            }
        }
    }
}

/// What the agent said, its markdown drawn; while it is still writing, the
/// newest words and a caret that blinks.
struct AgentWords: View {
    let text: String
    let live: Bool
    /// While live, how much of the end to show; nil shows all of it.
    var tail: Int? = 160

    var body: some View {
        if live {
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                let on = Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                Text(Formatting.inlineMarkdown(tail.map { Formatting.tail(text, limit: $0) } ?? text))
                    + Text(verbatim: " ▍").foregroundStyle(on ? AdaptiveColors.notchSurfaceSecondaryText : .clear)
            }
        } else {
            Text(Formatting.inlineMarkdown(text))
        }
    }
}

/// How full the model's context window is: a short bar and the share, orange from 80%.
struct ContextMeter: View {
    let share: Double
    /// Said instead of the share, as `870k of 1M tokens`.
    var label: String? = nil
    var size: CGFloat = 12

    var body: some View {
        let full = share >= 0.8
        HStack(spacing: 5) {
            Capsule()
                .fill(AdaptiveColors.notchSurfacePrimaryText.opacity(0.14))
                .frame(width: 24, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(full ? Color.orange : AdaptiveColors.notchSurfaceSecondaryText).frame(width: max(4, 24 * share), height: 4)
                }
            Text(verbatim: label ?? "\(Int((share * 100).rounded()))% context")
                .font(.system(size: size))
                .monospacedDigit()
                .foregroundStyle(full ? Color.orange : AdaptiveColors.notchSurfaceTertiaryText)
        }
        .lineLimit(1)
        .fixedSize()
        .help("How full the model's context window is")
    }
}

/// The oldest request, with everything needed to decide on it in view.
private struct ApprovalView: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let permission: PendingPermission
    let context: ShelfWidgetContext
    @State private var inspecting = false

    var body: some View {
        let session = droplet.state.sessions[permission.sessionID]
        let command = permission.resources.joined(separator: "\n")
        let status = droplet.actions[.permission(permission.id)]
        let meta = [droplet.serverLabel(forSession: permission.sessionID), session?.project].compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: DroppySpacing.xs) {
            HStack(spacing: DroppySpacing.xsm) {
                if !context.isNarrow { AgentMark(provider: session?.providerID ?? "", size: 16) }
                Text(session?.title ?? "A session")
                    .font(.system(size: context.isNarrow ? 14 : 13, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                StaleMark(droplet: droplet, sessionID: permission.sessionID)
                Spacer(minLength: DroppySpacing.xs)
                if !context.isNarrow || status != nil {
                    Text(verbatim: status?.rawValue ?? meta)
                        .font(.system(size: 11))
                        .foregroundStyle(status == .failed ? Color.red : AdaptiveColors.notchSurfaceTertiaryText)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { droplet.focus(permission.sessionID) }
            .accessibilityAction(named: "Expand session") { droplet.focus(permission.sessionID) }
            .sessionPreview(droplet, id: permission.sessionID)
            if context.isNarrow {
                Text(verbatim: meta)
                    .font(.system(size: 11))
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    .lineLimit(1)
            }
            if droplet.presenting {
                HiddenWhilePresenting()
            } else {
                request(command, size: context.isNarrow ? 11 : 11.5)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .hoverCard(droplet: droplet, isPresented: $inspecting) {
                        ScrollView {
                            Text(verbatim: command.isEmpty ? permission.action : command)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: min(420, max(300, context.availableSize.width)), height: context.availableSize.height)
                        .padding(DroppySpacing.md)
                    }
            }
            HStack(spacing: DroppySpacing.xsm) {
                Button("Allow once") { droplet.reply(to: permission, decision: "once") }
                    .buttonStyle(wash(.accent(.orange)))
                DroppyKitLiquidMenuButton(title: "More permission options", items: {
                    [
                        DropletLiquidMenuItem(title: "Let it run for 15 minutes", systemImage: "timer",
                                              isEnabled: droplet.autoRuns[permission.sessionID] == nil) { droplet.letRun(permission) },
                        DropletLiquidMenuItem(title: "Always allow", systemImage: "checkmark.circle") {
                            droplet.reply(to: permission, decision: "always")
                        },
                    ]
                }) {
                    DroppyKitLiquidMenuCircleTrigger(systemImage: "ellipsis", diameter: DroppyWashSize.row,
                                                      usesAdaptiveForegrounds: context.usesAdaptiveForegrounds)
                }
                .accessibilityLabel("More permission options")
                Spacer(minLength: 0)
                Button("Reject") { droplet.reply(to: permission, decision: "reject") }
                    .buttonStyle(wash(.neutral))
            }
            .disabled(status == .sending)
        }
        .padding(context.isNarrow ? 0 : DroppySpacing.sm)
        .background {
            if !context.isNarrow {
                RoundedRectangle(cornerRadius: DroppyRadius.medium, style: .continuous).fill(AdaptiveColors.notchSurfaceCardFill)
            }
        }
    }

    /// Allowing is what the widget is for; every other answer is neutral. The
    /// answers sit in a row above the request selector.
    private func wash(_ tone: DroppyWashTone) -> DroppyWashPillButtonStyle {
        DroppyWashPillButtonStyle(height: DroppyWashSize.row,
                                  tone: tone, usesAdaptiveForegrounds: context.usesAdaptiveForegrounds)
    }

    /// **Run** `swift build`: the verb in the waiting orange, then what it acts on.
    private func request(_ command: String, size: CGFloat) -> Text {
        let verb = Formatting.permissionVerb(permission.action)
        return Text(verbatim: verb.prefix(1).uppercased() + verb.dropFirst())
            .font(.system(size: size + 0.5, weight: .semibold))
            .foregroundStyle(.orange)
            + Text(verbatim: command.isEmpty ? "" : "  " + command)
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
    }
}

private struct FormView: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let form: PendingForm
    let context: ShelfWidgetContext

    var body: some View {
        let session = droplet.state.sessions[form.sessionID]
        VStack(alignment: .leading, spacing: DroppySpacing.xs) {
            if droplet.presenting {
                HiddenWhilePresenting()
            } else {
                Text(Formatting.inlineMarkdown(form.title))
                    .font(.system(size: context.isNarrow ? 14 : 15, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(2)
                    .help(form.title)
            }
            let status = droplet.actions[.form(form.requestID)]
            let meta = [droplet.state.questionSource(form), droplet.serverLabel(forSession: form.sessionID), session?.project]
                .compactMap { $0 }.joined(separator: " · ")
            HStack(spacing: DroppySpacing.xsm) {
                Text(verbatim: status?.rawValue ?? meta)
                    .font(.system(size: 12))
                    .foregroundStyle(status == .failed ? Color.red : AdaptiveColors.notchSurfaceTertiaryText)
                    .lineLimit(1)
                StaleMark(droplet: droplet, sessionID: form.sessionID)
            }
                .onTapGesture { droplet.focus(form.sessionID) }
                .accessibilityAction(named: "Expand session") { droplet.focus(form.sessionID) }
                .sessionPreview(droplet, id: form.sessionID)
            Spacer(minLength: DroppySpacing.sm)
            if droplet.presenting {
                Button("Open in OpenChamber") { droplet.openSession(form.sessionID) }
                    .buttonStyle(DroppyWashPillButtonStyle(height: context.washControlSize, tone: .neutral,
                                                          usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
            } else {
                let actions = droplet.answerActions(for: form)
                ViewThatFits(in: .horizontal) {
                    if !actions.options.isEmpty {
                        WidgetAnswers(actions: actions.options, context: context).fixedSize()
                    }
                    WidgetAnswers(actions: [actions.editor], context: context)
                }
                .disabled(status == .sending)
            }
        }
    }
}

/// What a session's row says about where it came from and what it is linked
/// to: the scheduled task that started it, and its PRs.
private struct SessionMarks: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let sessionID: String
    @State private var showsPulls = false
    /// The PRs the pointer was last on, which are the ones the card names.
    @State private var hovered: PullMark?

    var body: some View {
        StaleMark(droplet: droplet, sessionID: sessionID)
        if droplet.pinnedSessionID == sessionID {
            Image(systemName: "pin.fill")
                .font(.system(size: 11))
                .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                .accessibilityLabel("Pinned")
        }
        if let task = droplet.scheduledSessions[sessionID] {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                .help("Started by \(task)")
                .accessibilityLabel("Started by \(task)")
        }
        // Several numbers push the title out of the row, so they are counted by where they stand.
        let pulls = droplet.sessionPulls[sessionID] ?? []
        let groups = PullMark.groups(of: pulls, states: droplet.pullStates)
        if let first = groups.first {
            HStack(spacing: DroppySpacing.sm) {
                ForEach(groups, id: \.mark) { group in
                    PullBadge(mark: group.mark, pulls: group.pulls, label: pulls.count == 1 ? "#\(pulls[0].number)" : "\(group.pulls.count)")
                        .onHover { if $0 { hovered = group.mark } }
                }
            }
            // One card for all of them: crossing to the next badge changes what it says, without closing it.
            .hoverCard(droplet: droplet, isPresented: $showsPulls) {
                let group = groups.first { $0.mark == hovered } ?? first
                PullDetail(mark: group.mark, pulls: group.pulls, states: droplet.pullStates, presenting: droplet.presenting)
            }
        }
    }
}

/// A session at work or asking something on a machine the hub cannot vouch
/// for: what it shows is what the hub last heard, said quietly, never as a failure.
private struct StaleMark: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let sessionID: String

    var body: some View {
        if let note = droplet.staleNote(forSession: sessionID) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                .help(note)
                .accessibilityLabel(note)
        }
    }
}

/// Where a linked PR stands, the one that needs you first.
enum PullMark: CaseIterable {
    case failing, running, passing, open, merged, closed

    init(_ status: PullStatus?) {
        self = switch (status?.state, status?.checks) {
        case ("merged", _): .merged
        case ("closed", _): .closed
        case (_, .failure): .failing
        case (_, .pending): .running
        case (_, .success): .passing
        default: .open
        }
    }

    /// The PRs under each mark they have, in the marks' order.
    static func groups(of pulls: [PullRef], states: [String: PullStatus]) -> [(mark: PullMark, pulls: [PullRef])] {
        let marked = Dictionary(grouping: pulls) { PullMark(states[$0.key]) }
        return allCases.compactMap { mark in marked[mark].map { (mark, $0) } }
    }

    var symbol: String {
        switch self {
        case .failing: "xmark.circle.fill"
        case .running: "clock.fill"
        case .passing: "checkmark.circle.fill"
        case .open: "arrow.triangle.pull"
        case .merged: "arrow.triangle.merge"
        case .closed: "xmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .failing: .red
        case .running: .yellow
        case .passing: .green
        case .merged: .purple
        case .open, .closed: AdaptiveColors.notchSurfaceTertiaryText
        }
    }

    var words: String {
        switch self {
        case .failing: "Checks failed"
        case .running: "Checks running"
        case .passing: "Checks passed"
        case .open: "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}

/// Linked PRs that stand alike, beside a session's title: the mark for where
/// their checks stand, or that they merged or closed, and their number or count.
private struct PullBadge: View {
    let mark: PullMark
    let pulls: [PullRef]
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: mark.symbol).foregroundStyle(mark.color)
            Text(verbatim: label).foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pull request \(pulls.map { String($0.number) }.joined(separator: ", ")), \(mark.words)")
    }
}

/// Which PRs a badge stands for: their numbers and titles.
struct PullDetail: View {
    let mark: PullMark
    let pulls: [PullRef]
    let states: [String: PullStatus]
    let presenting: Bool

    var body: some View {
        // A number alone does not say which repository it is from.
        let oneRepo = Set(pulls.map { "\($0.owner)/\($0.repo)" }).count == 1
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            HStack(spacing: 5) {
                Image(systemName: mark.symbol).foregroundStyle(mark.color)
                Text(verbatim: mark.words).foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            }
            .font(.system(size: 11, weight: .semibold))
            if presenting {
                HiddenWhilePresenting()
            } else {
                ForEach(pulls, id: \.self) { pull in
                    HStack(alignment: .firstTextBaseline, spacing: DroppySpacing.sm) {
                        Text(verbatim: oneRepo ? "#\(pull.number)" : "\(pull.repo) #\(pull.number)")
                            .monospacedDigit()
                            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                            .fixedSize()
                        Text(verbatim: states[pull.key]?.title ?? "\(pull.owner)/\(pull.repo)")
                            .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 12.5))
                }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }
}

/// A workflow run waiting for your approval: its name, its plan, and the two answers.
private struct WorkflowApproval: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let run: WorkflowRun
    let context: ShelfWidgetContext

    var body: some View {
        let session = run.parentSessionID.flatMap { droplet.state.sessions[$0] }
        VStack(alignment: .leading, spacing: DroppySpacing.xs) {
            Text(verbatim: run.name)
                .font(.system(size: context.isNarrow ? 14 : 15, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                .lineLimit(1)
            let status = droplet.actions[.workflow(run.id)]
            let meta = [droplet.workflowServer(run)?.label, droplet.presenting ? nil : Formatting.workflowPlan(run), session?.project]
                .compactMap { $0 }.joined(separator: " · ")
            Text(verbatim: status?.rawValue ?? meta)
                .font(.system(size: 12))
                .foregroundStyle(status == .failed ? Color.red : AdaptiveColors.notchSurfaceTertiaryText)
                .lineLimit(2)
            Spacer(minLength: DroppySpacing.sm)
            ScrollView(.horizontal) {
                WidgetAnswers(actions: [
                    NoticeAction(title: "Approve", role: .accent) { droplet.decide(run, approve: true) },
                    NoticeAction(title: "Decline", role: .quiet) { droplet.decide(run, approve: false) },
                ], context: context)
            }
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(status == .sending || status?.succeeded == true)
        }
    }
}

/// A running workflow on one line: its name, the phase and the agents done.
private struct WorkflowLine: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let run: WorkflowRun

    var body: some View {
        HStack(spacing: DroppySpacing.sm) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            Text(verbatim: run.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
            Spacer(minLength: DroppySpacing.sm)
            Text(verbatim: Formatting.workflowTally(run))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
        }
        .lineLimit(1)
        .contentShape(Rectangle())
        .onTapGesture { if let id = run.parentSessionID { droplet.focus(id) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(run.parentSessionID == nil ? [] : .isButton)
    }
}

private struct RecentSessions: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext
    private var compact: Bool { context.isNarrow }

    var body: some View {
        let ids = droplet.state.recentSessionIDs
        if ids.isEmpty {
            WidgetMessage(text: "No recent results.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: DroppySpacing.smd) {
                    ForEach(ids, id: \.self) { id in
                        if let session = droplet.state.sessions[id], let turn = droplet.state.activity[id], let end = turn.endedAt {
                            HStack(spacing: DroppySpacing.sm) {
                                Button { droplet.focus(id) } label: {
                                    row(session, turn: turn, end: end)
                                }
                                .buttonStyle(.plain)
                                .sessionPreview(droplet, id: id)
                                DesktopButton(droplet: droplet, id: id, context: context)
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func row(_ session: SessionInfo, turn: SessionActivity, end: Date) -> some View {
        let failed = turn.failedAt != nil
        let isUpdate = !failed && session.isLead
        let server = droplet.serverLabel(forSession: session.id)
        let summary = droplet.presenting ? nil : Formatting.headline(from: turn.failureMessage ?? turn.lastText)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DroppySpacing.xsm) {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : isUpdate ? "bubble.left.fill" : "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(failed ? Color.red : isUpdate ? .blue : .green)
                    .frame(width: 14)
                    .accessibilityLabel(failed ? "Failed" : isUpdate ? "Update" : "Done")
                Text(verbatim: session.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                if droplet.pinnedSessionID == session.id { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                Spacer(minLength: DroppySpacing.xs)
                if !compact, let diff = droplet.turnDiffs[session.id] {
                    DiffText(diff: diff).fixedSize()
                }
                Text(end, style: .time).monospacedDigit().fixedSize()
            }
            HStack(spacing: DroppySpacing.xsm) {
                Text(verbatim: [server, summary ?? session.project].compactMap { $0 }.joined(separator: " · "))
                if compact, let diff = droplet.turnDiffs[session.id] {
                    Spacer(minLength: 0)
                    DiffText(diff: diff).fixedSize()
                }
            }
            .padding(.leading, 14 + DroppySpacing.xsm)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
        .lineLimit(1)
        .contentShape(Rectangle())
    }
}

/// Nothing running: one tile per server and how it is doing, where Agents
/// shows a tile per agent: what the agents did today, and each server as a dot.
private struct TodayPage: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext

    var body: some View {
        let today = droplet.today.day == OpenchamberDroplet.TodayStats.key(for: Date()) ? droplet.today : .init(day: "")
        VStack(alignment: .leading, spacing: 0) {
            if today.turns == 0 && today.answered == 0 {
                WidgetMessage(text: "Nothing has run today yet.")
            } else {
                HStack(alignment: .firstTextBaseline, spacing: context.isNarrow ? DroppySpacing.lg : 28) {
                    stat("\(today.turns)", today.turns == 1 ? "turn" : "turns")
                    stat(Formatting.duration(today.seconds), "agent time")
                    if !context.isNarrow {
                        stat("\(today.answered)", "answered")
                        if !today.lines.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                DiffText(diff: today.lines, size: 18)
                                label("lines")
                            }
                        }
                    }
                }
            }
            Spacer(minLength: DroppySpacing.sm)
            if !context.isNarrow {
                WeekStrip(days: droplet.days, today: today)
                Spacer(minLength: DroppySpacing.sm)
            }
            HStack(spacing: DroppySpacing.lg) {
                ForEach(droplet.servers.prefix(context.isNarrow ? 2 : 4)) { server in
                    let state = droplet.serverStates[server.id]
                    let connection = state?.connection ?? .connecting
                    let relay = connection == .live && state?.isRelayed == true ? "relay" : nil
                    let machine = droplet.machineStatus(server.id)
                    HStack(spacing: 5) {
                        Circle().fill(machine?.color ?? connection.color).frame(width: 6, height: 6)
                        if let machine {
                            // How long since it was seen gives way first, then words; the state
                            // stays, and a long name is what gets cut.
                            ViewThatFits(in: .horizontal) {
                                Text(verbatim: [server.label, machine.summary(now: Date()), relay].compactMap { $0 }.joined(separator: " · "))
                                Text(verbatim: "\(server.label) · \(machine.summary(now: nil))")
                                HStack(spacing: 0) {
                                    Text(verbatim: server.label).truncationMode(.middle)
                                    Text(verbatim: " · \(machine.word)").fixedSize()
                                }
                            }
                        } else {
                            Text(verbatim: [server.label, relay].compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    .lineLimit(1)
                    .help(machine?.sentence(machine: server.label) ?? connection.label(relayed: state?.isRelayed == true))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(server.label)
                    .accessibilityValue(machine?.sentence(machine: server.label) ?? connection.label(relayed: state?.isRelayed == true))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func stat(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(.system(size: 22, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
            label(name)
        }
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11.5))
            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
    }
}

/// The last seven days of agent time, a bar each, today in white.
private struct WeekStrip: View {
    let days: [String: OpenchamberDroplet.TodayStats]
    let today: OpenchamberDroplet.TodayStats

    var body: some View {
        let now = Date()
        let week = (0..<7).map { offset -> (label: String, seconds: TimeInterval, isToday: Bool) in
            let date = Calendar.current.date(byAdding: .day, value: offset - 6, to: now) ?? now
            let key = OpenchamberDroplet.TodayStats.key(for: date)
            let seconds = offset == 6 ? today.seconds : days[key]?.seconds ?? 0
            return (offset == 6 ? "Today" : date.formatted(.dateTime.weekday(.abbreviated)), seconds, offset == 6)
        }
        let longest = max(week.map(\.seconds).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: DroppySpacing.md) {
            ForEach(week.indices, id: \.self) { index in
                let day = week[index]
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(day.isToday ? AdaptiveColors.notchSurfacePrimaryText : AdaptiveColors.notchSurfacePrimaryText.opacity(0.22))
                        .frame(width: 18, height: max(3, 22 * day.seconds / longest))
                        .frame(height: 22, alignment: .bottom)
                    Text(verbatim: day.label)
                        .font(.system(size: 9.5, weight: day.isToday ? .semibold : .regular))
                        .foregroundStyle(day.isToday ? AdaptiveColors.notchSurfacePrimaryText : AdaptiveColors.notchSurfaceTertiaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .help("\(day.label): \(Formatting.duration(day.seconds)) of agent time")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week: \(Formatting.duration(week.map(\.seconds).reduce(0, +))) of agent time")
    }
}

/// `+42 −7`, green and red, in mono: lines a turn or a day changed.
struct DiffText: View {
    let diff: TurnDiff
    var size: CGFloat = 11

    var body: some View {
        (Text(verbatim: "+\(diff.additions)").foregroundStyle(.green)
            + Text(verbatim: " −\(diff.deletions)").foregroundStyle(.red))
            .font(.system(size: size, weight: .medium, design: .monospaced))
            .lineLimit(1)
    }
}

extension OpenchamberDroplet.ServerState {
    var isRelayed: Bool { route?.hasPrefix("Through") == true }
}

extension OpenchamberDroplet.Connection {
    func label(relayed: Bool) -> String {
        switch self {
        case .noServers: return "Not set up"
        case .offline: return "Unreachable"
        case .connecting: return "Connecting"
        case .live: return relayed ? "Connected · relay" : "Connected"
        case .failed: return "Reconnecting"
        }
    }

    /// The dot the settings and the Today page show, System Settings' colours for a network.
    var color: Color {
        switch self {
        case .live: return .green
        case .connecting, .failed: return .orange
        case .offline: return .red
        case .noServers: return .secondary
        }
    }
}

extension MachineStatus {
    /// The same dots as a server's connection; yellow for a list that may be behind.
    var color: Color {
        switch self {
        case .online: .green
        case .staleList: .yellow
        case .checking, .needsUpdate: .orange
        case .unreachable, .refused: .red
        case .hubDown: .secondary
        }
    }
}

private struct WidgetMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NoServersMessage: View {
    let droplet: OpenchamberDroplet
    let context: ShelfWidgetContext

    var body: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            WidgetMessage(text: "OpenChamber Desktop isn't set up on this Mac yet.")
            Button("Open settings") { droplet.openSettings() }
                .buttonStyle(DroppyWashPillButtonStyle(height: context.washControlSize, usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
        }
    }
}

/// The provider's icon when Droppy has one, else OpenChamber's cube.
private struct AgentMark: View {
    let provider: String
    let size: CGFloat

    var body: some View {
        if ProviderStyle.image(provider) != nil {
            ProviderIcon(provider: provider, name: provider, size: size)
        } else {
            ChamberGlyph(motion: .still, size: size)
        }
    }
}

/// The turn's calls, oldest first: white while running, green done, red
/// failed. A run going wrong shows before you read a word.
private struct CallStrip: View {
    let calls: [ToolCall]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(calls, id: \.id) { call in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(color(call.mark))
                    .frame(width: 4, height: 10)
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ mark: ToolMark) -> Color {
        switch mark {
        case .running: return AdaptiveColors.notchSurfacePrimaryText
        case .succeeded: return .green.opacity(0.85)
        case .failed: return .red.opacity(0.85)
        }
    }
}

// MARK: - Usage page

/// One ring per provider: what is left of its tightest window, in the
/// provider's colour around its icon. A click opens every window.
struct UsageRings: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: ShelfWidgetContext

    var body: some View {
        let all = droplet.usage
        let width = context.availableSize.width - context.contentInsets.leading - context.contentInsets.trailing
        let layout = RingLayout(count: all.count, width: width, compact: context.isNarrow)
        Group {
            if all.isEmpty {
                WidgetMessage(text: droplet.connection == .live ? "No plan usage from OpenChamber yet." : "OpenChamber isn't reachable.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: layout.spacing) {
                        ForEach(all) { provider in
                            RingTile(droplet: droplet, provider: provider, diameter: layout.diameter, width: layout.tileWidth)
                        }
                    }
                    .frame(minWidth: width)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .droppyScrollEdgeFade(.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if !context.isPreview { droplet.refreshUsage(ifOlderThan: 60) }
        }
    }
}

/// Keep part of the next ring visible when the row scrolls.
struct RingLayout: Equatable {
    let diameter: CGFloat
    let tileWidth: CGFloat
    let spacing: CGFloat
    let visible: Int

    init(count: Int, width: CGFloat, compact: Bool) {
        let largest: CGFloat = compact ? 50 : 62
        let smallest: CGFloat = 36
        // A tile is its ring plus room for a label under it.
        let labelRoom: CGFloat = 24
        spacing = compact ? DroppySpacing.sm : DroppySpacing.lg
        let fits = max(1, Int((width + spacing) / (smallest + labelRoom + spacing)))
        visible = max(1, min(count, fits))
        let perPage = max(1, Int(width / (largest + labelRoom + spacing)))
        tileWidth = count > fits ? max(smallest + labelRoom, (width - largest / 2) / CGFloat(perPage) - spacing)
            : min(largest + labelRoom + 16, (width + spacing) / CGFloat(visible) - spacing)
        diameter = min(largest, max(smallest, tileWidth - labelRoom))
    }
}

private struct RingTile: View {
    let droplet: OpenchamberDroplet
    let provider: ProviderQuota
    let diameter: CGFloat
    let width: CGFloat
    @State private var showsDetail = false

    var body: some View {
        let line = diameter * 0.085
        let now = Date()
        let pace = provider.pace(at: now)
        Button { showsDetail.toggle() } label: {
            VStack(spacing: DroppySpacing.xs) {
                ZStack {
                    if let left = provider.percentLeft {
                        Circle().stroke(AdaptiveColors.notchSurfacePrimaryText.opacity(0.12), lineWidth: line)
                        // What is used is the gap from twelve o'clock; the arc is what is left.
                        Circle()
                            .trim(from: 1 - left / 100, to: 1)
                            .stroke(ProviderStyle.color(provider.provider), style: StrokeStyle(lineWidth: line, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if let pace {
                            // Where the gap would end by now at an even pace: a gap past
                            // the mark is usage ahead of the clock.
                            PaceMark(length: line + 4)
                                .offset(y: -diameter / 2)
                                .rotationEffect(.degrees(pace.expected * 3.6))
                        }
                    } else {
                        // Nothing to run out of ("Unlimited", a balance): dots, no arc,
                        // spaced so a whole number of them closes the circle.
                        let around = CGFloat.pi * diameter
                        Circle().stroke(
                            AdaptiveColors.notchSurfacePrimaryText.opacity(0.32),
                            style: StrokeStyle(lineWidth: line * 0.55, lineCap: .round, dash: [0.01, around / (around / (line * 1.4)).rounded() - 0.01])
                        )
                    }
                    ProviderIcon(provider: provider.provider, name: provider.name, size: diameter * 0.46)
                }
                .frame(width: diameter, height: diameter)
                .padding(line / 2)
                Text(provider.name)
                    .font(.system(size: diameter < 48 ? 12 : 13, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(verbatim: provider.caption)
                    .font(.system(size: diameter < 48 ? 11 : 12))
                    .monospacedDigit()
                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                if let server = provider.server {
                    Text(verbatim: server)
                        .font(.system(size: 11))
                        .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if let pace {
                    Text(verbatim: pace.runsOut.map { Formatting.runsOut($0, now: now) } ?? "Lasts until reset")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(pace.runsOut == nil ? AdaptiveColors.notchSurfaceTertiaryText : Color.orange)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([provider.name, provider.server, provider.caption, pace?.runsOut.map { Formatting.runsOut($0, now: now) }].compactMap { $0 }.joined(separator: ", "))
        .hoverCard(droplet: droplet, isPresented: $showsDetail) {
            UsageDetail(droplet: droplet, provider: provider)
        }
    }
}

/// A tick across a ring or a bar, white with a dark edge so it reads on any colour.
struct PaceMark: View {
    let length: CGFloat

    var body: some View {
        Capsule()
            .fill(AdaptiveColors.notchSurfacePrimaryText)
            .frame(width: 2, height: length)
            .padding(1)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .accessibilityHidden(true)
    }
}

/// A card hanging under a view while the pointer is on either. It opens a
/// beat after the pointer arrives, so sweeping across opens nothing, and
/// closes a beat after it leaves both, so crossing the gap keeps it open.
/// The shelf stays open while it shows, or leaving the shelf for the card
/// would close the shelf under it. It is the notch's black, arrow and all:
/// the system's glass let whatever was behind the shelf show through.
/// Droppy's `.dropletPopover` cannot do this: it covers the row it grows
/// from, the row loses the pointer, and the card closes and reopens in a loop.
private struct HoverCard<Card: View>: ViewModifier {
    let droplet: OpenchamberDroplet
    @Binding var isPresented: Bool
    @ViewBuilder let card: () -> Card
    @State private var overAnchor = false
    @State private var overCard = false
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { overAnchor = $0; hoverChanged() }
            // droppykit-lint: native-popover is right here; see the type's comment.
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                card()
                    .environment(\.colorScheme, .dark)
                    .presentationBackground(Color.black)
                    .onHover { overCard = $0; hoverChanged() }
            }
            .onChange(of: isPresented) { _, shown in droplet.holdShelfOpen(shown) }
            // Gone with the card up: nothing else would let go of the shelf.
            .onDisappear {
                pending?.cancel()
                if isPresented { isPresented = false; droplet.holdShelfOpen(false) }
            }
    }

    private func hoverChanged() {
        pending?.cancel()
        let wanted = overAnchor || overCard
        guard wanted != isPresented else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(wanted ? 180 : 300))
            guard !Task.isCancelled else { return }
            isPresented = wanted
        }
    }
}

extension View {
    fileprivate func sessionPreview(_ droplet: OpenchamberDroplet, id: String) -> some View {
        modifier(SessionPreview(droplet: droplet, id: id))
    }

    fileprivate func hoverCard<Card: View>(droplet: OpenchamberDroplet, isPresented: Binding<Bool>, @ViewBuilder card: @escaping () -> Card) -> some View {
        modifier(HoverCard(droplet: droplet, isPresented: isPresented, card: card))
    }
}

private struct SessionPreview: ViewModifier {
    let droplet: OpenchamberDroplet
    let id: String
    @State private var showing = false

    func body(content: Content) -> some View {
        content.hoverCard(droplet: droplet, isPresented: $showing) {
            SessionDetail(droplet: droplet, sessionID: id)
        }
        .onChange(of: droplet.focusedSessionID) { _, _ in showing = false }
    }
}

/// More of a session than the shelf has room for, without repeating its row:
/// what you asked, what it is on now (the whole command, its thinking or the
/// words it is writing), what it said last, and how far the turn and its
/// context have gone. Each block is capped so the card stays a glance.
private struct SessionDetail: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let sessionID: String

    var body: some View {
        let activity = droplet.state.activity[sessionID] ?? SessionActivity()
        let prompt = activity.prompt?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let directory = droplet.state.sessions[sessionID]?.directory
        let command = activity.calls.last { $0.mark == .running }.flatMap { call in
            (call.detail ?? call.target).map { (Narration(call: call).verb, Formatting.shortPath($0, in: directory)) }
        }
        let writing = activity.liveText?.nilIfEmpty
        let thinking = activity.reasoning?.nilIfEmpty
        let last = writing == nil ? activity.failureMessage ?? activity.lastText : nil
        VStack(alignment: .leading, spacing: 11) {
            if droplet.presenting {
                HiddenWhilePresenting()
            } else {
                if let prompt {
                    block("You asked") {
                        Text(verbatim: String(prompt.prefix(600))).lineLimit(3)
                    }
                }
                if let command {
                    block(command.0) {
                        Text(verbatim: command.1).font(.system(size: 12, design: .monospaced)).lineLimit(6)
                    }
                } else if let writing {
                    block("Writing") {
                        AgentWords(text: writing, live: true, tail: 240).lineLimit(6)
                    }
                } else if let thinking {
                    block("Thinking") {
                        Text(Formatting.inlineMarkdown(Formatting.tail(thinking, limit: 240))).italic().lineLimit(6)
                    }
                }
                if let last {
                    block(activity.failureMessage == nil ? "Last message" : "Failed") {
                        Text(Formatting.inlineMarkdown(last)).lineLimit(5)
                    }
                }
                if prompt == nil, command == nil, writing == nil, thinking == nil, last == nil {
                    Text(verbatim: activity.narration?.sentence ?? "Nothing to show yet")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                }
            }
            footer(activity)
            if let origin = droplet.origin(ofSession: sessionID) {
                // Where it runs, and how the hub sees that machine when it cannot vouch for what is above.
                Text(verbatim: ["On \(origin.machine)", origin.status.flatMap { $0.isOutOfDate ? $0.summary(now: Date()) : nil }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .onAppear { if !droplet.presenting { droplet.lookUpTurn(forSession: sessionID) } }
    }

    private func block<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            content()
                .font(.system(size: 12.5))
                .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `12 steps · ▬ 870k of 1M tokens   compacts soon`.
    @ViewBuilder
    private func footer(_ activity: SessionActivity) -> some View {
        let window = droplet.contextWindow(forSession: sessionID)
        let share = droplet.contextShare(forSession: sessionID)
        if activity.steps > 0 || share != nil {
            HStack(spacing: DroppySpacing.sm) {
                if activity.steps > 0 {
                    Text(verbatim: activity.steps == 1 ? "1 step" : "\(activity.steps) steps")
                }
                if let tokens = activity.contextTokens, let window, let share {
                    if activity.steps > 0 { Text(verbatim: "·") }
                    ContextMeter(share: share, label: "\(Formatting.tokens(tokens)) of \(Formatting.tokens(window)) tokens", size: 11.5)
                    Spacer(minLength: DroppySpacing.sm)
                    // OpenCode compacts the context once it overflows.
                    if share >= 0.8 {
                        Text("Compacts soon").foregroundStyle(.orange)
                    }
                }
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            .lineLimit(1)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Expanded surface

/// One session over the whole shelf. Typing hands back to the focusable widget.
struct SessionFocus: View {
    @ObservedObject var droplet: OpenchamberDroplet
    @State private var showingChanges = false

    var body: some View {
        if let id = droplet.focusedSessionID ?? droplet.state.busySessionIDs.first {
            content(id)
                .onChange(of: droplet.state.activity[id]?.promptID) { _, _ in showingChanges = false }
                .onChange(of: droplet.focusedSessionID) { _, _ in showingChanges = false }
                .onChange(of: droplet.presenting) { _, _ in showingChanges = false }
                .onChange(of: droplet.turnDiffs[id]) { _, diff in if diff == nil { showingChanges = false } }
                .onAppear { if !droplet.presenting { droplet.lookUpTurn(forSession: id) } }
        } else {
            WidgetMessage(text: "Nothing to show: the session is gone.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func content(_ id: String) -> some View {
        let session = droplet.state.sessions[id]
        let activity = droplet.state.activity[id] ?? SessionActivity()
        let live = activity.liveText.flatMap { $0.isEmpty ? nil : $0 }
        let runner = Formatting.runner(of: session, model: droplet.modelName(forSession: id), server: droplet.serverLabel(forSession: id))
        let branch = session.flatMap { droplet.state.branches[$0.directory] }
        let canPreview = !droplet.presenting && activity.endedAt != nil && activity.promptID != nil
        let undo = droplet.actions[.undo(id)]
        return VStack(alignment: .leading, spacing: DroppySpacing.md) {
            HStack(spacing: DroppySpacing.smd) {
                AgentMark(provider: session?.providerID ?? "", size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session?.title ?? "Session")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    HStack(spacing: 0) {
                        // Who runs it keeps its room, then the branch; the project gives way
                        // first, and its spaces go with it.
                        Text(verbatim: runner).layoutPriority(2)
                        if let project = session?.project {
                            Text(verbatim: " · \(project)")
                        }
                        if let branch {
                            (Text(verbatim: " · ") + Text(Image(systemName: "arrow.triangle.branch")) + Text(verbatim: " \(branch)"))
                                .layoutPriority(1)
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                }
                .lineLimit(1)
                StaleMark(droplet: droplet, sessionID: id)
                Spacer(minLength: DroppySpacing.md)
                if let run = droplet.autoRuns[id] {
                    AutoRunBadge(droplet: droplet, run: run)
                }
                if let end = activity.endedAt, !activity.isBusy {
                    Text(end, style: .time)
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(activity.failedAt != nil ? Color.red : session?.isLead == true ? .blue : .green)
                } else {
                    ElapsedText(since: activity.busySince, size: 13)
                }
                if activity.isBusy {
                    let stop = droplet.actions[.stop(id)]
                    Button(stop == .failed ? "Retry stop" : stop == .sending ? "Stopping…" : "Stop") { droplet.interrupt(sessionID: id) }
                        .buttonStyle(DroppyQuietButtonStyle(size: .small, destructive: true))
                        .disabled(stop == .sending)
                }
                let pinned = droplet.pinnedSessionID == id
                Button { droplet.togglePin(id) } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(DroppyCircleButtonStyle(size: 20))
                .help(pinned ? "Unpin session" : "Pin session")
                .accessibilityLabel(pinned ? "Unpin session" : "Pin session")
                Button { droplet.openSession(id) } label: {
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(DroppyCircleButtonStyle(size: 20))
                .help("Open in OpenChamber")
                .accessibilityLabel("Open in OpenChamber")
                Button { droplet.closeFocus() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(DroppyCircleButtonStyle(size: 20))
                .help("Close")
                .accessibilityLabel("Close")
            }

            Group {
                if canPreview, showingChanges, let prompt = activity.promptID {
                    DiffPreview(droplet: droplet, id: id, prompt: prompt)
                        .id(prompt)
                        .transition(DroppyTransition.element)
                } else {
                    HStack(alignment: .top, spacing: DroppySpacing.lg) {
                        StepList(calls: activity.calls, steps: activity.steps, hidesObjects: droplet.presenting)
                            .frame(width: 190, alignment: .topLeading)
                        if droplet.presenting {
                            HiddenWhilePresenting().frame(maxWidth: .infinity, alignment: .topLeading)
                        } else {
                            ScrollView {
                                AgentWords(text: activity.failureMessage ?? live ?? activity.lastText ?? "", live: live != nil, tail: nil)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                                    .lineSpacing(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .defaultScrollAnchor(live == nil ? .top : .bottom)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            HStack(spacing: DroppySpacing.md) {
                if canPreview {
                    Button(showingChanges ? "Back to result" : "Changes") { showingChanges.toggle() }
                        .buttonStyle(DroppyQuietButtonStyle(size: .small))
                }
                if let diff = droplet.turnDiffs[id] {
                    HStack(spacing: 4) {
                        DiffText(diff: diff, size: 12)
                        Text(verbatim: diff.files == 1 ? "in 1 file" : "in \(diff.files) files")
                            .font(.system(size: 12))
                            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    }
                    .fixedSize()
                    if activity.finishedAt != nil, activity.promptID != nil {
                        Button { droplet.undoTurn(id, endingAt: activity.finishedAt) } label: {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(DroppyCircleButtonStyle(size: 20))
                        .disabled(undo == .sending || droplet.actions[.message(id)] == .sending)
                        .help("Undo this turn")
                        .accessibilityLabel("Undo this turn")
                    }
                }
                if let share = droplet.contextShare(forSession: id) {
                    ContextMeter(share: share)
                }
                Spacer(minLength: DroppySpacing.sm)
                if let status = undo ?? droplet.actions[.message(id)] {
                    Text(undo == .sending ? "Undoing…" : status.rawValue)
                        .font(.system(size: 12)).foregroundStyle(status == .failed ? Color.red : .secondary)
                }
                if activity.isBusy { replyButton(id) }
            }
            if !activity.isBusy {
                HStack(spacing: DroppySpacing.sm) {
                    ForEach(Array(droplet.quickReplies(for: id, reviewing: showingChanges).enumerated()), id: \.offset) { _, text in
                        Button(text) { droplet.send(text, to: id, replyingTo: activity.endedAt) }
                            .buttonStyle(DroppyQuietButtonStyle(size: .small))
                            .disabled(droplet.actions[.message(id)] == .sending)
                            .help(text)
                    }
                    Spacer(minLength: 0)
                    replyButton(id)
                }
                .lineLimit(1)
                .disabled(undo == .sending)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func replyButton(_ id: String) -> some View {
        if droplet.presenting {
            Button("Reply in OpenChamber") { droplet.openSession(id) }
                .buttonStyle(DroppyAccentButtonStyle(color: .orange, size: .small))
        } else {
            Button(droplet.state.question(for: id) == nil ? "Reply" : "Answer…") { droplet.compose(to: id) }
                .buttonStyle(DroppyAccentButtonStyle(color: .orange, size: .small))
                .disabled(droplet.state.sessions[id] == nil || droplet.actions[.message(id)] == .sending)
        }
    }
}

private struct DiffPreview: View {
    let droplet: OpenchamberDroplet
    let id: String
    let prompt: String
    @State private var files: [FileChange]?
    @State private var selected = 0
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let files, files.indices.contains(selected) {
                HStack(alignment: .top, spacing: DroppySpacing.md) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DroppySpacing.xs) {
                            ForEach(files.indices, id: \.self) { index in
                                fileButton(files[index], index: index)
                            }
                        }
                    }
                    .frame(width: 190)
                    patch(files[selected]).id(selected)
                }
            } else if failed {
                HStack {
                    Text("Couldn’t load changes.").foregroundStyle(.red)
                    Button("Retry") { attempt += 1 }.buttonStyle(DroppyQuietButtonStyle(size: .small))
                }
            } else {
                WidgetMessage(text: files == nil ? "Loading changes…" : "No file changes in this turn.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: attempt) {
            failed = false
            do {
                let changes = try await droplet.changes(for: id, prompt: prompt)
                if !Task.isCancelled { files = changes }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func fileButton(_ file: FileChange, index: Int) -> some View {
        Button { selected = index } label: {
            HStack(spacing: DroppySpacing.xs) {
                Text(verbatim: file.path)
                    .font(.system(size: 12, weight: index == selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                DiffText(diff: TurnDiff(files: 1, additions: file.additions, deletions: file.deletions)).fixedSize()
            }
            .padding(DroppySpacing.xsm)
            .background(index == selected ? AdaptiveColors.notchSurfaceCardFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: DroppyRadius.small, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == selected ? .isSelected : [])
        .help(file.path)
    }

    private func patch(_ file: FileChange) -> some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 2) {
                if file.patch.isEmpty {
                    Text("No text preview available.")
                } else {
                    let lines = file.patch.split(separator: "\n", omittingEmptySubsequences: false)
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        Text(verbatim: String(line))
                            .fixedSize()
                            .foregroundStyle(line.hasPrefix("+") ? Color.green : line.hasPrefix("-") ? .red
                                             : line.hasPrefix("@@") ? .cyan : AdaptiveColors.notchSurfaceSecondaryText)
                    }
                }
                if file.truncated { Text("Partial patch · Open ↗ for more").foregroundStyle(.orange) }
            }
            .font(.system(size: 11.5, design: .monospaced))
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A turn's calls, oldest first, each with how it went: a dot while running,
/// a check or a cross once over, in the past tense.
private struct StepList: View {
    let calls: [ToolCall]
    let steps: Int
    /// Presentation mode: verbs, no commands or files.
    var hidesObjects = false

    var body: some View {
        if calls.isEmpty {
            WidgetMessage(text: "No steps this turn yet.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if steps > calls.count {
                        Text(verbatim: "\(steps - calls.count) earlier steps")
                            .font(.system(size: 11))
                            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                    }
                    ForEach(calls, id: \.id) { call in
                        let narration = Narration(call: call)
                        let running = call.mark == .running
                        HStack(spacing: 7) {
                            Group {
                                switch call.mark {
                                case .running: Circle().fill(AdaptiveColors.notchSurfacePrimaryText).frame(width: 6, height: 6)
                                case .succeeded: Image(systemName: "checkmark").foregroundStyle(.green)
                                case .failed: Image(systemName: "xmark").foregroundStyle(.red)
                                }
                            }
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 12)
                            (Text(running ? narration.verb : narration.pastVerb).fontWeight(.medium)
                                + Text(verbatim: hidesObjects ? "" : narration.object.map { " " + $0 } ?? ""))
                                .foregroundStyle(running ? AdaptiveColors.notchSurfacePrimaryText : AdaptiveColors.notchSurfaceSecondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(.system(size: 12))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}

/// Every window of one provider, like Agents' usage card.
private struct UsageDetail: View {
    let droplet: OpenchamberDroplet
    let provider: ProviderQuota

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ProviderIcon(provider: provider.provider, name: provider.name, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name).font(.system(size: 15, weight: .semibold))
                        let detail = [provider.plan, provider.server].compactMap { $0 }.joined(separator: " · ")
                        if !detail.isEmpty {
                            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    Button { droplet.refreshUsage(ifOlderThan: 0) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Refresh")
                }
                // A machine the hub cannot hear keeps the numbers of its last read.
                if let serverID = provider.serverID, let machine = droplet.machineStatus(serverID), machine.isUnheard {
                    let read = droplet.serverStates[serverID]?.usageFetchedAt
                    Text(verbatim: [read.map { "As of \($0.formatted(date: .omitted, time: .shortened))" }, machine.summary(now: timeline.date)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                ForEach(provider.windows) { window in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: DroppySpacing.sm) {
                            Text(Formatting.windowLabel(window, in: provider)).font(.system(size: 14))
                            Spacer(minLength: 12)
                            Text(Formatting.resetText(window.resetAt, now: timeline.date))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Text(verbatim: window.usedPercent.map { "\(Int($0.rounded()))%" } ?? window.valueLabel ?? "–")
                                .font(.system(size: 14, weight: .semibold))
                                .monospacedDigit()
                        }
                        let pace = window.pace(at: timeline.date)
                        if window.usedPercent != nil {
                            UsageBar(percent: window.usedPercent, color: ProviderStyle.color(provider.provider), expected: pace?.expected)
                        }
                        if let runsOut = pace?.runsOut {
                            Text(Formatting.runsOut(runsOut, now: timeline.date))
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(16)
            .frame(width: 340)
        }
    }
}

private struct UsageBar: View {
    let percent: Double?
    let color: Color
    /// Where usage would be by now at an even pace, marked across the bar.
    var expected: Double? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: max(6, proxy.size.width * min(1, max(0, (percent ?? 0) / 100))))
                if let expected {
                    PaceMark(length: 10)
                        .position(x: proxy.size.width * min(1, max(0, expected / 100)), y: proxy.size.height / 2)
                }
            }
        }
        .frame(height: 6)
    }
}

/// Colours and icons per provider. The icons are the ones Droppy ships for its
/// own Agents droplet, read from Droppy's bundle since the droplet runs in it;
/// in the harness they are absent and a monogram stands in.
@MainActor
enum ProviderStyle {
    private static var images: [String: NSImage] = [:]

    nonisolated static func key(_ provider: String) -> String? {
        let id = provider.lowercased()
        if id.contains("claude") || id.contains("anthropic") { return "claude" }
        if id.contains("codex") || id.contains("openai") || id.contains("chatgpt") { return "codex" }
        if id.contains("cursor") { return "cursor" }
        if id.contains("opencode") { return "opencode" }
        if id.contains("antigravity") { return "antigravity" }
        return nil
    }

    /// What Agents calls the agent: the product, not the provider id.
    nonisolated static func displayName(_ provider: String) -> String {
        let id = provider.lowercased()
        switch key(provider) {
        case "claude": return "Claude"
        case "codex": return id.contains("codex") ? "Codex" : "OpenAI"
        case "opencode": return "OpenCode"
        case "cursor": return "Cursor"
        case "antigravity": return "Antigravity"
        default: break
        }
        switch id {
        case "": return "OpenChamber"
        case "google", "google-vertex": return "Gemini"
        case "github-copilot": return "Copilot"
        default: return provider.prefix(1).uppercased() + provider.dropFirst()
        }
    }

    static func color(_ provider: String) -> Color {
        switch key(provider) {
        case "claude": return Color(red: 0.88, green: 0.54, blue: 0.36)
        case "codex": return Color(red: 0.36, green: 0.56, blue: 0.97)
        case "antigravity": return Color(red: 0.38, green: 0.62, blue: 1)
        default: return AdaptiveColors.notchSurfacePrimaryText.opacity(0.85)
        }
    }

    static func image(_ provider: String) -> NSImage? {
        guard let key = key(provider) else { return nil }
        if let cached = images[key] { return cached }
        let image = Bundle.main
            .url(forResource: "ai-assistant-\(key)", withExtension: "png", subdirectory: "ExtensionMedia")
            .flatMap(NSImage.init(contentsOf:))
        images[key] = image
        return image
    }
}

private struct ProviderIcon: View {
    let provider: String
    let name: String
    let size: CGFloat

    var body: some View {
        // A plate under a mark that would vanish on the notch's black: OpenCode's
        // black square, and the monogram of a provider Droppy has no icon for.
        let plate = AdaptiveColors.notchSurfacePrimaryText.opacity(0.16)
        if let image = ProviderStyle.image(provider) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .background(ProviderStyle.key(provider) == "opencode" ? plate : .clear)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            Text(verbatim: String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                .foregroundStyle(ProviderStyle.color(provider))
                .frame(width: size, height: size)
                .background(plate, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        }
    }
}

// MARK: - HUD

/// The strip: glyph at the left edge, the tool at the right, nothing under
/// the camera in between.
struct PermissionStrip: View {
    let action: String

    var body: some View {
        let verb = Formatting.permissionVerb(action)
        HStack(spacing: 0) {
            ChamberGlyph(motion: .waiting, size: DroppyLiveActivityMetrics.iconSize, isAnimating: false)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Image(systemName: "hand.raised.fill").font(.system(size: DroppyLiveActivityMetrics.labelFontSize - 2, weight: .semibold))
                Text(verbatim: verb.prefix(1).uppercased() + verb.dropFirst())
                    .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
            }
            .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A turn's notice in the strip: OpenChamber's cube at the left edge, what
/// happened at the right, nothing under the camera.
struct NoticeStrip: View {
    let motion: ChamberGlyphMotion
    let symbol: String
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: 0) {
            ChamberGlyph(motion: motion, size: DroppyLiveActivityMetrics.iconSize, isAnimating: false)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: DroppyLiveActivityMetrics.labelFontSize - 2, weight: .semibold))
                Text(verbatim: label).font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
            }
            .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A button on a notice card. Only decisions get one; opening is the ↗.
struct NoticeAction {
    enum Role { case accent, quiet, destructive }
    let title: String
    let role: Role
    let run: @MainActor () -> Void
}

/// Every card on the notch, laid out like Droppy's own battery and AirPods
/// cards: whose it is and what happened up top (the agent's icon with a
/// badge, the session, the state in its colour), then what it said or wants,
/// then the decision, if there is one.
struct NoticeCard: View {
    enum Style { case text, code, question, done, update }

    static var islandContentWidth: CGFloat {
        let insets = DroppyShellMetrics.expandedHUDContentInsets(usesNotchStyle: false)
        return DroppyLiveActivityMetrics.interactiveIslandWidth - insets.leading - insets.trailing
    }

    static func doneHeight(detail: String?, hasReplies: Bool, presenting: Bool) -> CGFloat {
        let headerAndActions: CGFloat = 60 + (hasReplies ? 44 : 0)
        guard let detail else { return headerAndActions }
        if presenting { return headerAndActions + DroppySpacing.md + 16 }
        // The island is the narrowest card. Reserve at most five lines, even for a long report.
        let bounds = (String(detail.prefix(512)) as NSString).boundingRect(
            with: CGSize(width: islandContentWidth, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
            attributes: [.font: NSFont.systemFont(ofSize: 13)]
        )
        return headerAndActions + DroppySpacing.md + min(80, ceil(bounds.height))
    }

    @ObservedObject var droplet: OpenchamberDroplet
    var action: OpenchamberDroplet.Action? = nil
    let provider: String
    let symbol: String
    let tint: Color
    let title: String
    let status: String
    let meta: String
    /// What the turn changed, after the status.
    var diff: TurnDiff? = nil
    let detail: String?
    let style: Style
    var actions: [NoticeAction] = []
    var question: PendingForm? = nil
    var questionButtons: QuestionButtons? = nil
    var permission: PendingPermission? = nil
    /// Set when the turn can be undone: a ↺ beside the ↗.
    var onUndo: (@MainActor () -> Void)? = nil
    /// Nil when there is no session to open.
    let onOpen: (@MainActor () -> Void)?

    var body: some View {
        let result = style == .done || style == .update
        let feedback = action.flatMap { action in
            if case let .message(id) = action, onUndo != nil, let undo = droplet.actions[.undo(id)] { return undo }
            return droplet.actions[action]
        }
        let summary = (Text(verbatim: feedback?.rawValue ?? status).fontWeight(.semibold).foregroundStyle(feedback == .failed ? .red : tint)
            + diffText
            + Text(verbatim: meta.isEmpty ? "" : " · \(meta)").foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText))
            .font(.system(size: result ? 12 : 11))
            .monospacedDigit()
            .lineLimit(1)
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            HStack(spacing: DroppySpacing.smd) {
                ZStack(alignment: .bottomTrailing) {
                    AgentMark(provider: provider, size: result ? 32 : 28)
                    // A black ring of fill, not a stroke, parts the badge from the icon.
                    ZStack {
                        Circle().fill(Color.black).frame(width: 16, height: 16)
                        Circle().fill(tint).frame(width: 12, height: 12)
                        Image(systemName: symbol).font(.system(size: 7, weight: .heavy)).foregroundStyle(Color.black)
                    }
                    .offset(x: 5, y: 5)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: question.map(droplet.state.questionSource) ?? title)
                        .font(.system(size: result ? 15 : 13, weight: .semibold))
                        .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                        .lineLimit(result ? 2 : 1)
                    if !result { summary }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if result, case let .message(id) = action, !droplet.presenting {
                    Button { droplet.compose(to: id) } label: {
                        Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(DroppyCircleButtonStyle(size: 24))
                    .disabled(feedback == .sending || droplet.draft != nil)
                    .help("Reply from the shelf")
                    .accessibilityLabel("Reply from the shelf")
                }
                if let onUndo {
                    Button(action: onUndo) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(DroppyCircleButtonStyle(size: result ? 24 : 20))
                    .disabled(feedback == .sending)
                    .help("Undo this turn")
                    .accessibilityLabel("Undo this turn")
                }
                if let onOpen {
                    Button(action: onOpen) {
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(DroppyCircleButtonStyle(size: result ? 24 : 20))
                    .help("Open in OpenChamber")
                    .accessibilityLabel("Open in OpenChamber")
                }
            }
            if result { summary }
            if droplet.presenting, detail != nil {
                HiddenWhilePresenting()
            } else if let detail {
                // A command or an error is shown as is: its backticks and asterisks are its own.
                Text(style == .code ? AttributedString(detail) : Formatting.inlineMarkdown(detail))
                    .font(style == .code ? .system(size: 11, design: .monospaced) : .system(size: result ? 13 : 12))
                    .foregroundStyle(style == .question ? AdaptiveColors.notchSurfacePrimaryText : AdaptiveColors.notchSurfaceSecondaryText)
                    .lineLimit(result ? 5 : 2)
                    .truncationMode(style == .code ? .middle : .tail)
                    .fixedSize(horizontal: false, vertical: !result)
            }
            if let questionButtons {
                Group {
                    if droplet.presenting, let onOpen {
                        Button("Open in OpenChamber", action: onOpen)
                            .buttonStyle(DroppyQuietButtonStyle(size: .small))
                    } else {
                        questionButtons.disabled(feedback == .sending || feedback?.succeeded == true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            } else if !actions.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: DroppySpacing.xsm) {
                    NoticeActions(actions: actions)
                    if let permission, droplet.autoRuns[permission.sessionID] == nil {
                        DropletOptionsButton("More permission options") {
                            [DropletLiquidMenuItem(title: "Let it run for 15 minutes", systemImage: "timer") {
                                droplet.letRun(permission)
                            }]
                        }
                    }
                }
                .disabled(feedback == .sending || feedback?.succeeded == true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// ` · +42 −7 in 3 files`.
    private var diffText: Text {
        guard let diff else { return Text(verbatim: "") }
        let tertiary = AdaptiveColors.notchSurfaceTertiaryText
        return Text(verbatim: " · ").foregroundStyle(tertiary)
            + Text(verbatim: "+\(diff.additions)").foregroundStyle(.green)
            + Text(verbatim: " −\(diff.deletions)").foregroundStyle(.red)
            + Text(verbatim: diff.files == 1 ? " in 1 file" : " in \(diff.files) files").foregroundStyle(tertiary)
    }
}

/// Listening, in the strip: the session's mascot at the left edge, a red dot at the right.
struct VoiceStrip: View {
    @ObservedObject var droplet: OpenchamberDroplet

    var body: some View {
        let provider = droplet.voiceSessionID.flatMap { droplet.state.sessions[$0]?.providerID } ?? ""
        HStack(spacing: 0) {
            if let mascot = AgentMascot.Kind(provider: provider) {
                AgentMascot(kind: mascot, isAnimating: false)
            } else {
                ChamberGlyph(motion: .still)
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text("Listening").font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
            }
            .foregroundStyle(.red)
        }
        .frame(maxWidth: .infinity)
    }
}

/// What you are saying, as it is heard, and where it goes.
struct VoiceCard: View {
    @ObservedObject var droplet: OpenchamberDroplet

    var body: some View {
        let id = droplet.voiceSessionID
        let session = id.flatMap { droplet.state.sessions[$0] }
        let (heard, title, prompt): (String, String, String) = switch droplet.voice {
        case let .listening(_, text): (text, "To \(session?.title ?? "a session")", "Say what the session should do…")
        case let .starting(directory, _, text):
            (text, "New session in \((directory as NSString).lastPathComponent)", "Say what the new session should do…")
        case .idle: ("", "", "")
        }
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            HStack(spacing: DroppySpacing.smd) {
                AgentMark(provider: session?.providerID ?? "", size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    (Text("Listening").fontWeight(.semibold).foregroundStyle(.red)
                        + Text(verbatim: " · press the shortcut again to send").foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText))
                        .font(.system(size: 11))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            if droplet.presenting {
                HiddenWhilePresenting()
            } else {
                Text(verbatim: heard.isEmpty ? prompt : Formatting.tail(heard, limit: 140))
                    .font(.system(size: 13))
                    .foregroundStyle(heard.isEmpty ? AdaptiveColors.notchSurfaceTertiaryText : AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            NoticeActions(actions: [
                NoticeAction(title: "Send", role: .accent) { droplet.sendVoice() },
                NoticeAction(title: "Cancel", role: .quiet) { droplet.cancelVoice() },
            ])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Everything that happened while you were away, a row a session, and the
/// one thing worth doing first.
struct AwayCard: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let minutes: Int
    let ended: [OpenchamberDroplet.AwayEntry]
    let waiting: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.sm) {
            HStack {
                Text("While you were away")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                Spacer(minLength: DroppySpacing.sm)
                Text(verbatim: Formatting.duration(TimeInterval(minutes * 60)))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            }
            VStack(alignment: .leading, spacing: DroppySpacing.xsm) {
                ForEach(waiting.prefix(4), id: \.self) { id in
                    row(symbol: "hand.raised.fill", tint: .orange, title: droplet.state.sessions[id]?.title ?? "A session",
                        line: droplet.state.permissions.first { $0.sessionID == id }
                            .map { "waits to \(Formatting.permissionVerb($0.action))" } ?? "has a question", diff: nil)
                }
                ForEach(ended.prefix(max(0, 4 - waiting.count)), id: \.sessionID) { entry in
                    row(symbol: entry.failed ? "xmark" : entry.isUpdate ? "bubble.left.fill" : "checkmark",
                        tint: entry.failed ? .red : entry.isUpdate ? .blue : .green, title: entry.title,
                        line: droplet.presenting ? nil : entry.headline, diff: entry.diff)
                }
            }
            Spacer(minLength: 0)
            NoticeActions(actions: [
                waiting.first.map { id in NoticeAction(title: "Review the request", role: .accent) { droplet.openSession(id) } }
                    ?? NoticeAction(title: "Open the last one", role: .quiet) { if let id = ended.first?.sessionID { droplet.openSession(id) } },
            ])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(symbol: String, tint: Color, title: String, line: String?, diff: TurnDiff?) -> some View {
        HStack(spacing: DroppySpacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 14)
            (Text(verbatim: title).fontWeight(.semibold).foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                + Text(verbatim: line.map { " — \($0)" } ?? "").foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText))
                .font(.system(size: 12))
                .lineLimit(1)
            Spacer(minLength: DroppySpacing.sm)
            if let diff, !diff.isEmpty { DiffText(diff: diff, size: 11).fixedSize() }
        }
    }
}

/// What stands in for a command or a message in presentation mode.
struct HiddenWhilePresenting: View {
    var body: some View {
        Label("Hidden while presenting", systemImage: "eye.slash")
            .font(.system(size: 12))
            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            .lineLimit(1)
    }
}

/// Droppy asks for the HUD height before SwiftUI gets a proposed width.
struct QuestionButtons: View {
    let rows: [[NoticeAction]]
    let editor: NoticeAction

    init(_ actions: (options: [NoticeAction], editor: NoticeAction), presenting: Bool) {
        editor = actions.editor
        rows = presenting ? [] : Self.wrap(actions.options)
    }

    var height: CGFloat { 108 + CGFloat(max(0, rows.count - 1)) * (32 + DroppySpacing.xsm) }

    private static func wrap(_ actions: [NoticeAction]) -> [[NoticeAction]] {
        let width = NoticeCard.islandContentWidth
        var remaining: CGFloat = 0
        var rows: [[NoticeAction]] = []
        for action in actions {
            // DroppyKit's small glass pills use 12 pt semibold with 12 pt at each end.
            let label = (action.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)])
            let button = ceil(label.width) + 24
            guard button <= width else { return [] }
            if button > remaining {
                guard rows.count < 3 else { return [] }
                rows.append([])
                remaining = width
            }
            rows[rows.count - 1].append(action)
            remaining -= button + DroppySpacing.xsm
        }
        return rows
    }

    var body: some View {
        ViewThatFits {
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: DroppySpacing.xsm) {
                    ForEach(rows.indices, id: \.self) { index in
                        NoticeActions(actions: rows[index])
                    }
                }
                .fixedSize()
            }
            NoticeActions(actions: [editor])
        }
    }
}

private struct WidgetAnswers: View {
    let actions: [NoticeAction]
    let context: ShelfWidgetContext

    var body: some View {
        HStack(spacing: DroppySpacing.xsm) {
            ForEach(actions.indices, id: \.self) { index in
                let action = actions[index]
                Button(action.title, action: action.run)
                    .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.row,
                        tone: action.role == .accent ? .accent(.orange) : .neutral,
                        usesAdaptiveForegrounds: context.usesAdaptiveForegrounds))
                    .lineLimit(1)
            }
        }
    }
}

/// A card's decisions in a row, leading, the way Droppy's own cards lay them out.
struct NoticeActions: View {
    let actions: [NoticeAction]

    var body: some View {
        HStack(spacing: DroppySpacing.xsm) {
            ForEach(actions.indices, id: \.self) { index in
                let action = actions[index]
                Group {
                    switch action.role {
                    case .accent:
                        Button(action.title, action: action.run).buttonStyle(DroppyAccentButtonStyle(color: .orange, size: .small))
                    case .quiet:
                        Button(action.title, action: action.run).buttonStyle(DroppyQuietButtonStyle(size: .small))
                    case .destructive:
                        Button(action.title, action: action.run).buttonStyle(DroppyQuietButtonStyle(size: .small, destructive: true))
                    }
                }
                .help(action.title)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}

struct UsageStrip: View {
    let provider: String
    let percent: Double
    let label: String

    var body: some View {
        HStack(spacing: 0) {
            ProviderIcon(provider: provider, name: label, size: DroppyLiveActivityMetrics.iconSize + 2)
            Spacer(minLength: 0)
            Text(verbatim: "\(Int(percent))%")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Formatting.usageColor(percent))
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Command Center

/// The Command Center tile: where things stand when it is small, the sessions
/// that need you or run when it has room for rows.
struct SessionsTile: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: DropletCommandCenterTileContext

    var body: some View {
        // Hidden, the clock needs no second hand.
        TimelineView(.periodic(from: .now, by: context.isLive ? 1 : 60)) { timeline in
            switch context.size {
            case .large, .hero:
                DropletCommandCenterListTile(
                    title: droplet.standing(at: timeline.date, short: context.size == .large), systemImage: "cube", items: items(at: timeline.date),
                    emptyText: droplet.servers.isEmpty ? "No servers found" : "Nothing running",
                    accentColor: tint ?? AdaptiveColors.selectionBlueAuto, isEditing: context.isEditing,
                    headerActionSymbol: "ellipsis", onHeaderAction: context.openDetail
                ) { id in
                    droplet.openSession(id)
                    context.dismissPanel()
                }
            default:
                DropletCommandCenterActionTile(
                    title: "OpenChamber", subtitle: droplet.standing(at: timeline.date, short: true), systemImage: "cube", accentColor: tint,
                    target: context.target, isEditing: context.isEditing, action: context.openDetail
                )
            }
        }
    }

    /// Nil when there is nothing to look at.
    private var tint: Color? {
        switch droplet.phase {
        case .waiting: .orange
        case .failed: .red
        case .idle: nil
        case .working, .retrying, .finishing: AdaptiveColors.selectionBlueAuto
        }
    }

    /// The four rows a tile two cells tall has room for.
    private func items(at now: Date) -> [DropletCommandCenterListItem] {
        let state = droplet.state
        let waiting = Set(state.waitingSessionIDs)
        return state.liveSessionIDs.prefix(4).map { id in
            let needsYou = waiting.contains(id)
            let elapsed = state.activity[id]?.busySince.map { Formatting.elapsed(now.timeIntervalSince($0)) }
            return DropletCommandCenterListItem(
                id: id, title: state.sessions[id]?.title ?? "Session",
                // A 2x2 row is all title.
                trailingText: context.size == .hero ? (needsYou ? "Needs you" : elapsed) : nil,
                systemImage: needsYou ? "hand.raised.fill" : "play.fill", isSelected: needsYou
            )
        }
    }
}

/// What the tile opens: the sessions with your tightest usage window.
struct SessionsDetail: View {
    @ObservedObject var droplet: OpenchamberDroplet
    let context: DropletCommandCenterDetailContext

    var body: some View {
        let state = droplet.state
        let waiting = Set(state.waitingSessionIDs)
        VStack(alignment: .leading, spacing: DroppySpacing.xs) {
            Text(verbatim: droplet.standing(at: Date()))
                .font(.system(size: 13, weight: .semibold))
            ForEach(state.liveSessionIDs.prefix(5), id: \.self) { id in
                Button {
                    droplet.openSession(id)
                    context.dismissPanel()
                } label: {
                    HStack(spacing: DroppySpacing.xsm) {
                        Text(state.sessions[id]?.title ?? "Session").lineLimit(1)
                        if waiting.contains(id) {
                            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                        }
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 13))
            }
            if let (provider, window) = droplet.usage.compactMap({ p in p.tightest.map { (p, $0) } }).first {
                // Left, not used, the number the Usage page puts under its rings.
                let label = Formatting.windowLabel(window, in: provider)
                let left = window.usedPercent.map { "\(Int((100 - $0).rounded()))% left" } ?? window.valueLabel ?? "–"
                Text(verbatim: "\(provider.name) \(label.prefix(1).lowercased() + label.dropFirst()) · \(left)")
                    .font(.system(size: 12))
                    .foregroundStyle(AdaptiveColors.secondaryTextAuto)
            }
        }
        .foregroundStyle(AdaptiveColors.primaryTextAuto)
        // The Command Center's detail brings no inset of its own.
        .padding(.horizontal, DroppySpacing.mdl)
        .padding(.vertical, DroppySpacing.xs)
        .frame(minWidth: 260, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Settings pane

struct OpenchamberSettings: View {
    @ObservedObject var droplet: OpenchamberDroplet

    var body: some View {
        DropletSettingsPane {
            DropletSettingsSection {
                settingsSectionHeader("Servers")
            } content: {
                DropletSettingsCard {
                    ForEach(droplet.servers) { server in
                        let connection = droplet.serverStates[server.id]?.connection ?? .connecting
                        let machine = droplet.machineStatus(server.id)
                        DropletControlRow(title: server.label, infoTip: tip(for: server)) {
                            // A dot and a word, the way System Settings shows a network's state.
                            HStack(spacing: DroppySpacing.xsm) {
                                Circle().fill(machine?.color ?? connection.color).frame(width: 7, height: 7)
                                Text(verbatim: machine?.summary(now: Date()) ?? connection.label(relayed: droplet.serverStates[server.id]?.isRelayed == true))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    DropletControlRow(
                        title: droplet.servers.isEmpty ? "No servers found" : "From OpenChamber Desktop",
                        infoTip: "The servers and tokens OpenChamber Desktop already uses, read from ~/.config/openchamber. A host is reached at its own address first and through OpenChamber's relay when that does not answer."
                    ) {
                        Button("Reload") { droplet.reloadServers() }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Show a card when")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "A session needs you",
                        subtitle: "Allow once or reject from the notch. Always stays in the shelf widget.",
                        isOn: preference("permissionCards", value: droplet.showsPermissionCards)
                    )
                    DropletToggleRow(
                        title: "A session asks a question",
                        subtitle: "Pick an option on the card or answer on the shelf.",
                        isOn: preference("questionCards", value: droplet.showsQuestionCards)
                    )
                    DropletToggleRow(
                        title: "A turn ends",
                        subtitle: "The session's last message, or a lead's reply. Not while OpenChamber is in front.",
                        isOn: preference("doneCards", value: droplet.showsDoneCards)
                    )
                    DropletToggleRow(
                        title: "A turn fails",
                        subtitle: "The error OpenCode reported.",
                        isOn: preference("failureCards", value: droplet.showsFailureCards)
                    )
                    DropletToggleRow(
                        title: "A session looks stuck",
                        subtitle: "Five minutes without a sound, one command running ten, or the same call failing three times. Stop it from the card, or let it be.",
                        isOn: preference("stuckCards", value: droplet.showsStuckCards)
                    )
                    DropletToggleRow(
                        title: "There is other news",
                        subtitle: "A pull request merges or its checks fail, a workflow ends, a scheduled run fails, or a session switches account or model. Not while OpenChamber is in front.",
                        isOn: preference("newsCards", value: droplet.showsNewsCards)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Quick replies")
            } content: {
                DropletSettingsCard {
                    ForEach(0..<3, id: \.self) { index in
                        DropletControlRow(
                            title: ["First", "Second", "Third"][index],
                            infoTip: index == 0 ? "The defaults below are for file changes. They adapt after failures and replies without changes. Edit a slot to use your own words every time, or clear it to hide it." : nil
                        ) {
                            TextField("", text: quickReply(index), prompt: Text(OpenchamberDroplet.defaultQuickReplies[index]))
                                .dropletGlassTextField()
                                .frame(maxWidth: 220)
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Voice")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Talk to a session",
                        infoTip: "Bind “Talk to the OpenChamber session that needs you” under Droppy's Shortcuts. Press it, say what the session should do, press it again to send. It goes to the session open over the shelf, else the one that needs you, else the one that finished last. Speech is recognized on this Mac when it can be."
                    ) {
                        if droplet.voiceIsReady {
                            Text("Ready").foregroundStyle(.secondary)
                        } else {
                            Button("Allow microphone") { Task { await droplet.requestVoicePermissions() } }
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("When you come back")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Sum up what happened while you were away",
                        subtitle: "After the screen locks or sleeps, or ten minutes without input: one card with what finished and what waits on you.",
                        isOn: preference("awayRecap", value: droplet.recapsAway)
                    )
                    DropletToggleRow(
                        title: "Write each turn's headline with the server's small model",
                        subtitle: "Eight words from the model OpenCode uses for titles. Off, the headline is the first sentence of the message.",
                        isOn: preference("awayHeadlines", value: droplet.writesHeadlines)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Privacy")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Offer to send errors I copy",
                        subtitle: "When what you copy reads like a stack trace or a compiler error, a card offers it to the session it most likely belongs to. Nothing is sent until you press Send, and nothing is kept.",
                        isOn: Binding(get: { droplet.offersCopiedErrors }, set: { droplet.setOffersCopiedErrors($0) })
                    )
                    DropletToggleRow(
                        title: "Hide commands and messages",
                        subtitle: "For screen sharing: the notch keeps titles and states but not what agents run or say. A shortcut toggles it too.",
                        isOn: Binding(get: { droplet.presenting }, set: { droplet.setPresenting($0) })
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Links")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Token",
                        infoTip: "droppy://droplet/openchamber/new?project=…&prompt=…, reply?text=…, approve, stop, voice, open and focus, for Raycast, Shortcuts or a script. Any web page can open these links, so all but open and focus need token=."
                    ) {
                        HStack(spacing: DroppySpacing.sm) {
                            Text(verbatim: droplet.linkToken)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Button("Copy example") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(
                                    "open \"droppy://droplet/openchamber/new?project=api&prompt=bump%20the%20deps&token=\(droplet.linkToken)\"",
                                    forType: .string
                                )
                            }
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Menu bar")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Count sessions beside Droppy's icon",
                        subtitle: "How many need you, else how many run. Nothing while nothing does.",
                        isOn: preference("menuBarStatus", value: droplet.showsMenuBarStatus)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Usage")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Warn at 80% and 95%",
                        subtitle: "A short notice on the notch as a usage window passes each.",
                        isOn: preference("usageWarnings", value: droplet.warnsAboutUsage)
                    )
                }
            }
        }
    }

    private func quickReply(_ index: Int) -> Binding<String> {
        Binding(
            get: {
                let stored = droplet.host?.preferences.value(forKey: "quickReplies", default: OpenchamberDroplet.defaultQuickReplies)
                    ?? OpenchamberDroplet.defaultQuickReplies
                return stored.indices.contains(index) ? stored[index] : ""
            },
            set: { text in
                var stored = droplet.host?.preferences.value(forKey: "quickReplies", default: OpenchamberDroplet.defaultQuickReplies)
                    ?? OpenchamberDroplet.defaultQuickReplies
                while stored.count < 3 { stored.append("") }
                stored[index] = text
                droplet.setPreference(stored, forKey: "quickReplies")
            }
        )
    }

    /// How the server is reached, and why the last attempt failed, behind the row's (i).
    private func tip(for server: ChamberServer) -> String {
        let address = droplet.serverStates[server.id]?.route
            ?? (server.directURLs.map(\.origin) + (server.relay == nil ? [] : ["OpenChamber's relay"])).joined(separator: ", ")
        if let machine = droplet.machineStatus(server.id) {
            // The hub's word on the machine, and its own error when it has one.
            let mark = droplet.serverStates[server.id]?.mark
            let seen = mark?.lastSeen.map { "Last " + MachineStatus.seen($0, now: Date()) + "." }
            return [address, machine.sentence(machine: server.label), mark?.error, seen].compactMap { $0 }.joined(separator: "\n")
        }
        if case let .failed(message) = droplet.serverStates[server.id]?.connection {
            return "\(address)\n\(message)"
        }
        return address
    }

    private func preference(_ key: String, value: Bool) -> Binding<Bool> {
        Binding(get: { value }, set: { droplet.setPreference($0, forKey: key) })
    }
}
