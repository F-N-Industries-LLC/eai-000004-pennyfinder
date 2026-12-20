import SwiftUI
import UIKit
import WebKit

/// Where you are, which store each retailer is set to, and the app's browser for each site.
struct StoresScreen: View {
    @Environment(AppModel.self) private var model
    @State private var browser: Site?
    @State private var placeQuery = ""
    @State private var confirmingClear = false
    @State private var siteDataCleared = false
    /// A store the user tapped while the phone is in another one, waiting for their answer.
    @State private var switching: StoreSwitch?
    @AppStorage(AdBlocker.settingKey) private var blocksAds = true

    /// A choice of store that goes against the one the phone is in.
    struct StoreSwitch: Identifiable, Hashable {
        var here: Store
        var to: Store
        var id: String { here.id + ">" + to.id }
    }

    /// What the app does with the sites, in the one wording used for it.
    static let readingStatement = "CentSeeker opens these sites' public pages in a web view, one page at a time, and reads what the page shows. Each site's terms of use apply, and some restrict automated reading."
    static let notAffiliated = "CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral."

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    locationSection
                    ForEach(Retailer.allCases) { retailer in
                        storeSection(for: retailer)
                    }
                    sourcesSection
                    AssistantSettingsSection()
                        .id("assistant")
                    browserSection
                        .id("browser")
                    sampleSection
                        .id("sample")
                    aboutSection
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Stores")
                .sheet(item: $browser) { site in
                    BrowserSheet(site: site)
                }
                .alert(
                    switching.map { "You're at \($0.here.title)" } ?? "",
                    isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
                    presenting: switching
                ) { change in
                    Button("Switch to \(change.to.title)") { model.choose(change.to) }
                    Button("Stay with this store", role: .cancel) {}
                } message: { change in
                    Text(Self.switchMessage(change))
                }
                #if DEBUG
                .task {
                    let environment = ProcessInfo.processInfo.environment
                    // PF_STORES_SHOW=assistant|browser|sample|about scrolls to that part, for screenshots.
                    if let part = environment["PF_STORES_SHOW"] {
                        try? await Task.sleep(for: .seconds(1))
                        proxy.scrollTo(part, anchor: .top)
                    }
                    // PF_STORES_CLEAR=1 opens the "Clear site data" confirmation.
                    if environment["PF_STORES_CLEAR"] != nil { confirmingClear = true }
                    // PF_STORES_SWITCH=ask taps another store while the phone is in one, which
                    // shows the question; =done answers it "Switch", to show the Stores tab after.
                    if let step = environment["PF_STORES_SWITCH"] {
                        try? await Task.sleep(for: .seconds(1))
                        if let here = model.atStore,
                           let other = (model.nearby[here.retailer] ?? []).first(where: { $0.id != here.id }) {
                            if step == "done" { model.choose(other) } else { tap(other) }
                        }
                    }
                    // PF_BROWSER=homeDepot|lowes|pennyCentral opens that site's Browser sheet.
                    if let site = environment["PF_BROWSER"].flatMap(Site.init(rawValue:)) { browser = site }
                    // PF_PLACE=76137 runs the ZIP/city store search at launch, for checks.
                    if let place = environment["PF_PLACE"], placeQuery.isEmpty {
                        placeQuery = place
                        try? await Task.sleep(for: .seconds(2))
                        await model.findStores(matching: place)
                    }
                }
                #endif
            }
        }
    }

    private var locationSection: some View {
        Section {
            if model.location.isDenied {
                Label("Location access is off, so the app can't tell which store you're in. Search for your store below, or turn location on.", systemImage: "location.slash")
                    .foregroundStyle(.secondary)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } else if let store = model.atStore {
                Label("You're at \(store.title)", systemImage: "location.fill")
                    .foregroundStyle(store.retailer.tint)
                if model.isOverridingAtStore, let chosen = model.activeStore, chosen.id != store.id {
                    // The user's own choice is standing in for the store the phone is in.
                    Text("Showing \(chosen.title) instead, because you chose it. It stays until you leave this store.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Use the store I'm in", systemImage: "location.fill") {
                        model.useStoreImIn()
                    }
                    .disabled(model.isDemo && !Self.allowsSampleStoreChoice)
                }
            } else if model.location.location != nil {
                Label("Not inside a Home Depot or Lowe's right now. Using the stores chosen below.", systemImage: "location")
                    .foregroundStyle(.secondary)
            } else {
                Label("Waiting for a location fix…", systemImage: "location")
                    .foregroundStyle(.secondary)
            }
            if let status = model.storeStatus {
                HStack {
                    ProgressView()
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error = model.storeError ?? model.location.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !model.location.isDenied {
                Button("Locate me again", systemImage: "arrow.clockwise") {
                    model.location.refresh()
                    if let fix = model.location.location {
                        Task { await model.updateStores(near: fix) }
                    }
                }
                .disabled(model.isDemo)
            }
            HStack(spacing: 12) {
                TextField("ZIP code or city", text: $placeQuery)
                    .textContentType(.postalCode)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit(searchPlace)
                Button("Find stores", action: searchPlace)
                    .buttonStyle(.bordered)
                    .disabled(placeQuery.trimmingCharacters(in: .whitespaces).isEmpty || model.storeStatus != nil || model.isDemo)
            }
            if let place = model.searchedPlace {
                Text("Showing stores near \(place.name). The nearest of each is chosen until you pick another.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Find your store")
        } footer: {
            Text("Your location, or the ZIP code or city you type, is sent to Apple Maps to find stores near you. On your phone it picks the store you are in when you arrive. You can still tap another store while you are there: the app asks first, then keeps your choice until you leave. The store in use is set on the retailer's site, and its number, city and state are used on PennyCentral. The developer never receives your location.")
        }
    }

    private func searchPlace() {
        let query = placeQuery
        Task { await model.findStores(matching: query) }
    }

    private func storeSection(for retailer: Retailer) -> some View {
        Section {
            let stores = model.nearby[retailer] ?? []
            if stores.isEmpty {
                if let selected = model.selected[retailer] {
                    storeRow(selected, chosen: true)
                } else {
                    Text("No \(retailer.shortName) stores found nearby yet.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(stores.prefix(6)) { store in
                    storeRow(store, chosen: model.selected[retailer]?.id == store.id)
                }
            }
            if model.isPinned(retailer) {
                Button("Go back to the nearest store automatically") {
                    model.unpin(retailer)
                }
                .font(.footnote)
            }
        } header: {
            // "Home Depot", as every other screen says it.
            Text(retailer.shortName)
        }
    }

    /// What the question says under its title. It names the store the app would switch to,
    /// says the switch is the user's to make, and says how long it lasts.
    static func switchMessage(_ change: StoreSwitch) -> String {
        let other = change.to.retailer == change.here.retailer ? "" : " That also switches the app to \(change.to.retailer.shortName)."
        return "CentSeeker picked this store because your phone is in it. Switch to \(change.to.title) anyway?\(other) Your choice stays until you leave here, and you can switch back in the Stores tab."
    }

    /// Sample data shows invented stores and lets nothing be chosen. A debug launch may
    /// allow it, to show the question in a screenshot.
    static var allowsSampleStoreChoice: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["PF_STORES_SWITCH"] != nil
        #else
        false
        #endif
    }

    /// The user tapped a store. When the phone is in another one, ask before going against
    /// it; the answer "Switch" is then the choice.
    private func tap(_ store: Store) {
        if let here = model.storeToConfirmLeaving(for: store) {
            switching = StoreSwitch(here: here, to: store)
        } else {
            model.choose(store)
        }
    }

    private func storeRow(_ store: Store, chosen: Bool) -> some View {
        Button {
            tap(store)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.title)
                        .font(.subheadline.weight(chosen ? .semibold : .regular))
                    // On one line where it fits. Where it does not (the row that also carries
                    // "You're here" and the tick), the street and the town take a line each.
                    ViewThatFits(in: .horizontal) {
                        Text(store.addressLine)
                            .lineLimit(1)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(store.street)
                            Text(store.townLine)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if model.atStore?.id == store.id {
                    // The store the phone is in, whether or not it is the one in use.
                    Label("You're here", systemImage: "location.fill")
                        .labelStyle(CompactLabelStyle())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let distance = model.distance(to: store) {
                    Text(DistanceText.miles(distance))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if chosen {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(store.retailer.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.isDemo && !Self.allowsSampleStoreChoice)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// Which outside records the Clearance list draws on.
    private var sourcesSection: some View {
        @Bindable var clearance = model.clearance
        return Section {
            Toggle("PennyCentral clearance records", isOn: $clearance.usesRecords)
                .disabled(model.isDemo)
            Toggle("Block ads on PennyCentral", isOn: $blocksAds)
                .onChange(of: blocksAds) { _, on in
                    WebSession.pennyCentral.setAdBlocking(on)
                }
        } header: {
            Text("Sources")
        } footer: {
            Text("Clearance records adds what PennyCentral's Clearance Finder page has recorded for your Home Depot to the Clearance list, labeled as a record with its age. Off, the list comes from homedepot.com alone. Reported pennies are separate and stay on.\n\nBlock ads stops the adverts, pop-ups and video players on PennyCentral's pages from loading in CentSeeker's browser, so they can no longer open over the app. The site's own content loads as before. PennyCentral is paid for by its adverts; visiting pennycentral.com in your own browser supports it.")
        }
    }

    /// The app's own browser, one button per site. The human-check message sends the user
    /// here by these exact names: "Open the Stores tab, then Browser, then <site>. Complete the
    /// check on the page and close it, or tap Refresh in Deals."
    private var browserSection: some View {
        Section {
            ForEach(Site.allCases) { site in
                Button {
                    browser = site
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open \(site.title)")
                            if model.gate.isBlocked(site) {
                                Text("Asking for a human check. CentSeeker has stopped reading it.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: model.gate.isBlocked(site) ? "hand.raised" : "safari")
                    }
                }
            }
            Button("Clear site data", systemImage: "trash", role: .destructive) {
                confirmingClear = true
            }
            // On the button, not the list: where it can be a popover it then points at the
            // button and not at the top of the page.
            .confirmationDialog("Clear site data?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear site data", role: .destructive) {
                    Task {
                        await model.clearSiteData()
                        siteDataCleared = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the cookies and stored data that Home Depot, Lowe's and PennyCentral keep in CentSeeker's browser, including a sign-in if you made one there. Your tracked items, tags and results are not touched.")
            }
            if siteDataCleared {
                Text("Site data cleared.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Browser")
        } footer: {
            Text("These are the pages CentSeeker reads, in its own browser. If a site asks you to confirm you are human, open it here and do that yourself. CentSeeker reads nothing more from that site until you close this browser or tap Refresh in Deals. Clear site data removes the cookies and stored data the three sites keep here.")
        }
    }

    /// The built-in sample items, for seeing how the app works without reading any site.
    private var sampleSection: some View {
        Section {
            Toggle("Show sample data", isOn: Binding(
                get: { model.isDemo },
                set: { model.setSampleData($0) }
            ))
        } header: {
            Text("Sample data")
        } footer: {
            Text("Shows invented items in every tab so you can see how the app works. While this is on, nothing is read from the sites, and your own tracked items, tags and results are kept as they are and come back when you turn it off.")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        Section("Penny hunting basics") {
            Group {
                Text("At Home Depot, a penny item is one the store's system has marked down to 1¢. PennyCentral's guide says these are meant to come off the shelf. A store may decline to sell one, and that is the store's call.")
                Text("No single sign is proof. A shopper's report, a deep markdown and a store page that shows the item unavailable but still priced each add a little. Only the price the register shows is certain.")
                Text("Price endings and yellow tags prove nothing by themselves. On a tag, the date and the WAS price tell you more than the ending.")
                Text("At Lowe's the bottom price is 2¢. The 7 to 13 week pattern shoppers report is Home Depot's only.")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            Link(destination: PennyListService.guideURL) {
                Label("Read PennyCentral's guide", systemImage: "arrow.up.right.square")
            }
            .font(.footnote)
        }

        Section("How it works") {
            Group {
                Text("Stores come from Apple Maps. Prices, stock and aisles are read from the public homedepot.com and lowes.com pages for your store.")
                Text("Reported pennies are shoppers' reports from PennyCentral's Penny List. Neither retailer publishes these prices, so a report is a tip, not a guarantee.")
                Text("Shelf tags are read on the phone. Photos of tags never leave it, and your tracked items, tag log and register log are stored only on this phone.")
                Text("The AI assistant is optional. Without an Anthropic key it ranks items on this phone and sends nothing. With your key, your request and what the app holds for your store go to Anthropic under your own account, only when you ask.")
                Text(Self.readingStatement)
                Text(Self.notAffiliated)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .id("about")
    }
}

/// Shows one of the app's browser tabs so the user can use the page directly.
///
/// Closing it is one of the two ways the user tells the app a human check is done (the other
/// is Refresh in Deals): `AppModel.browserClosed` then clears that site's flag.
struct BrowserSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var site: Site

    private var session: WebSession {
        switch site {
        case .homeDepot: model.client(for: .homeDepot).session
        case .lowes: model.client(for: .lowes).session
        // The penny list and the Clearance Finder are read in this one tab, so a check that
        // appeared on either is the page shown here.
        case .pennyCentral: WebSession.pennyCentral
        }
    }

    /// Nothing is in the tab: it was never used, or the app left the page it had read.
    private var isEmpty: Bool {
        session.webView.url.map { $0.scheme == "about" } ?? true
    }

    /// The page that showed the human check, when there is one, or the site's front page.
    private var startURL: URL {
        model.gate.blockedPage[site] ?? site.homeURL
    }

    /// Reload was tapped here, so a page is on its way even if the tab began empty.
    @State private var asked = false

    var body: some View {
        NavigationStack {
            BrowserContainer(session: session)
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    // An empty white page looked broken. Sample data opens no page by itself.
                    if model.isDemo, !asked, isEmpty {
                        ContentUnavailableView {
                            Label("No page open", systemImage: "flask")
                        } description: {
                            Text("Sample data is on, so CentSeeker opens no pages. Tap Reload above to open \(site.title) yourself.")
                                .font(.subheadline)
                        }
                        .background(.background)
                    }
                }
                .navigationTitle(site.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Back", systemImage: "chevron.backward") { session.webView.goBack() }
                        Button("Reload", systemImage: "arrow.clockwise") {
                            asked = true
                            if isEmpty {
                                session.webView.load(URLRequest(url: startURL))
                            } else {
                                session.webView.reload()
                            }
                        }
                    }
                }
                .onAppear {
                    // The user opening the browser is the user visiting the page, which is
                    // the one thing still allowed while the site is stopped. Sample data
                    // reads nothing, so the browser stays empty until Reload is tapped.
                    if isEmpty, !model.isDemo {
                        session.webView.load(URLRequest(url: startURL))
                    }
                }
                .onDisappear {
                    model.browserClosed(site)
                }
        }
    }
}

private struct BrowserContainer: UIViewRepresentable {
    var session: WebSession

    final class Coordinator {
        let session: WebSession
        init(session: WebSession) { self.session = session }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> BrowserContainerView {
        let container = BrowserContainerView()
        session.present(in: container)
        return container
    }

    func updateUIView(_ container: BrowserContainerView, context: Context) {}

    static func dismantleUIView(_ container: BrowserContainerView, coordinator: Coordinator) {
        // Hand the tab back so background lookups keep working after the sheet closes.
        coordinator.session.releaseFromContainer()
    }
}
