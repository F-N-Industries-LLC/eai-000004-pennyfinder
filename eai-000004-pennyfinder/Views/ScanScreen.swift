import PhotosUI
import SwiftUI

/// What the Scan screen's camera is looking for.
enum ScanMode: String, CaseIterable, Identifiable {
    /// A barcode on a package (or a typed number), looked up at the store.
    case barcode
    /// A shelf tag, photographed and read: paper color, date, WAS price.
    case tag

    static let storageKey = "scanMode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .barcode: "Barcode"
        case .tag: "Clearance tag"
        }
    }

    var symbol: String {
        switch self {
        case .barcode: "barcode.viewfinder"
        case .tag: "tag"
        }
    }
}

/// Scan a barcode (or type a number) and see what the store you're in shows for it, or read a
/// shelf tag and see what its color, date and WAS price add up to.
struct ScanScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ScanMode.storageKey) private var mode = ScanMode.barcode
    @State private var typed = ""
    /// The capture pane is on screen (this tab is showing and nothing is pushed over it).
    @State private var visible = false
    @State private var access = ScanCamera.access
    @FocusState private var typing: Bool
    /// The barcode camera's picture is on screen. Scrolled away to read a result, it is not,
    /// and the scanner rests until it is brought back.
    @State private var cameraOnScreen = true

    /// The lookup made by scanning a shelf tag's own barcode. Kept by record, not by code: the
    /// same SKU typed in, or looked up from a tag result, is not a scan of the tag's barcode.
    @State private var shelfTagRecord: UUID?

    @State private var tagCamera = TagCameraController()
    /// Every tag found in the last photo, best first.
    @State private var candidates: [TagReading] = []
    @State private var problem: TagScanProblem?
    @State private var problemCount = 0
    /// A picked photo is being opened.
    @State private var preparing = false
    /// The camera is taking the still. It has to keep running until the photo comes back, so
    /// this state alone never pauses it.
    @Environment(\.bottomMarkerHeight) private var markerHeight
    @State private var capturing = false
    @State private var torchOn = false
    @State private var picked: PhotosPickerItem?
    /// The photo picker's sheet is up. A sheet does not make the screen under it disappear,
    /// so the camera is told to rest (and the light goes out) by this.
    @State private var pickingPhoto = false
    #if DEBUG
    @State private var ranLaunchOptions = false
    #endif

    init() {
        #if DEBUG
        // `PF_SCAN=tag|barcode` opens in that mode.
        ScanDebug.applyModeOnce()
        #endif
    }

    var body: some View {
        AdaptivePanes {
            NavigationStack {
                capture
                    .reportsPaneInsets()
                    .navigationTitle("Scan")
                    // A centred title would sit off-centre in the left pane, so two panes use
                    // the leading large title the other tabs have.
                    .navigationBarTitleDisplayMode(layout.twoPane ? .large : .inline)
                    .onAppear {
                        visible = true
                        refreshAccess()
                    }
                    .onDisappear {
                        visible = false
                        switchTorch(false)
                    }
            }
        } secondary: {
            NavigationStack {
                resultPane
            }
        }
        .sensoryFeedback(trigger: model.latest?.id) { _, _ in
            guard let snapshot = model.latest?.snapshot else { return model.latest == nil ? nil : .error }
            return model.verdict(for: snapshot).level >= .pennyLead ? .success : .impact
        }
        .sensoryFeedback(trigger: model.latestTag?.id) { _, _ in
            guard let reading = model.latestTag else { return nil }
            return reading.hasClearanceMarks ? .success : .impact
        }
        .sensoryFeedback(.error, trigger: problemCount)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshAccess()
            } else {
                switchTorch(false)
            }
        }
        .onChange(of: mode) { _, _ in
            switchTorch(false)
            typing = false
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await read(item) }
        }
        #if DEBUG
        .task { await runLaunchOptions() }
        #endif
    }

    // MARK: State

    /// The fill of this screen's filled buttons: white text on it passes 4.5:1 in both
    /// appearances (`Color.appFill`).
    private var tint: Color { .appFill }

    /// The camera may run: this tab is in front and the app is active.
    private var isLive: Bool { visible && scenePhase == .active }

    private var cameraAccess: ScanCamera.Access {
        #if DEBUG
        if let forced = ScanDebug.accessOverride { return forced }
        #endif
        return access
    }

    private var isReadingTag: Bool { model.readingTag || preparing || capturing }

    /// The tag camera rests when the tab is hidden, while the photo picker is up and while
    /// a photo is being read, but not while it is still taking that photo.
    private var tagCameraPaused: Bool {
        Self.tagCameraRests(isLive: isLive, pickingPhoto: pickingPhoto, reading: model.readingTag || preparing)
    }

    static func tagCameraRests(isLive: Bool, pickingPhoto: Bool, reading: Bool) -> Bool {
        !isLive || pickingPhoto || reading
    }

    /// A tag has been read and is on show, so the camera rests.
    private var shownTag: TagReading? {
        isReadingTag ? nil : model.latestTag
    }

    private func refreshAccess() {
        access = ScanCamera.access
        guard access == .undetermined else { return }
        Task { access = await ScanCamera.requestAccess() }
    }

    private func switchTorch(_ on: Bool) {
        guard on || torchOn else { return }
        torchOn = ScanCamera.setTorch(on)
    }

    // MARK: Capture pane

    /// The capture pane also holds a result that scrolls by itself: a tag's, in one pane.
    private var captureHoldsResult: Bool {
        !layout.twoPane && mode == .tag && shownTag != nil
    }

    /// One pane, barcode mode: the camera, the number field and the item found are one page
    /// that scrolls as a whole, so the item can be read to its end.
    private var pageScrollsWhole: Bool {
        !layout.twoPane && mode == .barcode
    }

    /// Row IDs the barcode page can be scrolled to.
    private enum Anchor {
        static let top = "scan-top"
        static let result = "scan-result"
    }

    /// The scanner rests while this tab is hidden, a code is being looked up, a number is
    /// being typed, or the camera's picture has been scrolled off the screen.
    static func barcodeScannerRests(isLive: Bool, lookingUp: Bool, typing: Bool, cameraOnScreen: Bool) -> Bool {
        !isLive || lookingUp || typing || !cameraOnScreen
    }

    private var scannerPaused: Bool {
        Self.barcodeScannerRests(isLive: isLive, lookingUp: model.lookingUp != nil, typing: typing, cameraOnScreen: cameraOnScreen)
    }

    /// The camera's height on the scrolling page: about a third of the window, within limits
    /// that keep the number field and the start of the result on the first screen.
    static func cameraHeight(viewport: CGFloat) -> CGFloat {
        min(260, max(150, viewport * 0.34))
    }

    /// The capture pane. When it holds nothing that scrolls by itself, the whole pane scrolls
    /// if it has to: half of an unfolded iPhone Duo held upright, a phone on its side, or very
    /// large text leave less height than the camera and its buttons need, and they must never
    /// be pushed under the title or off the bottom. With room to spare the camera fills it.
    private var capture: some View {
        GeometryReader { proxy in
            if pageScrollsWhole {
                barcodePage(viewport: proxy.size)
            } else if captureHoldsResult {
                // One pane, a tag on show. The store, the mode buttons and "Scan another"
                // head the result and scroll away with it: fixed in place they took two
                // fifths of the screen and left the result a short window.
                tagResult(header: AnyView(tagResultHeader))
            } else {
                ScrollView {
                    // Less the sample-data label, which this pane is not told about: the
                    // pane's last line sat under it.
                    FillOrScroll(viewport: max(0, proxy.size.height - markerHeight)) {
                        captureStack
                    }
                    .padding(.bottom, markerHeight)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    /// The barcode page in one pane. Everything is in one scroll view: scrolling down to read
    /// the item takes the camera off the screen, which rests the scanner (it would otherwise
    /// go on reading whatever the phone is pointed at), and a pill offers the way back.
    private func barcodePage(viewport: CGSize) -> some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 0) {
                    StoreBanner()
                        .padding(.horizontal)
                        .padding(.top, 10)
                        .id(Anchor.top)

                    ScanModePicker(mode: $mode)
                        .padding(.horizontal)
                        .padding(.vertical, 10)

                    barcodeCamera
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.cameraHeight(viewport: viewport.height))
                        .clipShape(.rect(cornerRadius: 16))
                        .padding(.horizontal)
                        // Half the picture gone is the camera gone: nobody aims with a sliver.
                        .onScrollVisibilityChange(threshold: 0.5) { visible in
                            cameraOnScreen = visible
                            if !visible { switchTorch(false) }
                        }
                    entry
                        .padding()
                    Divider()
                    barcodeResultInline(viewport: viewport)
                        .id(Anchor.result)
                }
                // Room for the sample-data label, so the page's last line clears it.
                .padding(.bottom, markerHeight)
            }
            .scrollDismissesKeyboard(.interactively)
            .environment(\.hostScrollProxy, scroller)
            .overlay(alignment: .bottom) {
                if !cameraOnScreen, cameraAccess == .ready {
                    ScanPausedPill {
                        withAnimation(.snappy) { scroller.scrollTo(Anchor.top, anchor: .top) }
                    }
                    .padding(.bottom, 10 + markerHeight)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: cameraOnScreen)
            .onDisappear { cameraOnScreen = true }
            #if DEBUG
            .task {
                // `PF_SCAN_SCROLL=<section>` starts the page scrolled to a part of the result,
                // which takes the camera off screen: the paused pill and a resting scanner.
                guard let target = ScanDebug.scrollTarget else { return }
                for _ in 0..<2 {
                    try? await Task.sleep(for: .milliseconds(1200))
                    if let section = DetailSection(rawValue: target) {
                        scroller.scrollTo(section, anchor: .top)
                    } else {
                        scroller.scrollTo(Anchor.result, anchor: .top)
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))
                print("PF_SCAN_SCROLL \(target): camera on screen \(cameraOnScreen), scanner resting \(scannerPaused)")
            }
            #endif
        }
    }

    /// The result on the scrolling page: the item's page set into this one, or a short
    /// message with room around it.
    @ViewBuilder
    private func barcodeResultInline(viewport: CGSize) -> some View {
        if let record = model.latest {
            notices(for: record)
            if let snapshot = record.snapshot {
                ProductDetailView(
                    item: DetailItem(lead: model.lead(matching: snapshot), snapshot: pageSnapshot(snapshot, for: record)),
                    embedded: true
                )
                .id(record.id)
            } else {
                PanePlaceholder(
                    title: "Nothing found",
                    message: record.failure ?? "No product matched \(record.code).",
                    symbol: "magnifyingglass"
                )
                .frame(minHeight: 260)
            }
        } else if let code = model.lookingUp {
            VStack(spacing: 12) {
                ProgressView()
                Text("Checking \(code) at \(model.activeStore?.title ?? model.activeRetailer.shortName)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            PanePlaceholder(
                title: "Scan an item",
                message: "The price, stock and aisle for your store appear here. Scroll down to read it; the camera rests while it is off screen.",
                symbol: "barcode.viewfinder"
            )
            .frame(minHeight: 260)
        }
    }

    private var captureStack: some View {
        VStack(spacing: 0) {
            StoreBanner()
                .padding(.horizontal)
                .padding(.top, 10)

            ScanModePicker(mode: $mode)
                .padding(.horizontal)
                .padding(.vertical, 10)

            switch mode {
            case .barcode:
                // Two panes: the camera has the pane, and the result has the other one. (One
                // pane is `barcodePage`.) The pane scrolls when it is short, so the camera can
                // leave the screen here too, and the scanner rests when it does.
                barcodeCamera
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 130, maxHeight: .infinity)
                    .clipShape(.rect(cornerRadius: 16))
                    .padding(.horizontal)
                    .onScrollVisibilityChange(threshold: 0.5) { visible in
                        cameraOnScreen = visible
                    }
                entry
                    .padding()
            case .tag:
                if shownTag != nil {
                    // Two panes only: in one pane the result has the page (`tagResultHeader`).
                    tagPausedCard
                } else {
                    tagCameraArea
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 160, maxHeight: .infinity)
                        .clipShape(.rect(cornerRadius: 16))
                        .padding(.horizontal)
                    tagControls
                        .padding()
                    if !layout.twoPane {
                        tagStatusLine
                    }
                }
            }
        }
    }

    /// The live picture, or a still standing in for it in debug builds on a device with no camera.
    @ViewBuilder
    private func livePicture<Camera: View>(@ViewBuilder _ camera: () -> Camera) -> some View {
        #if DEBUG
        if let still = ScanDebug.preview {
            Color.black
                .overlay {
                    Image(uiImage: still)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .accessibilityHidden(true)
        } else {
            camera()
        }
        #else
        camera()
        #endif
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: .capsule)
            .padding(8)
    }

    // MARK: Barcode mode

    @ViewBuilder
    private var barcodeCamera: some View {
        switch cameraAccess {
        case .ready:
            ZStack(alignment: .bottom) {
                livePicture {
                    BarcodeScannerView(isPaused: scannerPaused) { code in
                        Task { await lookUp(code) }
                    }
                }
                hint(model.lookingUp == nil ? "Point at the barcode on the package or shelf tag" : "Looking up \(model.lookingUp ?? "")…")
            }
        case .undetermined:
            ScanCameraPlaceholder(
                symbol: "barcode.viewfinder",
                message: "Allow the camera to scan barcodes, or type the number below.",
                action: .allow { Task { access = await ScanCamera.requestAccess() } }
            )
        case .denied:
            ScanCameraPlaceholder(
                symbol: "barcode.viewfinder",
                message: "Camera access is off. Allow it in Settings to scan, or type the number below.",
                action: .settings
            )
        case .unsupported:
            ScanCameraPlaceholder(
                symbol: "barcode.viewfinder",
                message: "This device has no barcode camera. Type the UPC, SKU or item number below."
            )
        }
    }

    private var entry: some View {
        HStack(spacing: 10) {
            TextField("UPC, \(model.activeRetailer.skuLabel) or model", text: $typed)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($typing)
                .submitLabel(.search)
                .onSubmit(submit)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
            Button(action: submit) {
                if model.lookingUp != nil {
                    ProgressView()
                } else {
                    Text("Look up")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
            .frame(minHeight: 44)
            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || model.lookingUp != nil)
        }
    }

    private func submit() {
        let code = typed.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        typing = false
        Task {
            await lookUp(code)
            typed = ""
        }
    }

    /// Looks a scanned or typed code up, remembering whether it was a shelf tag's own barcode.
    private func lookUp(_ raw: String) async {
        let isShelfTag = BarcodeNormalizer.normalize(raw)?.isShelfTag == true
        guard let record = await model.lookup(raw) else { return }
        shelfTagRecord = isShelfTag ? record.id : nil
    }

    @ViewBuilder
    private var barcodeResult: some View {
        if let record = model.latest {
            if let snapshot = record.snapshot {
                ProductDetailView(item: DetailItem(lead: model.lead(matching: snapshot), snapshot: pageSnapshot(snapshot, for: record)))
                    .id(record.id)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        notices(for: record)
                    }
            } else {
                VStack(spacing: 0) {
                    notices(for: record)
                    PanePlaceholder(
                        title: "Nothing found",
                        message: record.failure ?? "No product matched \(record.code).",
                        symbol: "magnifyingglass"
                    )
                }
            }
        } else if let code = model.lookingUp {
            VStack(spacing: 12) {
                ProgressView()
                Text("Checking \(code) at \(model.activeStore?.title ?? model.activeRetailer.shortName)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            PanePlaceholder(
                title: "Scan an item",
                message: "The price, stock and aisle for your store appear here.",
                symbol: "barcode.viewfinder"
            )
        }
    }

    // MARK: Barcode notices

    private enum UPCCheck {
        case same(String)
        case different(package: String, tag: String)
    }

    /// How the note the lookup adds to an item found by a shelf tag's barcode begins
    /// (`AppModel.shelfTagCodeNote`, which is private to the model).
    static let shelfTagNoteStart = "That was the shelf tag's own barcode"

    /// The warning the notice above the result gives, in one place.
    static let shelfTagNoticeMessage = "It finds the item here, but never scan it at self-checkout: it is the tag's own code, not the product's UPC. Scan the UPC on the package."

    /// The snapshot as the page under the notices shows it. While the shelf-tag notice is up,
    /// the note the lookup added to say the same thing is left out, so the warning is given
    /// once, by the notice, which also carries "Read this tag". Nothing saved is changed.
    private func pageSnapshot(_ snapshot: ProductSnapshot, for record: ScanRecord) -> ProductSnapshot {
        wasShelfTagBarcode(record) ? Self.withoutShelfTagNote(snapshot) : snapshot
    }

    static func withoutShelfTagNote(_ snapshot: ProductSnapshot) -> ProductSnapshot {
        var page = snapshot
        page.notes.removeAll { $0.hasPrefix(shelfTagNoteStart) }
        return page
    }

    private func wasShelfTagBarcode(_ record: ScanRecord) -> Bool {
        #if DEBUG
        if ScanDebug.notice == "shelftag" { return true }
        #endif
        return shelfTagRecord == record.id
    }

    /// Compares the package UPC just scanned with the UPC on the tag read before it, when both
    /// belong to the same SKU.
    private func upcCheck(for record: ScanRecord) -> UPCCheck? {
        #if DEBUG
        if ScanDebug.notice == "same" { return .same("840011200031") }
        if ScanDebug.notice == "different" { return .different(package: "840011200031", tag: "840011200048") }
        if ScanDebug.notice != nil { return nil }
        #endif
        guard let tag = model.latestTag, tag.retailer == record.retailer,
              let tagUPC = tag.upc, let tagSKU = tag.sku,
              let sku = record.snapshot?.sku, TagRules.shortSKU(sku) == TagRules.shortSKU(tagSKU),
              let code = BarcodeNormalizer.normalize(record.code),
              code.kind != .storeNumber, !wasShelfTagBarcode(record) else { return nil }
        return code.digits == tagUPC ? .same(tagUPC) : .different(package: code.digits, tag: tagUPC)
    }

    private var latestHasNotice: Bool {
        guard let record = model.latest else { return false }
        return wasShelfTagBarcode(record) || upcCheck(for: record) != nil
    }

    @ViewBuilder
    private func notices(for record: ScanRecord) -> some View {
        let shelfTag = wasShelfTagBarcode(record)
        let check = upcCheck(for: record)
        if shelfTag || check != nil {
            VStack(spacing: 8) {
                if shelfTag {
                    ScanNotice(
                        symbol: "tag.slash.fill", color: .orange,
                        title: "That was the shelf tag's barcode",
                        message: Self.shelfTagNoticeMessage,
                        actionTitle: "Read this tag", action: readThisTag
                    )
                }
                switch check {
                case .same(let upc)?:
                    ScanNotice(
                        symbol: "checkmark.circle.fill", color: .green,
                        title: "Same UPC as the tag",
                        message: "This package carries the UPC printed on the tag you read (\(upc))."
                    )
                case .different(let package, let tag)?:
                    ScanNotice(
                        symbol: "exclamationmark.triangle.fill", color: .orange,
                        title: "Different UPC from the tag",
                        message: "One SKU can have two UPCs and they can ring differently. Package \(package), tag \(tag)."
                    )
                case nil:
                    EmptyView()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func readThisTag() {
        scanAnother()
        mode = .tag
    }

    // MARK: Tag mode: capture

    @ViewBuilder
    private var tagCameraArea: some View {
        ZStack {
            switch isReadingTag && cameraAccess != .ready ? ScanCamera.Access.ready : cameraAccess {
            case .ready where cameraAccess != .ready:
                // A picked photo is being read on a device with no camera picture to show.
                Rectangle()
                    .fill(.quaternary.opacity(0.5))
            case .ready:
                livePicture {
                    TagCameraView(isPaused: tagCameraPaused, controller: tagCamera)
                }
                // Stacked, so the guide never runs under the hint at large text sizes.
                VStack(spacing: 0) {
                    TagFrameGuide()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, isReadingTag ? 16 : 4)
                    if !isReadingTag {
                        hint(tagCamera.tagsInView > 0
                             ? "Tag in view. Hold steady and tap Read tag"
                             : "Fill the frame with one tag and hold steady")
                    }
                }
            case .undetermined:
                ScanCameraPlaceholder(
                    symbol: "camera.viewfinder",
                    message: "Allow the camera to read a tag, or choose a photo of one.",
                    action: .allow { Task { access = await ScanCamera.requestAccess() } }
                )
            case .denied:
                ScanCameraPlaceholder(
                    symbol: "camera.viewfinder",
                    title: "Camera access is off",
                    message: "Reading a tag live needs the camera. Allow it in Settings, or choose a photo of a tag instead.",
                    action: .settings
                )
            case .unsupported:
                ScanCameraPlaceholder(
                    symbol: "photo.on.rectangle.angled",
                    title: "No camera on this device",
                    message: "Choose a photo of a shelf tag and it is read the same way."
                )
            }
            if isReadingTag {
                let overPicture = cameraAccess == .ready
                if overPicture {
                    Rectangle()
                        .fill(.black.opacity(0.55))
                }
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(overPicture ? .white : nil)
                    Text("Reading the tag…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(overPicture ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var tagControls: some View {
        VStack(spacing: 10) {
            if cameraAccess == .ready {
                Button(action: captureTag) {
                    Label("Read tag", systemImage: "camera.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(tint)
                .disabled(isReadingTag)
            }
            HStack(spacing: 10) {
                if cameraAccess == .ready, hasTorch {
                    Button {
                        switchTorch(!torchOn)
                    } label: {
                        Label(torchOn ? "Light on" : "Light", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel(torchOn ? "Turn the light off" : "Turn the light on")
                }
                if cameraAccess == .ready {
                    photoPicker
                        .buttonStyle(.bordered)
                } else {
                    photoPicker
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                }
            }
            .disabled(isReadingTag)
        }
    }

    /// Opens the photo picker. Presented by this screen (not by a `PhotosPicker` button) so
    /// that the screen knows the sheet is up: the camera rests under it and the light goes out.
    private var photoPicker: some View {
        Button {
            switchTorch(false)
            pickingPhoto = true
        } label: {
            Label("Choose a photo", systemImage: "photo.on.rectangle")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }

    private var hasTorch: Bool {
        #if DEBUG
        if ScanDebug.preview != nil { return true }
        #endif
        return ScanCamera.hasTorch
    }

    /// One pane only: what happened, or what will appear, in the space under the controls.
    @ViewBuilder
    private var tagStatusLine: some View {
        if let problem {
            // The pane scrolls when this does not fit under the camera.
            TagProblemView(problem: problem, compact: true)
                .padding(.horizontal)
                .padding(.bottom, 12)
        } else {
            Text("The paper color, date and WAS price appear here once a tag is read, with what they add up to.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
                .padding(.bottom, 12)
        }
    }

    /// One pane, a tag on show: what stands above the result and scrolls with it.
    private var tagResultHeader: some View {
        VStack(spacing: 0) {
            StoreBanner()
                .padding(.horizontal)
                .padding(.top, 10)
            ScanModePicker(mode: $mode)
                .padding(.horizontal)
                .padding(.vertical, 10)
            tagPausedBar
            Divider()
        }
    }

    /// One pane: the camera gives its room to the result, and this row brings it back.
    private var tagPausedBar: some View {
        HStack(spacing: 10) {
            // At the largest text sizes the two do not fit side by side (the button's words
            // were cut to "Sc an a…"): the button, which says what it does, has the row.
            if !typeSize.isAccessibilitySize {
                Label("Camera paused", systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Button(action: scanAnother) {
                Label("Scan another", systemImage: "camera.viewfinder")
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
            .frame(minHeight: 44)
            .accessibilityHint("The camera is paused while this tag is showing")
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    /// Two panes: the result has its own pane, so the camera's place says why it stopped.
    private var tagPausedCard: some View {
        // With room, a card that fills the camera's place. In a short pane (a phone on its
        // side) one row, so "Scan another" is on the first screen and not under the tab bar.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 12) {
                Image(systemName: "pause.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("The camera is paused while this tag is showing.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: scanAnother) {
                    Label("Scan another", systemImage: "camera.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(tint)
            }
            .padding()
            HStack(spacing: 10) {
                Label("Camera paused", systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(action: scanAnother) {
                    Label("Scan another", systemImage: "camera.viewfinder")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(tint)
                .frame(minHeight: 44)
                .accessibilityHint("The camera is paused while this tag is showing")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        .padding(.horizontal)
        .padding(.bottom)
    }

    // MARK: Tag mode: reading

    private func captureTag() {
        guard !isReadingTag else { return }
        capturing = true
        Task {
            #if DEBUG
            if let still = ScanDebug.preview, let photo = ScanPhoto(still) {
                capturing = false
                await read(photo)
                return
            }
            #endif
            let photo: ScanPhoto
            do {
                // The camera is still running here: `capturing` does not pause it.
                photo = try await tagCamera.capturePhoto()
            } catch {
                capturing = false
                switchTorch(false)
                fail(.camera(error.localizedDescription))
                return
            }
            // Hand over to the reader in one step, so the screen never drops back to the
            // live camera between the photo and the reading.
            preparing = true
            capturing = false
            switchTorch(false)
            await read(photo)
            preparing = false
        }
    }

    private func read(_ item: PhotosPickerItem) async {
        guard !isReadingTag else { return }
        preparing = true
        defer { preparing = false }
        // The camera stops while a photo is read, and the light goes out with it.
        switchTorch(false)
        guard let data = try? await item.loadTransferable(type: Data.self), let photo = ScanPhoto.decode(data) else {
            fail(.unreadablePhoto)
            return
        }
        await read(photo)
    }

    private func read(_ photo: ScanPhoto) async {
        guard !model.readingTag else { return }
        problem = nil
        candidates = []
        let readings = await model.readTag(photo.image, orientation: photo.orientation)
        if readings.isEmpty {
            fail(.noTagFound)
        } else {
            candidates = readings
        }
    }

    private func fail(_ reason: TagScanProblem) {
        problem = reason
        problemCount += 1
    }

    private func scanAnother() {
        model.dismissTag()
        candidates = []
        problem = nil
    }

    // MARK: Result pane

    @ViewBuilder
    private var resultPane: some View {
        switch mode {
        case .barcode: barcodeResult
        case .tag: tagResult()
        }
    }

    @ViewBuilder
    private func tagResult(header: AnyView? = nil) -> some View {
        if let reading = shownTag {
            TagResultView(reading: reading, onScanAnother: scanAnother, top: header)
                .id(reading.id)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if candidates.count > 1, candidates.contains(where: { $0.id == reading.id }) {
                        TagCandidateBar(candidates: candidates.map(latestVersion), selected: reading.id, select: show)
                    }
                }
        } else if isReadingTag {
            VStack(spacing: 12) {
                ProgressView()
                Text("Reading the tag…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem {
            ScrollView {
                TagProblemView(problem: problem, compact: false)
                    .padding()
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            PanePlaceholder(
                title: "Read a clearance tag",
                message: "The paper color, date and WAS price appear here, with what they add up to.",
                symbol: "tag"
            )
        }
    }

    /// A reading the user has since corrected is kept in the tag log under the same id.
    private func latestVersion(_ candidate: TagReading) -> TagReading {
        if candidate.id == model.latestTag?.id, let latest = model.latestTag { return latest }
        return model.tracker.tagLog.first { $0.id == candidate.id } ?? candidate
    }

    /// Shows another of the tags found in the same photo.
    private func show(_ candidate: TagReading) {
        guard candidate.id != model.latestTag?.id else { return }
        model.noteTag(latestVersion(candidate))
    }

    // MARK: Launch options

    #if DEBUG
    private func runLaunchOptions() async {
        guard !ranLaunchOptions else { return }
        ranLaunchOptions = true
        // `PF_SCAN_LANDSCAPE=1` turns the window on its side, which is wide enough for two panes.
        if ScanDebug.landscape { ScanDebug.requestLandscape() }
        if ScanDebug.runsChecks { ScanDebug.runChecks() }
        guard ScanDebug.tagFile != nil || ScanDebug.state != nil || ScanDebug.sampleTagName != nil || ScanDebug.scanCode != nil else { return }
        // Let the sample data (if asked for) load first.
        try? await Task.sleep(for: .milliseconds(500))

        // `PF_TAG_SAMPLE=<name>` shows a built reading as if it had just been scanned.
        if let name = ScanDebug.sampleTagName, let sample = ScanDebug.sampleTag(name, model: model) {
            mode = .tag
            scanAnother()
            model.activeRetailer = sample.retailer
            model.noteTag(sample)
        }
        // `PF_SCAN_CODE=<code>` looks a code up as the barcode camera would (sample data only).
        if let code = ScanDebug.scanCode, model.isDemo {
            mode = .barcode
            await lookUp(code)
            if let record = model.latest {
                let held = record.snapshot?.notes.count { $0.hasPrefix(Self.shelfTagNoteStart) } ?? 0
                let shown = record.snapshot.map { pageSnapshot($0, for: record).notes.count { $0.hasPrefix(Self.shelfTagNoteStart) } } ?? 0
                print("PF_SCAN_CODE \(code): shelf tag notice \(wasShelfTagBarcode(record)), note held by the record \(held), note on the page shown \(shown), found \(record.snapshot != nil)")
            }
        }

        switch ScanDebug.state {
        case "empty":
            scanAnother()
            model.dismissLatest()
        case "notag":
            scanAnother()
            problem = .noTagFound
        case "reading":
            scanAnother()
            preparing = true
        case "denied", "ask":
            scanAnother()
        case "picker":
            // The photo picker's sheet over the tag camera: the camera must rest under it.
            scanAnother()
            mode = .tag
            pickingPhoto = true
            try? await Task.sleep(for: .milliseconds(300))
            // (The scene phase is not readable from here, so the tab is taken as showing.)
            print("PF_SCAN_STATE picker: sheet up \(pickingPhoto), camera rests under it \(Self.tagCameraRests(isLive: true, pickingPhoto: pickingPhoto, reading: false)), light on \(torchOn)")
        case "several":
            let log = model.tracker.tagLog
            if let current = model.latestTag, log.count > 1 {
                candidates = [current] + log.filter { $0.id != current.id }.prefix(3)
            }
        default:
            break
        }

        if let file = ScanDebug.tagFile {
            mode = .tag
            scanAnother()
            if let photo = ScanPhoto.load(URL.documentsDirectory.appending(path: file)) {
                await read(photo)
                if let pick = ScanDebug.tagPick, candidates.indices.contains(pick) {
                    show(candidates[pick])
                }
            } else {
                fail(.unreadablePhoto)
            }
        }
    }
    #endif
}

// MARK: - Pieces

/// Inside a scroll view: gives its content the whole visible height when the content can fit
/// in it (so a flexible part, the camera, fills what is left), and the content's own least
/// height when it cannot (so the camera shrinks to its minimum first, and only then does the
/// pane scroll).
struct FillOrScroll: Layout {
    /// The height of the scroll view's visible area.
    var viewport: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = proposal.width ?? content.sizeThatFits(.unspecified).width
        let least = content.sizeThatFits(ProposedViewSize(width: width, height: 0)).height
        return CGSize(width: width, height: max(viewport, least))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// "Barcode" or "Clearance tag". Drawn as two chips so it does not read as a second copy of
/// the retailer switch above it.
struct ScanModePicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var mode: ScanMode

    var body: some View {
        // Side by side, or one above the other at the largest text sizes, where half the
        // width cut the names to "Barc…" and "Clea…".
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        row {
            ForEach(ScanMode.allCases) { option in
                let selected = option == mode
                Button {
                    mode = option
                } label: {
                    Label(option.label, systemImage: option.symbol)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .background(
                            selected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                            in: .capsule
                        )
                        .overlay {
                            if selected {
                                Capsule().strokeBorder(.tint.opacity(0.6), lineWidth: 1)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scan mode")
    }
}

/// Stands where the camera would be when it cannot be shown.
struct ScanCameraPlaceholder: View {
    enum Action {
        /// Ask for camera access.
        case allow(() -> Void)
        /// Open this app's page in Settings.
        case settings
    }

    var symbol: String
    var title: String?
    var message: String
    var action: Action?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch action {
            case .allow(let ask)?:
                Button("Allow camera", action: ask)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            case .settings?:
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open Settings", destination: url)
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                }
            case nil:
                EmptyView()
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5))
    }
}

/// A short message pinned above a barcode result.
struct ScanNotice: View {
    var symbol: String
    var color: Color
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}

/// Shown over the barcode page while its camera is scrolled off the screen: the scanner is
/// resting, and one tap brings the camera back.
struct ScanPausedPill: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Scanning paused · Back to camera", systemImage: "pause.circle.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(.regularMaterial, in: .capsule)
                .overlay(Capsule().strokeBorder(.quaternary))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scanning is paused while the camera is off screen")
        .accessibilityHint("Scrolls back to the camera")
    }
}
