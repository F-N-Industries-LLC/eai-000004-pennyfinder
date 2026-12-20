import Foundation
import UIKit
import WebKit

enum ScrapeError: LocalizedError, Equatable {
    case timedOut(String)
    case blocked(String)
    case notFound(String)
    case storeNotSet(String)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let what):
            "Timed out \(what). Check the connection and try again."
        case .blocked(let site):
            // The Stores tab heads the section "Browser" and labels each button "Open <site>".
            "\(site) is asking for a human check, so CentSeeker has stopped reading it. Open the Stores tab, then Browser, then \(site). Complete the check on the page and close it, or tap Refresh in Deals."
        case .notFound(let what):
            "No product found for \(what)."
        case .storeNotSet(let what):
            "Couldn't switch the site to \(what)."
        case .unexpected(let detail):
            detail
        }
    }
}

/// One in-app browser tab, one per site. It loads the site's ordinary public pages, exactly as
/// Safari would, and reads what those pages display. It never calls a site's private APIs
/// itself, and it loads nothing while the site's human-check flag is set (`SiteGate`).
final class WebSession: NSObject, WKNavigationDelegate {
    let site: Site
    var name: String { site.title }
    let webView: WKWebView

    /// PennyCentral's one tab. The penny list and the Clearance Finder are both read in it,
    /// so the Browser section's PennyCentral button always opens the view a check appeared in.
    static let pennyCentral = WebSession(site: .pennyCentral)

    private enum LoadState: Equatable {
        case idle
        case provisional
        case committed
        case finished
        case failed(String)
    }

    private var loadState = LoadState.idle
    /// The HTTP status of the page in the tab, when the site gave one.
    private var mainFrameStatus: Int?

    /// Statuses a site answers with when it wants a person, or wants the visitor to slow
    /// down. Either way the app stops and hands the page to the user.
    private static let refusalStatuses: Set<Int> = [403, 429]

    init(site: Site) {
        self.site = site
        let configuration = WKWebViewConfiguration()
        // The default data store keeps cookies between launches, so the chosen store sticks.
        configuration.websiteDataStore = .default()
        // The web view keeps its standard in-app browser identity; the wide frame below is what
        // makes the sites lay out their full pages, with stock counts and aisle locations.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // A video that does start plays where it sits in the page. Without this an iPhone
        // plays every video full screen, so an advert's player could take over the app.
        configuration.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1180, height: 900), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        if site == .pennyCentral, AdBlocker.isOn { setAdBlocking(true) }
    }

    // MARK: Advertising (PennyCentral's tab only)

    /// The rules being compiled and added, so the first page waits for them.
    private var adRulesTask: Task<Void, Never>?
    private(set) var blocksAds = false

    /// Turns the advert rules on or off for this tab (`AdBlocker`). Only PennyCentral's tab
    /// has them; the retailers' tabs are left exactly as they were.
    func setAdBlocking(_ on: Bool) {
        guard site == .pennyCentral, on != blocksAds else { return }
        blocksAds = on
        #if DEBUG
        if Self.fake != nil { return }
        #endif
        let controller = webView.configuration.userContentController
        adRulesTask?.cancel()
        if on {
            adRulesTask = Task { @MainActor [weak self] in
                guard let rules = await AdBlocker.ruleList(), let self, blocksAds, !Task.isCancelled else { return }
                controller.removeAllContentRuleLists()
                controller.add(rules)
                #if DEBUG
                print("PF_ADBLOCK on: \(AdBlocker.adHosts.count) hosts, \(AdBlocker.hiddenSelectors.count) selectors")
                #endif
            }
        } else {
            adRulesTask = nil
            controller.removeAllContentRuleLists()
        }
    }

    /// True while the tab is on show in the Browser sheet, where the user can tap it.
    private var isOnShow: Bool { webView.superview is BrowserContainerView }

    // MARK: Placement

    /// Keeps the web view inside the app window (underneath the interface) so pages run their
    /// scripts normally. A web view that is not in a window is throttled by WebKit.
    func park() {
        // Leave it alone while the user has it open in the Browser sheet, or if already parked.
        if webView.superview is BrowserContainerView || webView.window != nil { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
        webView.frame = CGRect(x: 0, y: 0, width: 1180, height: 900)
        webView.isUserInteractionEnabled = false
        window.insertSubview(webView, at: 0)
    }

    /// Moves the web view into a visible container so the user can use the page directly.
    func present(in container: BrowserContainerView) {
        webView.removeFromSuperview()
        webView.isUserInteractionEnabled = true
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }

    func releaseFromContainer() {
        if webView.superview is BrowserContainerView {
            webView.removeFromSuperview()
        }
        park()
    }

    // MARK: Navigation

    /// Starts loading a page and returns once the new document has replaced the old one.
    /// Page content often arrives later; callers poll for it with `poll`.
    ///
    /// Nothing is loaded while the site's human-check flag is set: the call throws
    /// `ScrapeError.blocked` at once. A page the site answers with 403 or 429 sets the flag.
    func load(_ url: URL, timeout: TimeInterval = 35) async throws {
        let leaving = url.scheme == "about"
        if !leaving {
            if SiteGate.shared.readingPaused { throw CancellationError() }
            if SiteGate.shared.isBlocked(site) { throw ScrapeError.blocked(site.title) }
            #if DEBUG
            SiteGate.shared.noteLoad(site, url)
            if let fake = Self.fake {
                fakeURL = url
                try fake.load(url, site: site)
                return
            }
            #endif
        }
        #if DEBUG
        if Self.fake != nil {
            fakeURL = nil
            return
        }
        #endif
        park()
        // The advert rules are in place before the first page asks for anything.
        if !leaving { await adRulesTask?.value }
        if !leaving { PageActivity.shared.opening(site) }
        loadState = .provisional
        mainFrameStatus = nil
        webView.load(URLRequest(url: url))
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            switch loadState {
            case .committed, .finished:
                if !leaving, takeRefusal() { throw reportBlocked() }
                if !leaving { PageActivity.shared.reading(site) }
                return
            case .failed(let message):
                throw ScrapeError.unexpected("\(name) failed to load: \(message)")
            case .idle, .provisional:
                try await Task.sleep(for: .milliseconds(120))
            }
        }
        throw ScrapeError.timedOut("loading \(name)")
    }

    var currentURL: URL? {
        #if DEBUG
        if Self.fake != nil { return fakeURL }
        #endif
        return webView.url
    }

    /// True, once, when the site answered the page in the tab with a refusal status. The
    /// status is forgotten as it is reported: from then on the site's flag is what stops the
    /// app, and when the user clears the flag the old page's status must not set it again.
    private func takeRefusal() -> Bool {
        guard mainFrameStatus.map(Self.refusalStatuses.contains) ?? false else { return false }
        mainFrameStatus = nil
        return true
    }

    /// Sets the site's human-check flag and returns the error to throw. Every reader calls
    /// this where it recognizes a check, so the stop is recorded wherever the check is seen.
    func reportBlocked() -> ScrapeError {
        SiteGate.shared.report(site, page: currentURL)
        return ScrapeError.blocked(site.title)
    }

    /// Empties the tab, so nothing is read from a page that still holds state the user has
    /// just cleared.
    func blank() {
        guard let blank = URL(string: "about:blank") else { return }
        webView.load(URLRequest(url: blank))
    }

    /// Removes every cookie and all stored data the sites keep in the app's web views.
    static func clearSiteData() async {
        await WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
        )
    }

    #if DEBUG
    /// Canned pages for the scripted checks: when set, nothing is asked of any site. `load`
    /// and `evaluate` go to it instead of the web view, and everything above them (the
    /// readers, the gate, the pauses, the counts) runs as it does for real.
    protocol FakeWeb: AnyObject {
        func load(_ url: URL, site: Site) throws
        func evaluate(_ script: String, url: URL?, site: Site) -> String?
    }

    static var fake: (any FakeWeb)?
    private var fakeURL: URL?
    #endif

    /// The sites the app's browser tabs are for. A link the user taps that leads anywhere else
    /// opens in Safari, so the Browser sheet is not a general-purpose web browser.
    private static let homeSites = ["homedepot.com", "lowes.com", "pennycentral.com"]

    private static func isHomeSite(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return true }
        return homeSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // Only links the user taps are redirected. Page loads the app starts, redirects and the
        // sites' own embedded frames (sign-in, human checks) carry on untouched.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame != false,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
           !Self.isHomeSite(url) {
            decisionHandler(.cancel)
            // Nobody can tap a tab parked under the interface, so a "tapped link" there is
            // a page script's doing: an advert opening itself. It goes nowhere. Only a link
            // tapped in the Browser sheet is handed to Safari.
            if isOnShow { UIApplication.shared.open(url) }
            return
        }
        // With adverts blocked, PennyCentral's tab is also not taken to another site by the
        // page itself (an advert's redirect) while nobody is looking at it. The app only
        // ever sends this tab to PennyCentral's own pages.
        if blocksAds, !isOnShow, navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
           !Self.isHomeSite(url) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        // Only the status is noted; the page is shown whatever it is, so the user can see a
        // check and clear it in the Browser sheet.
        if navigationResponse.isForMainFrame {
            mainFrameStatus = (navigationResponse.response as? HTTPURLResponse)?.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loadState = .committed
        #if DEBUG
        if let url = webView.url, url.scheme != "about" {
            print("PF_COMMIT site=\(site.rawValue) status=\(mainFrameStatus.map(String.init) ?? "-") url=\(url.absoluteString)")
        }
        #endif
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadState = .finished
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        record(failure: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record(failure: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadState = .failed("the page process stopped")
    }

    private func record(failure error: Error) {
        let nsError = error as NSError
        // A cancelled load is just the previous page being replaced by the next one.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        // "Frame load interrupted" happens when a page redirects itself; the redirect carries on.
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
        loadState = .failed(error.localizedDescription)
    }

    // MARK: Reading the page

    /// Runs a script that returns a JSON string and decodes it. Throws `ScrapeError.blocked`
    /// without reading when the site is stopped for a human check, or has just answered with
    /// a refusal status.
    func read<T: Decodable>(_ script: String, as type: T.Type = T.self) async throws -> T {
        if takeRefusal() { throw reportBlocked() }
        if SiteGate.shared.isBlocked(site) { throw ScrapeError.blocked(site.title) }
        let text = try await evaluate(script)
        guard let data = text.data(using: .utf8) else {
            throw ScrapeError.unexpected("The page returned unreadable data.")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ScrapeError.unexpected("Couldn't read the \(name) page: \(error.localizedDescription)")
        }
    }

    func evaluate(_ script: String) async throws -> String {
        #if DEBUG
        if let fake = Self.fake {
            guard let text = fake.evaluate(script, url: fakeURL, site: site) else {
                throw ScrapeError.unexpected("The page script returned no text.")
            }
            return text
        }
        #endif
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value):
                    if let string = value as? String {
                        continuation.resume(returning: string)
                    } else {
                        continuation.resume(throwing: ScrapeError.unexpected("The page script returned no text."))
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Re-reads the page until `accept` is satisfied. Script errors while a page is mid-navigation
    /// are expected and simply retried. A human check is not: it ends the wait at once.
    func poll<T: Decodable>(
        _ script: String,
        as type: T.Type = T.self,
        timeout: TimeInterval,
        interval: Duration = .milliseconds(400),
        what: String,
        until accept: (T) throws -> Bool
    ) async throws -> T {
        let deadline = Date.now.addingTimeInterval(timeout)
        var last: T?
        while Date.now < deadline {
            try Task.checkCancellation()
            let value: T?
            do {
                value = try await read(script, as: T.self)
            } catch let error as ScrapeError where error.isBlocked {
                throw error
            } catch {
                value = nil
            }
            if let value {
                last = value
                if try accept(value) { return value }
            }
            try await Task.sleep(for: interval)
        }
        if let last, try accept(last) { return last }
        throw ScrapeError.timedOut(what)
    }
}

// MARK: - Permission requests from the sites

/// The retailers' pages ask for the phone's location (and sometimes more) on their own. The app
/// already knows which store to use and sets it on the site itself, so every such request is
/// declined quietly instead of interrupting the user with a prompt from a tab they can't see.
extension WebSession: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
}

/// The visible container the Browser sheet hands to a session.
final class BrowserContainerView: UIView {}

/// Runs page work one job at a time. Every reader uses the one shared queue, so the app has
/// one page on the go at any moment, across all three sites: a lookup the user asks for
/// waits for the page being read, and is answered before the next one is started.
final class SerialWork {
    static let shared = SerialWork()

    private var tail: Task<Void, Never>?

    func run<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            // The page's work is over when the job is, whether it was read or it failed.
            defer { PageActivity.shared.idle() }
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
