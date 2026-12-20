import Charts
import SwiftUI

extension PriceObservation.Source {
    /// The order sources are listed in the chart's legend.
    static let chartOrder: [PriceObservation.Source] = [.site, .tag, .record, .register]

    /// Each source has its own shape as well as its own colour, so the points can be told
    /// apart without colour.
    var chartColor: Color {
        switch self {
        case .site: .blue
        case .tag: .orange
        case .record: .purple
        case .register: .green
        }
    }

    var chartSymbol: BasicChartSymbolShape {
        switch self {
        case .site: .circle
        case .tag: .square
        case .record: .triangle
        case .register: .diamond
        }
    }

    /// The SF Symbol with the same shape, for the list under the chart.
    var symbolName: String {
        switch self {
        case .site: "circle.fill"
        case .tag: "square.fill"
        case .record: "triangle.fill"
        case .register: "diamond.fill"
        }
    }

    /// What the chart's legend and the list under it call the source. A register reading is
    /// the user's own result, and is named as that so it is never taken for the store's price.
    var chartLabel: String {
        self == .register ? "Your register result" : label
    }
}

/// The price history of a tracked item. The line is the price the sources showed for the
/// item (store page, shelf tag, record), holding until a reading shows a new one, with each
/// point marked by where the reading came from.
///
/// The user's own register results are on the chart too, but apart from that line: each is a
/// labelled diamond ("Your register result: 1¢") joined to the line by a dashed drop, and the
/// line itself never steps to it. So the chart cannot be read as the store's page price
/// having fallen to what the register charged.
struct DetailPriceChart: View {
    /// Oldest first, as `TrackLog.priceSteps` gives them.
    var steps: [PriceObservation]
    /// When the last shown price (not a register result) was most recently seen again; the
    /// line runs on to there.
    var lastSeen: Date?
    var wasCents: Int?

    @Environment(\.dynamicTypeSize) private var typeSize
    /// Grows with the text size, so the axis labels keep their room.
    @ScaledMetric(relativeTo: .caption) private var height = 200.0

    private struct LinePoint: Identifiable {
        var id: Int
        var date: Date
        var dollars: Double
    }

    /// A register result and the price the line showed at that moment, when it showed one.
    private struct RegisterPoint: Identifiable {
        var id: UUID
        var date: Date
        var cents: Int
        var lineCents: Int?
    }

    /// The steps the line is drawn through: everything but the user's register results. Two
    /// neighbours at the same price (a register result between them was taken out) are one.
    private var lineSteps: [PriceObservation] {
        var kept: [PriceObservation] = []
        for step in steps where step.source != .register && kept.last?.priceCents != step.priceCents { kept.append(step) }
        return kept
    }

    private var linePoints: [LinePoint] {
        var points = lineSteps.enumerated().compactMap { index, step in
            step.priceCents.map { LinePoint(id: index, date: step.date, dollars: Double($0) / 100) }
        }
        if let last = points.last, let lastSeen, lastSeen > last.date {
            points.append(LinePoint(id: points.count, date: lastSeen, dollars: last.dollars))
        }
        return points
    }

    private var registerPoints: [RegisterPoint] {
        let line = lineSteps
        return steps.filter { $0.source == .register }.compactMap { step in
            guard let cents = step.priceCents else { return nil }
            let shown = line.last { $0.date <= step.date } ?? line.first
            return RegisterPoint(id: step.id, date: step.date, cents: cents, lineCents: shown?.priceCents)
        }
    }

    private var sources: [PriceObservation.Source] {
        PriceObservation.Source.chartOrder.filter { source in steps.contains { $0.source == source } }
    }

    private var top: Double {
        let highest = max(steps.compactMap(\.priceCents).max() ?? 0, wasCents ?? 0)
        // Headroom above the WAS line for its label.
        return max(Double(highest) / 100 * 1.22, 1)
    }

    var body: some View {
        let registers = registerPoints
        Chart {
            if let wasCents {
                RuleMark(y: .value("WAS price", Double(wasCents) / 100))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.secondary)
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("WAS \(Money.string(wasCents))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("WAS price")
                    .accessibilityValue(Money.string(wasCents))
            }
            ForEach(linePoints) { point in
                LineMark(x: .value("Date", point.date), y: .value("Price", point.dollars))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .accessibilityHidden(true)
            }
            // The dashed drop from the line to what the register charged at that moment.
            ForEach(registers) { point in
                if let lineCents = point.lineCents, lineCents != point.cents {
                    RuleMark(
                        x: .value("Date", point.date),
                        yStart: .value("Price", Double(min(lineCents, point.cents)) / 100),
                        yEnd: .value("Price", Double(max(lineCents, point.cents)) / 100)
                    )
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    .foregroundStyle(PriceObservation.Source.register.chartColor)
                    .accessibilityHidden(true)
                }
            }
            ForEach(steps) { step in
                if let cents = step.priceCents {
                    let mark = PointMark(x: .value("Date", step.date), y: .value("Price", Double(cents) / 100))
                        .foregroundStyle(by: .value("Source", step.source.chartLabel))
                        .symbol(by: .value("Source", step.source.chartLabel))
                        .symbolSize(step.source == .register ? 130 : 90)
                        .accessibilityLabel(DetailText.day(step.date))
                        .accessibilityValue("\(DetailText.smallAmount(cents)), \(step.source.chartLabel)")
                    if step.source == .register {
                        // Named on the chart itself, not only in the legend.
                        mark.annotation(position: .topLeading, alignment: .trailing, spacing: 3,
                                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text("Your register result: \(DetailText.smallAmount(cents))")
                                .font(.caption2.weight(.semibold))
                                // Kept to a size that fits inside the plot at any text size;
                                // the legend and the list under the chart grow with the user's.
                                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                                .foregroundStyle(PriceObservation.Source.register.chartColor)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(.background.opacity(0.85), in: .rect(cornerRadius: 4))
                        }
                    } else {
                        mark
                    }
                }
            }
        }
        .chartForegroundStyleScale(domain: sources.map(\.chartLabel), range: sources.map(\.chartColor))
        .chartSymbolScale(domain: sources.map(\.chartLabel), range: sources.map(\.chartSymbol))
        .chartYScale(domain: 0...top)
        // Room for the first and last points, which sit on the plot's edges.
        .chartXScale(range: .plotDimension(startPadding: 8, endPadding: 10))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 3 : 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let dollars = value.as(Double.self) {
                        // Whole dollars, unless the whole chart is under a few dollars.
                        Text(top < 5 ? String(format: "$%.2f", dollars) : "$\(Int(dollars.rounded()))")
                    }
                }
            }
        }
        .chartXAxis {
            // Fewer dates at the largest text sizes, and never two labels on top of each other.
            AxisMarks(preset: .aligned, values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 2 : 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), collisionResolution: .greedy(minimumSpacing: 8))
            }
        }
        .chartLegend(position: .bottom, alignment: .leading)
        .frame(height: min(height, 360))
        .accessibilityLabel("Price history chart")
    }
}
