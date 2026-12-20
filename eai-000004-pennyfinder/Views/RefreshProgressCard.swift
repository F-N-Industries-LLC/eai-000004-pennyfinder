import SwiftUI

/// What a refresh is doing: a bar for the whole run, the steps with what each found, what the
/// browser is doing this second, and every item as its page is read at the store.
///
/// While a run is on, the card is open. When it ends the card folds to one line that says
/// what the run did and how long ago, which can be opened again or dismissed.
struct RefreshProgressCard: View {
    @Environment(AppModel.self) private var model
    /// Show the list of steps. The Tracker tab leaves them out and shows the items alone.
    var showsSteps = true
    @State private var expanded = false

    private var activity: RefreshActivity { model.activity }

    var body: some View {
        if activity.isRunning {
            running
        } else if let summary = activity.summary, let finished = activity.finished {
            done(summary: summary, finished: finished)
        }
    }

    // MARK: While it runs

    private var running: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let step = activity.stepText {
                    Text(step)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: activity.fraction)
                .animation(.easeInOut(duration: 0.4), value: activity.fraction)
                .accessibilityLabel("Refresh progress")
                .accessibilityValue("\(Int(activity.fraction * 100)) percent")
            nowLine
            if showsSteps { steps }
            items
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        let what = activity.userAsked ? "Refreshing" : "Updating"
        return activity.storeTitle.map { "\(what) \($0)" } ?? "\(what)…"
    }

    /// What is happening this second: the page being opened or read, or the pause before the
    /// next one. Read out as it changes.
    @ViewBuilder
    private var nowLine: some View {
        let line = PageActivity.shared.line ?? activity.current.map { "\($0.title)…" }
        if let line {
            // By their tops: a spinner has no baseline, and set on the text's it hung below
            // a one-line message.
            HStack(alignment: .top, spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .animation(.easeInOut(duration: 0.2), value: line)
            .accessibilityElement(children: .combine)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(activity.steps) { step in
                StepLine(step: step)
            }
        }
    }

    /// The items read at the store in this run: the one being read now, then those done,
    /// newest first.
    @ViewBuilder
    private var items: some View {
        let finished = activity.finishedChecks
        if activity.checkingNow != nil || !finished.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let now = activity.checkingNow {
                    ItemCheckLine(check: now)
                }
                ForEach(finished.prefix(expanded ? finished.count : 3)) { check in
                    ItemCheckLine(check: check)
                }
                if finished.count > 3 {
                    Button(expanded ? "Show fewer" : "Show all \(finished.count) checked") {
                        withAnimation(.snappy) { expanded.toggle() }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 32)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: When it is over

    private func done(summary: String, finished: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: failed ? "exclamationmark.circle" : "checkmark.circle.fill")
                    .foregroundStyle(failed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(activity.userAsked ? "Refreshed" : "Updated") \(finished.agoText)")
                        .font(.subheadline.weight(.semibold))
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(expanded ? "Hide" : "Details") {
                    withAnimation(.snappy) { expanded.toggle() }
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(expanded ? "Hide what the refresh did" : "Show what the refresh did")
            }
            if expanded {
                if showsSteps { steps }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(activity.finishedChecks) { check in
                        ItemCheckLine(check: check)
                    }
                }
                Button("Dismiss") {
                    withAnimation(.snappy) {
                        expanded = false
                        activity.dismiss()
                    }
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
            }
        }
        .padding(.vertical, 2)
    }

    private var failed: Bool { activity.steps.contains { $0.state == .failed } }
}

/// One step of a refresh: its state as a symbol (shape as well as color), its name, and what
/// it found or why it did not run.
private struct StepLine: View {
    var step: RefreshActivity.Step
    @ScaledMetric(relativeTo: .caption) private var symbolWidth = 18

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            symbol
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(heading)
                    .font(.caption.weight(step.state == .running ? .semibold : .regular))
                    .foregroundStyle(step.state == .waiting || step.state == .skipped ? .secondary : .primary)
                if let note = step.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.title): \(stateWord)" + (step.note.map { ". \($0)" } ?? ""))
    }

    private var heading: String {
        if step.state == .running, step.total > 0 {
            return "\(step.title) · checking \(min(step.done + 1, step.total)) of \(step.total)"
        }
        return step.title
    }

    @ViewBuilder
    private var symbol: some View {
        switch step.state {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.tint)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        }
    }

    private var stateWord: String {
        switch step.state {
        case .waiting: "waiting"
        case .running: "in progress"
        case .done: "done"
        case .failed: "could not be read"
        case .skipped: "left out"
        }
    }
}

/// One item read at the store: its name, and what its page showed or why it could not be read.
private struct ItemCheckLine: View {
    var check: RefreshActivity.ItemCheck
    @ScaledMetric(relativeTo: .caption) private var symbolWidth = 18

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            symbol
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.title)
                    .font(.caption.weight(check.outcome == .checking ? .semibold : .regular))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var kindWord: String {
        check.kind == .tracked ? "Tracked item" : "Reported penny"
    }

    private var detail: String {
        switch check.outcome {
        case .checking: "\(kindWord) · checking at your store now…"
        case .read(let text): "\(kindWord) · \(text)"
        case .failed(let why): "\(kindWord) · not read. \(why)"
        }
    }

    @ViewBuilder
    private var symbol: some View {
        switch check.outcome {
        case .checking: ProgressView().controlSize(.mini)
        case .read: Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.green)
        case .failed: Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }
    }
}
