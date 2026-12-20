import SwiftUI

enum AppTab: String, Hashable {
    case deals, scan, history, learn, stores

    /// The tab shown at launch. Debug builds can pick one with the `PF_TAB` environment
    /// variable, which is how the screens get checked from the command line.
    static var initial: AppTab {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["PF_TAB"], let tab = AppTab(rawValue: name) {
            return tab
        }
        #endif
        return .deals
    }
}

/// The tab bar, plus the window-shape and hinge tracking the screens lay themselves out with.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var layout = LayoutContext()
    @State private var tab = AppTab.initial

    /// While sample data is showing, every tab says so.
    private var marker: SampleDataMarker {
        SampleDataMarker(showing: model.isDemo && !Self.sampleMarkerHidden)
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Deals", systemImage: "tag.fill", value: AppTab.deals) {
                DealsScreen()
                    .modifier(marker)
            }
            Tab("Scan", systemImage: "barcode.viewfinder", value: AppTab.scan) {
                ScanScreen()
                    .modifier(marker)
            }
            Tab("Tracker", systemImage: "chart.line.downtrend.xyaxis", value: AppTab.history) {
                TrackerScreen()
                    .modifier(marker)
            }
            Tab("Learn", systemImage: "book.fill", value: AppTab.learn) {
                GuideScreen()
                    .modifier(marker)
            }
            Tab("Stores", systemImage: "mappin.and.ellipse", value: AppTab.stores) {
                StoresScreen()
                    .modifier(marker)
            }
        }
        .tint(model.activeRetailer.tint)
        .environment(\.layoutContext, layout)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            layout.size = size
        }
        // iPhone Duo: follow the hinge so two-pane screens keep clear of the crease.
        .onHingeChange { _, context in
            layout.fold = Self.fold(for: context)
        }
        .task {
            #if DEBUG
            // `PF_ACCESS_CHECK=all` runs the scripted checks of how the app reaches the sites
            // (`AccessChecks`): canned pages, its own files, nothing asked of any site.
            if AccessChecks.isRequested {
                await AccessChecks.run()
                return
            }
            // The developer self-test drives the browser tabs itself, so the app's own
            // automatic refresh stays off while it runs.
            if SelfTest.isRequested {
                await SelfTest.runIfRequested(model: model, layout: { layout })
                return
            }
            #endif
            // Sample data (the Stores tab's switch, or `PF_DEMO=1` in a debug build) reads
            // nothing from the network.
            if model.isDemo {
                DemoData.load(into: model)
                #if DEBUG
                // `PF_AI_CHECK=1` runs the assistant's exchange with Claude against canned
                // answers (`AssistantDebug`): no key, nothing sent.
                await AssistantDebug.runChecksIfRequested(model: model)
                // `PF_AI_LIVE=1` sends the assistant's requests to Anthropic with a key that
                // is not one, to show the app reaches the API. Sample data only.
                await AssistantDebug.runLiveCheckIfRequested(model: model)
                // `PF_REFRESH_SAMPLE=running|done` shows a refresh part-way through, or just
                // over, with the tracked items as the ones checked. Nothing is read.
                if let state = ProcessInfo.processInfo.environment["PF_REFRESH_SAMPLE"] {
                    let retailer = model.activeRetailer
                    let items = model.watchlist.filter { $0.retailer == retailer }.prefix(4)
                        .map { (id: $0.id, title: $0.snapshot?.title ?? $0.title, summary: $0.snapshot.map(AppModel.checkSummary) ?? "no price shown") }
                    model.activity.showSample(store: model.selected[retailer], retailer: retailer, finished: state == "done", items: Array(items))
                }
                #endif
                return
            }
            model.start()
            #if DEBUG
            // `PF_LOOKUP=<code>` looks a code up at launch, standing in for a camera scan.
            if let code = ProcessInfo.processInfo.environment["PF_LOOKUP"] {
                try? await Task.sleep(for: .seconds(4))
                let record = await model.lookup(code)
                // `PF_EXTRAS=1` also saves the item and checks it at the other nearby stores.
                if ProcessInfo.processInfo.environment["PF_EXTRAS"] != nil, let snapshot = record?.snapshot {
                    let item = DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
                    if !model.isWatching(item) { model.toggleWatch(item) }
                    await model.checkNearbyStores(for: item, limit: 2)
                }
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.resume() }
        }
        // Told once: a saved file this build could not read, and what became of it.
        .alert("Some saved data could not be read", isPresented: Binding(
            get: { model.storageNotice != nil },
            set: { if !$0 { model.dismissStorageNotice() } }
        )) {
            Button("OK") { model.dismissStorageNotice() }
        } message: {
            Text(model.storageNotice ?? "")
        }
        .detailLaunchHook()
        .demoTourHook(tab: $tab)
        #if DEBUG
        .modifier(StoreMapLaunchHook())
        #endif
    }

    /// Debug builds can hide the marker for App Store screenshots (`PF_DEMO_NOBANNER=1`).
    /// Release builds always show it.
    private static var sampleMarkerHidden: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["PF_DEMO_NOBANNER"] != nil
        #else
        false
        #endif
    }

    private static func fold(for context: DeviceHingeContext) -> LayoutContext.Fold {
        guard let hinge = context.hinge else { return .none }
        if hinge.status == .partiallyOpen { return .partlyOpen }
        if hinge.status == .fullyOpen { return .flat }
        return .none
    }
}

/// The marker shown on every tab while sample data is on: a small label just above the tab
/// bar. (At the top it would sit over a screen's title once the list is scrolled.)
///
/// A phone on its side has no height to give it: there the label above the tab bar sat across
/// the middle of both panes, over the text. So in a short window the marker is a small one in
/// the bottom corner, level with the tab bar, and takes no room from the page.
private struct SampleDataMarker: ViewModifier {
    var showing: Bool
    @Environment(\.verticalSizeClass) private var heightClass

    /// The label's height as laid out, for the pages under it (`bottomMarkerHeight`).
    @State private var labelHeight: CGFloat = 0

    private var isShort: Bool { heightClass == .compact }

    func body(content: Content) -> some View {
        // One chain for both shapes, so turning the phone does not rebuild the tab under it.
        content
            .environment(\.bottomMarkerHeight, showing && !isShort ? labelHeight : 0)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showing, !isShort {
                    Label("Sample data. These items are invented.", systemImage: "flask")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: .capsule)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isStaticText)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height.rounded(.up)
                        } action: { height in
                            labelHeight = height
                        }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if showing, isShort {
                    Label("Sample data", systemImage: "flask")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: .capsule)
                        // The corner has room for this much and no more.
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .padding(.leading, 10)
                        .padding(.bottom, 3)
                        .ignoresSafeArea(.container, edges: .bottom)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Sample data. These items are invented.")
                        .accessibilityAddTraits(.isStaticText)
                }
            }
    }
}

#if DEBUG
/// `PF_STOREMAP=<aisle>,<aisle>` opens the store's map over the root view with those aisles
/// marked, for the store in play (with `PF_STOREMAP_STORE=<number>`, for that Home Depot
/// store's kept map). `PF_STOREMAP_VIEW=list` opens it as the list of aisles.
private struct StoreMapLaunchHook: ViewModifier {
    @Environment(AppModel.self) private var model
    private struct Shown: Identifiable {
        let id = UUID()
        var map: StoreFloorMap
        var marking: StoreMapSheet.Marking
    }

    @State private var shown: Shown?

    func body(content: Content) -> some View {
        content
            .task {
                let environment = ProcessInfo.processInfo.environment
                guard let aisles = environment["PF_STOREMAP"] else { return }
                try? await Task.sleep(for: .seconds(2))
                let number = environment["PF_STOREMAP_STORE"] ?? model.selected[.homeDepot]?.number
                guard let map = model.shelves.map(retailer: .homeDepot, store: number) else {
                    print("PF_STOREMAP no map kept for store \(number ?? "nil")")
                    return
                }
                let marked = aisles.split(separator: ",").map(String.init)
                let caption = environment["PF_STOREMAP_CAPTION"] ?? (marked.isEmpty ? nil : "Marked: \(ItemPlace.list(marked))")
                shown = Shown(map: map, marking: StoreMapSheet.Marking(aisles: marked, caption: caption, isEstimate: environment["PF_STOREMAP_ESTIMATE"] != nil))
            }
            .sheet(item: $shown) { shown in
                StoreMapSheet(map: shown.map, storeName: "Home Depot #\(shown.map.storeNumber)", marking: shown.marking)
            }
    }
}
#endif
