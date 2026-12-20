import SwiftUI

/// The user's own records: the items they track, the shelf tags they scanned, what happened
/// at the register, and their scan history.
struct TrackerScreen: View {
    @Environment(\.layoutContext) private var layout

    var body: some View {
        #if DEBUG
        // `PF_TRACKER_PANES=1` lays the tab out in two panes on any device.
        TrackerPanes()
            .environment(\.layoutContext, TrackerDebug.forcedLayout(over: layout))
        #else
        TrackerPanes()
        #endif
    }
}

/// The Tracker tab's two panes: the segmented lists, and whatever is selected in them.
private struct TrackerPanes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    @State private var segment = TrackerPanes.initialSegment
    @State private var selection: TrackerSelection?
    @State private var confirmClear = false
    /// The tracked item waiting on the "stop tracking" confirmation.
    @State private var stopping: WatchedItem?
    @AppStorage("trackerSort") private var sort = TrackerSort.recentlyChanged

    var body: some View {
        AdaptivePanes {
            NavigationStack {
                content
                    .reportsPaneInsets()
                    .navigationTitle("Tracker")
                    // Beside a second pane the list has half the screen, or less: an inline
                    // title, as Deals has.
                    .navigationBarTitleDisplayMode(layout.twoPane ? .inline : .automatic)
                    .navigationDestination(item: pushedSelection) { selection in
                        detail(for: selection)
                    }
                    // The bar items act on the lists, so they stay in the list's own bar in
                    // both layouts, as Deals' Refresh does.
                    .toolbar {
                        if layout.isMeasured { barItems }
                    }
                    .alert(
                        "Stop tracking this item?",
                        isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
                        presenting: stopping
                    ) { watched in
                        Button("Stop tracking", role: .destructive) { stopTracking(watched) }
                        Button("Cancel", role: .cancel) {}
                    } message: { watched in
                        Text("The price history, tag readings and notes kept for \(watched.snapshot?.title ?? watched.title) will be deleted. Register results stay in your log.")
                    }
            }
        } secondary: {
            NavigationStack {
                Group {
                    if let selection {
                        detail(for: selection)
                            .id(selection.id)
                    } else {
                        placeholder
                    }
                }
            }
        }
        .onChange(of: selection) { old, new in
            // Once the user has been to an item's page, its latest price change is no longer new.
            guard old != new else { return }
            switch old {
            case let .item(_, watchedID?): model.tracker.markViewed(watchedID)
            case let .unchecked(watchedID): model.tracker.markViewed(watchedID)
            default: break
            }
        }
    }

    // MARK: Data

    /// Debug builds can show every segment empty (`PF_TRACKER_EMPTY=1`) without touching what
    /// is stored.
    private var showsEmpty: Bool {
        #if DEBUG
        return TrackerDebug.showsEmpty
        #else
        return false
        #endif
    }

    private var entries: [TrackerEntry] {
        guard !showsEmpty else { return [] }
        return sort.apply(to: model.watchlist.map { TrackerEntry(watched: $0, log: model.tracker.log(for: $0.id)) })
    }

    private var tags: [TagReading] {
        showsEmpty ? [] : model.tracker.tagLog.sorted { $0.capturedAt > $1.capturedAt }
    }

    private var outcomes: [RegisterOutcome] {
        showsEmpty ? [] : model.tracker.outcomes.sorted { $0.date > $1.date }
    }

    private var history: [ScanRecord] {
        showsEmpty ? [] : model.history
    }

    private static var initialSegment: TrackerSegment {
        #if DEBUG
        if let segment = TrackerDebug.initialSegment { return segment }
        #endif
        return .tracking
    }

    // MARK: Primary pane

    private var content: some View {
        ScrollViewReader { proxy in
            List {
                switch segment {
                case .tracking:
                    TrackerTrackingList(entries: entries, sort: $sort, selection: $selection) { entry in
                        if entry.hasHistory {
                            stopping = entry.watched
                        } else {
                            stopTracking(entry.watched)
                        }
                    }
                case .tags:
                    TrackerTagList(tags: tags, selection: $selection)
                case .register:
                    TrackerRegisterList(outcomes: outcomes, selection: $selection)
                case .scans:
                    TrackerScanList(history: history, selection: $selection)
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaBar(edge: .top) {
                Picker("Show", selection: segmentBinding) {
                    ForEach(TrackerSegment.allCases) { segment in
                        Text(segment.label).tag(segment)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            #if DEBUG
            .task {
                await TrackerDebug.run(model: model, proxy: proxy, rows: { debugRows }) { hook in
                    switch hook {
                    case let .open(selection): self.selection = selection
                    case let .confirmStop(watched): stopping = watched
                    case .confirmClear: confirmClear = true
                    case let .sort(sort): self.sort = sort
                    }
                }
            }
            #endif
        }
    }

    /// Changing the segment empties the detail pane, so it never shows a tag beside the
    /// register log.
    private var segmentBinding: Binding<TrackerSegment> {
        Binding(
            get: { segment },
            set: { next in
                guard next != segment else { return }
                selection = nil
                segment = next
            }
        )
    }

    /// In one-column layouts a selection pushes its screen; with two panes it doesn't.
    private var pushedSelection: Binding<TrackerSelection?> {
        Binding(
            get: { layout.twoPane ? nil : selection },
            set: { selection = $0 }
        )
    }

    private func stopTracking(_ watched: WatchedItem) {
        switch selection {
        case let .item(_, watchedID) where watchedID == watched.id: selection = nil
        case let .unchecked(watchedID) where watchedID == watched.id: selection = nil
        default: break
        }
        model.removeWatched([watched.id])
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(for selection: TrackerSelection) -> some View {
        switch selection {
        case let .item(item, _):
            ProductDetailView(item: item)
        case let .unchecked(watchedID):
            TrackerUncheckedItemView(watchedID: watchedID) {
                self.selection = nil
            }
        case let .tag(reading):
            // The log's own copy, which is the newer one after a reading has been corrected.
            TrackerTagDetail(reading: model.tracker.tagLog.first { $0.id == reading.id } ?? reading)
        case let .outcome(outcome):
            TrackerOutcomeDetail(outcome: outcome) {
                self.selection = nil
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch segment {
        case .tracking:
            PanePlaceholder(
                title: "Pick an item",
                message: "Its price history, tag readings and your notes show here.",
                symbol: "chart.line.downtrend.xyaxis"
            )
        case .tags:
            PanePlaceholder(title: "Pick a tag", message: "What was read off it shows here.", symbol: "tag")
        case .register:
            PanePlaceholder(title: "Pick a result", message: "The full record shows here.", symbol: "checklist")
        case .scans:
            PanePlaceholder(title: "Pick a scan", message: "Its details show here.", symbol: "clock")
        }
    }

    // MARK: Bar buttons

    @ToolbarContentBuilder
    private var barItems: some ToolbarContent {
        if segment == .scans, !history.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear", role: .destructive) { confirmClear = true }
                    // On the button, so the confirmation opens from it.
                    .confirmationDialog("Clear all scan history?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Clear history", role: .destructive) {
                            selection = nil
                            model.clearHistory()
                        }
                    }
            }
        }
        if segment == .register || segment == .tags, !outcomes.isEmpty || !tags.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(
                    item: TrackerCSVFile(tracker: model.tracker),
                    preview: SharePreview("CentSeeker register and tag log")
                ) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("Export log as a CSV file")
            }
        }
    }

    #if DEBUG
    /// The row IDs of the segment on show, top to bottom, for the scroll and open hooks.
    private var debugRows: [TrackerDebug.Row] {
        switch segment {
        case .tracking:
            entries.map { entry in
                TrackerDebug.Row(id: entry.id, selection: TrackerTrackingList.selection(for: entry.watched, in: model))
            }
        case .tags:
            tags.map { TrackerDebug.Row(id: $0.id, selection: .tag($0)) }
        case .register:
            outcomes.map { TrackerDebug.Row(id: $0.id, selection: .outcome($0)) }
        case .scans:
            history.map { record in
                TrackerDebug.Row(
                    id: record.id,
                    selection: record.snapshot.map { .item(DetailItem(lead: model.lead(matching: $0), snapshot: $0), watchedID: nil) }
                )
            }
        }
    }
    #endif
}
