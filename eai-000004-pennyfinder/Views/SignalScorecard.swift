import SwiftUI

/// The guide's signal stack for one item: what the app saw, what the user ticked in the aisle,
/// and what the count means. Signals are reasons to test; none of them is proof.
struct SignalScorecard: View {
    var signals: [StackSignal]
    var retailer: Retailer
    /// The item is tracked, so ticks are kept as they are made.
    var isTracked: Bool
    /// False when the item has no number to track it by; the manual rows are then read-only.
    var canToggle = true
    /// How the signals add up against other items', when the caller worked it out.
    var strength: SignalStrength?
    var onToggle: (ManualSignal) -> Void

    /// The scroll target of a row, by the signal's ID (`StackSignal.id`).
    static func rowID(_ signalID: String) -> String { "signal-row-\(signalID)" }

    private var seen: [StackSignal] { signals.filter { $0.manual == nil } }
    private var manual: [StackSignal] { signals.filter { $0.manual != nil } }

    /// The count's verdict, worded so it does not argue with the meter under it. One or two
    /// signals can be heavy ones (many recent reports), and then the meter reads "Strong"
    /// right under "One signal on its own means little".
    static func verdict(_ signals: [StackSignal], strength: SignalStrength?, retailer: Retailer) -> String {
        let counted = SignalStack.verdict(signals, retailer: retailer)
        guard let strength, strength.tier == .strong, !signals.contains(where: \.pageShowsBottomPrice) else { return counted }
        switch SignalStack.metCount(signals) {
        case 1: return "One signal, though one that counts for a lot. Look for a second."
        case 2: return "Two signals, and they count for a lot. Worth a look next time you're in the store."
        default: return counted
        }
    }

    var body: some View {
        DetailCard(
            title: "Signals: \(SignalStack.metCount(signals)) of \(signals.count)",
            subtitle: Self.verdict(signals, strength: strength, retailer: retailer)
        ) {
            if let strength {
                // The same meter the list rows carry, with everything it is made of.
                VStack(alignment: .leading, spacing: 3) {
                    SignalMeter(strength: strength, highlightLimit: 6)
                    Text("Signals do not count the same. The meter weighs them, so two items can be compared: it is not a chance of anything.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Signals are reasons to test. The register scan is the only proof.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            group("Seen by the app") {
                ForEach(seen) { signal in
                    SignalRow(signal: signal)
                        .id(Self.rowID(signal.id))
                }
            }

            group(canToggle ? "Seen in the aisle (tap to tick)" : "Seen in the aisle") {
                ForEach(manual) { signal in
                    Group {
                        if let kind = signal.manual, canToggle {
                            Button {
                                onToggle(kind)
                            } label: {
                                SignalRow(signal: signal)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(isTracked ? "Ticks or unticks this signal" : "Starts tracking this item and ticks this signal")
                            .accessibilityAddTraits(signal.state == .met ? .isSelected : [])
                        } else {
                            SignalRow(signal: signal)
                        }
                    }
                    .id(Self.rowID(signal.id))
                }
                if canToggle, !isTracked {
                    Text("Ticking one starts tracking this item, so your ticks are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: manual.count { $0.state == .met })
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }
}

/// One line of the scorecard. The state is carried by the icon's shape as well as its colour.
private struct SignalRow: View {
    var signal: StackSignal

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(minWidth: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(signal.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(signal.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // How much this one counts when it is met, so the rows can be told apart.
                Text(SignalRanker.weightLabel(for: signal))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(signal.state == .met ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(signal.title)
        .accessibilityValue("\(stateText). \(signal.detail) \(SignalRanker.weightLabel(for: signal)).")
    }

    private var symbol: String {
        switch signal.state {
        case .met: "checkmark.circle.fill"
        case .notMet: "xmark.circle"
        // An empty circle reads as a box to tick; a question mark as "not known yet".
        case .unknown: signal.manual == nil ? "questionmark.circle" : "circle"
        }
    }

    private var color: Color {
        switch signal.state {
        case .met: .green
        case .notMet, .unknown: .secondary
        }
    }

    private var stateText: String {
        switch signal.state {
        case .met: signal.manual == nil ? "Met" : "Ticked"
        case .notMet: "Not met"
        case .unknown: signal.manual == nil ? "Not known yet" : "Not ticked"
        }
    }
}
