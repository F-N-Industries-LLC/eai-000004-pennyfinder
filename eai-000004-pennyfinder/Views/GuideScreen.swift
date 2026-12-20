import SwiftUI

/// The Learn tab: the method in short, the field guide topic by topic, a trip checklist, and
/// where the guide comes from.
///
/// Debug launch options, read from the environment in debug builds only. Use them with
/// `PF_TAB=learn`, which opens this tab.
/// - `PF_GUIDE=<topic id>`: open a guide page at launch.
/// - `PF_GUIDE_PAGE=<n>`: scroll the open guide page n screenfuls down (from 0). The number of
///   screenfuls is printed, and written to `pf-guide-pages.txt` in the app's temporary
///   folder, so a script knows when to stop.
/// - `PF_LEARN_ROW=<n>`: scroll the Learn list so its n-th row (from 0) is at the top. The
///   number of rows is printed and written to the same file.
/// - `PF_GUIDE_CHECK=1`: print a table that holds every sentence of the guide to its wording
///   rules (see `GuideCheck`).
struct GuideScreen: View {
    @Environment(\.layoutContext) private var layout
    @State private var selection: GuideTopic?
    @AppStorage("guideChecklistDone") private var doneIDs = ""
    @ScaledMetric(relativeTo: .subheadline) private var stepBadge: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var symbolWidth: CGFloat = 32

    var body: some View {
        AdaptivePanes {
            NavigationStack {
                list
                    .reportsPaneInsets()
                    .navigationTitle("Learn")
                    .navigationDestination(item: pushedSelection) { topic in
                        GuideTopicView(topic: topic)
                    }
            }
        } secondary: {
            NavigationStack {
                if let selection {
                    GuideTopicView(topic: selection)
                        .id(selection.id)
                } else {
                    PanePlaceholder(
                        title: "Pick a topic",
                        message: GuideContent.placeholderMessage,
                        symbol: "book"
                    )
                }
            }
        }
        .onAppear {
            #if DEBUG
            // `PF_GUIDE=<topic id>` opens a topic at launch, for checking pages from the command line.
            if selection == nil, let id = ProcessInfo.processInfo.environment["PF_GUIDE"] {
                selection = GuideContent.topic(id)
            }
            GuideCheck.runIfRequested()
            #endif
        }
    }

    private var pushedSelection: Binding<GuideTopic?> {
        Binding(
            get: { layout.twoPane ? nil : selection },
            set: { selection = $0 }
        )
    }

    /// Where each part of the list starts when its rows are counted from the top, for
    /// `PF_LEARN_ROW`.
    private enum RowBase {
        static let topics = GuideContent.quickSteps.count
        static let checklist = topics + GuideContent.topics.count
        static let sources = checklist + GuideContent.checklist.flatMap(\.items).count
        static let count = sources + 1 + GuideContent.links.count

        static func checklistItem(_ id: String) -> Int {
            checklist + (GuideContent.checklist.flatMap(\.items).firstIndex { $0.id == id } ?? 0)
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            rows
                .listStyle(.insetGrouped)
                #if DEBUG
                .task {
                    guard let row = GuideDebug.row else { return }
                    GuideDebug.note("list rows \(RowBase.count)")
                    try? await Task.sleep(for: .milliseconds(500))
                    proxy.scrollTo(min(max(row, 0), RowBase.count - 1), anchor: .top)
                }
                #endif
        }
    }

    private var rows: some View {
        List {
            Section {
                ForEach(Array(GuideContent.quickSteps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(width: stepBadge, height: stepBadge)
                            .background(Color.appFill, in: .circle)
                        Text(step)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .id(index)
                }
            } header: {
                Text("The method")
            } footer: {
                Text(GuideContent.methodFooter)
            }

            Section("Field guide") {
                ForEach(Array(GuideContent.topics.enumerated()), id: \.element.id) { index, topic in
                    Button {
                        selection = topic
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: topic.symbol)
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: symbolWidth)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(topic.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(topic.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if !layout.twoPane {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(layout.twoPane && selection?.id == topic.id ? Color.accentColor.opacity(0.12) : nil)
                    .id(RowBase.topics + index)
                }
            }

            ForEach(GuideContent.checklist) { section in
                Section {
                    ForEach(section.items) { item in
                        Button {
                            toggle(item.id)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: isDone(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isDone(item.id) ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                                Text(item.text)
                                    .font(.subheadline)
                                    .foregroundStyle(isDone(item.id) ? .secondary : .primary)
                                    .strikethrough(isDone(item.id))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isDone(item.id) ? .isSelected : [])
                        .id(RowBase.checklistItem(item.id))
                    }
                } header: {
                    Text(section.id == GuideContent.checklist.first?.id ? "Trip checklist · \(section.title)" : section.title)
                }
            }
            if !done.isEmpty {
                Section {
                    Button("Start a new trip", systemImage: "arrow.counterclockwise") {
                        doneIDs = ""
                    }
                }
            }

            // Where the guide comes from. The independence statement is the first row, not the
            // small print under the links.
            Section {
                Label {
                    Text(GuideContent.notAffiliated)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                }
                .id(RowBase.sources)
                ForEach(Array(GuideContent.links.enumerated()), id: \.element.id) { index, link in
                    Link(destination: link.url) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.title)
                                if let detail = link.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: link.symbol)
                        }
                    }
                    .accessibilityHint("Opens in your browser")
                    .id(RowBase.sources + 1 + index)
                }
            } header: {
                Text("Sources")
            } footer: {
                Text(GuideContent.sourcesNote)
            }
        }
    }

    /// Ticked items, less any ID an earlier build stored for an item that is gone.
    private var done: Set<String> {
        GuideContent.checklistDone(from: doneIDs)
    }

    private func isDone(_ id: String) -> Bool { done.contains(id) }

    private func toggle(_ id: String) {
        var next = done
        if !next.insert(id).inserted { next.remove(id) }
        doneIDs = next.sorted().joined(separator: ",")
    }
}

/// One guide page.
struct GuideTopicView: View {
    var topic: GuideTopic
    @Environment(\.bottomMarkerHeight) private var markerHeight
    /// The page's own heading is in view, so the bar does not repeat it.
    @State private var headingOnScreen = true
    #if DEBUG
    @State private var debugPosition = ScrollPosition(edge: .top)
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(topic.title, systemImage: topic.symbol)
                    .font(.title2.weight(.bold))
                    .labelStyle(.titleAndIcon)
                    .fixedSize(horizontal: false, vertical: true)
                    .onScrollVisibilityChange(threshold: 0.3) { headingOnScreen = $0 }
                ForEach(Array(topic.blocks.enumerated()), id: \.offset) { _, block in
                    GuideBlockView(block: block)
                }
                Divider()
                Text(GuideContent.topicFootnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding()
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, markerHeight)
        }
        .navigationTitle(topic.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The page opens with its title as a heading, so the bar showed it twice. The
            // bar's copy appears when the heading has scrolled off.
            ToolbarItem(placement: .principal) {
                Text(topic.title)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(headingOnScreen ? 0 : 1)
                    .animation(.easeInOut(duration: 0.15), value: headingOnScreen)
                    .accessibilityHidden(headingOnScreen)
            }
        }
        #if DEBUG
        .scrollPosition($debugPosition)
        .onScrollGeometryChange(for: GuideDebug.Extent.self) { geometry in
            GuideDebug.Extent(geometry)
        } action: { _, extent in
            guard let page = GuideDebug.page else { return }
            GuideDebug.note("\(topic.id) pages \(extent.pages) content \(Int(extent.content)) visible \(Int(extent.visible))")
            debugPosition.scrollTo(y: extent.offset(forPage: page))
        }
        #endif
    }
}

#if DEBUG
/// Scrolling the Learn screens from the command line (`PF_GUIDE_PAGE`, `PF_LEARN_ROW`), so
/// every part of them can be screenshotted without a finger.
enum GuideDebug {
    /// How much there is to scroll, and how much of it shows at once.
    struct Extent: Equatable {
        var content: CGFloat
        var visible: CGFloat

        init(_ geometry: ScrollGeometry) {
            content = geometry.contentSize.height.rounded()
            visible = (geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom).rounded()
        }

        /// A screenful, less a little so the last lines of one page open the next.
        private var step: CGFloat { max(visible * 0.9, 1) }

        var pages: Int {
            content <= visible ? 1 : Int(((content - visible) / step).rounded(.up)) + 1
        }

        func offset(forPage page: Int) -> CGFloat {
            min(CGFloat(page) * step, max(content - visible, 0))
        }
    }

    static var page: Int? {
        ProcessInfo.processInfo.environment["PF_GUIDE_PAGE"].flatMap { Int($0) }
    }

    static var row: Int? {
        ProcessInfo.processInfo.environment["PF_LEARN_ROW"].flatMap { Int($0) }
    }

    static func note(_ line: String) {
        print("PF_GUIDE_PAGE \(line)")
        let file = FileManager.default.temporaryDirectory.appending(path: "pf-guide-pages.txt")
        try? Data(line.utf8).write(to: file, options: .atomic)
    }
}
#endif

struct GuideBlockView: View {
    var block: GuideTopic.Block

    var body: some View {
        switch block {
        case .text(let text):
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let text):
            Text(text)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 5))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(item)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .steps(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1).")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.tint)
                        Text(item)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .callout(let kind, let title, let body):
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: kind.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(kind.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(body)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kind.color.opacity(0.12), in: .rect(cornerRadius: 12))
        case .rows(let rows):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.label)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(row.value)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        case .tag(let example, let caption):
            VStack(alignment: .leading, spacing: 8) {
                ExampleTagView(example: example)
                    .frame(maxWidth: 360)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .stages(let retailer):
            MarkdownStagesView(retailer: retailer)
        }
    }
}

extension GuideTopic.Callout {
    var symbol: String {
        switch self {
        case .rule: "checkmark.seal.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .tip: "lightbulb.fill"
        }
    }

    var color: Color {
        switch self {
        case .rule: .blue
        case .warning: .orange
        case .tip: .green
        }
    }
}

/// The four rough markdown stages, deepest last.
struct MarkdownStagesView: View {
    /// A stage to call out, by `MarkdownStageInfo.id` ("early", "middle", "late", "penny").
    var highlighted: String?
    /// Whose stages to show. Lowe's gets depths only and a 2¢ bottom price: Home Depot's
    /// timing and its penny are not Lowe's.
    var retailer: Retailer = .homeDepot
    @ScaledMetric(relativeTo: .caption) private var badge: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(GuideContent.stages(for: retailer).enumerated()), id: \.element.id) { index, stage in
                if index > 0 { Divider() }
                HStack(alignment: .top, spacing: 12) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: badge, height: badge)
                        .background(Self.color(for: stage.id), in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stage.name)
                            .font(.subheadline.weight(.semibold))
                        Text(stage.timing.isEmpty ? stage.discount : "\(stage.timing) · \(stage.discount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(stage.advice)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(highlighted == stage.id ? Self.color(for: stage.id).opacity(0.14) : .clear)
                .accessibilityElement(children: .combine)
            }
        }
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
    }

    static func color(for id: String) -> Color {
        switch id {
        case "early": PennyVerdict.Level.deal.color
        case "middle": PennyVerdict.Level.clearance.color
        case "late": PennyVerdict.Level.finalMarkdown.color
        default: PennyVerdict.Level.penny.color
        }
    }
}

/// A drawn Home Depot shelf tag, so the marks that matter can be pointed out without a photo.
struct ExampleTagView: View {
    var example: GuideTopic.TagExample

    private var paper: Color {
        example == .clearanceWhite ? Color(white: 0.97) : Color(red: 1.0, green: 0.92, blue: 0.0)
    }

    private var isClearance: Bool { example != .promoYellow }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(paper)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black)

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(price)
                        .font(.system(size: 46, weight: .black, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text("ea")
                        .font(.system(size: 10))
                }
                Spacer(minLength: 0)
                if isClearance {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("WAS")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(paper)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 2)
                            .background(.black)
                        Text(was)
                            .font(.system(size: 20, weight: .black, design: .rounded))
                    }
                    .overlay(alignment: .topTrailing) { marker("WAS price") .offset(x: 6, y: -16) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("MODEL-12")
                        .font(.system(size: 8))
                    Text("AISLE  BAY")
                        .font(.system(size: 8))
                        .underline()
                    Text("10 019")
                        .font(.system(size: 12, weight: .heavy))
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    if isClearance {
                        Text(date)
                            .font(.system(size: 9))
                            .overlay(alignment: .leading) { marker("Date").offset(x: -44) }
                    }
                    Text("1006-605-421")
                        .font(.system(size: 12, weight: .heavy))
                        .monospacedDigit()
                    BarcodeStripes()
                        .frame(width: 150, height: 22)
                    HStack(spacing: 6) {
                        if example == .clearanceYellow || example == .clearanceWhite || example == .penny {
                            Text("CLEARANCE")
                        }
                        Text("8 50032 38912 9")
                    }
                    .font(.system(size: 8))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .foregroundStyle(.black)
        .background(paper)
        .clipShape(.rect(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.25), lineWidth: 1)
        }
        .environment(\.colorScheme, .light)
        .accessibilityLabel(Self.accessibilityText(for: example))
    }

    private func marker(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.red, in: .capsule)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var title: String {
        switch example {
        case .clearanceYellow: "SEAM TAPE ROLL"
        case .clearanceWhite: "50X60 HEATED THROW BLANKET"
        case .promoYellow: "EVERYDAY CLEAN LINT ROLLER"
        case .penny: "AUTO-FEED DRAIN GUN"
        }
    }

    private var price: String {
        switch example {
        case .clearanceYellow: "$18.00"
        case .clearanceWhite: "$9.03"
        case .promoYellow: "$4.98"
        case .penny: "1¢"
        }
    }

    private var was: String {
        switch example {
        case .clearanceYellow: "$34.97"
        case .clearanceWhite: "$29.88"
        case .promoYellow: ""
        case .penny: "$429.00"
        }
    }

    private var date: String {
        switch example {
        case .clearanceYellow: "09 / 05 / 26"
        case .clearanceWhite: "05 / 19 / 26"
        case .promoYellow: ""
        case .penny: "07 / 18 / 26"
        }
    }

    static func accessibilityText(for example: GuideTopic.TagExample) -> String {
        switch example {
        case .clearanceYellow: "Example yellow clearance tag with a date and a WAS price"
        case .clearanceWhite: "Example white clearance tag with a date and a WAS price"
        case .promoYellow: "Example yellow label with no date and no WAS price"
        case .penny: "Example clearance tag that prints 1¢, with a date and a WAS price"
        }
    }
}

/// Decorative barcode bars for the example tag.
private struct BarcodeStripes: View {
    private static let widths: [CGFloat] = [2, 1, 1, 3, 1, 2, 1, 1, 2, 3, 1, 1, 2, 1, 3, 1, 2, 2, 1, 1, 3, 1, 2, 1, 1, 2, 3, 1, 2, 1, 1, 3, 2, 1]

    var body: some View {
        Canvas { context, size in
            let total = Self.widths.reduce(0, +)
            let unit = size.width / total
            var x: CGFloat = 0
            for (index, width) in Self.widths.enumerated() {
                if index.isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: x, y: 0, width: width * unit, height: size.height)), with: .color(.black))
                }
                x += width * unit
            }
        }
        .accessibilityHidden(true)
    }
}
