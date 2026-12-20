#if DEBUG
import SwiftUI
import UIKit

/// Moves the app by itself so a screen recording shows it in motion. Debug builds only.
///
/// `PF_TOUR` is a list of steps separated by `;`, run in order once the app has launched:
///
/// - `wait:<seconds>`
/// - `scroll:<pane>:<points>:<seconds>` scrolls a list by that many points (negative scrolls
///   back up). `<pane>` picks the list: 0 is the first from the leading edge, 1 the next.
///   Lists that have nothing to scroll are not counted.
/// - `top:<pane>:<seconds>` scrolls a list back to its start.
/// - `tab:<deals|scan|history|learn|stores>` switches tab.
///
/// Example: `PF_TOUR=wait:2;scroll:0:600:3;wait:1;tab:history;wait:2`.
/// Nothing here taps: screens that need a selection use their own launch hooks.
@Observable
final class DemoTour {
    static let shared = DemoTour()

    /// The tab the tour wants shown. `RootView` follows it.
    var tab: AppTab?

    private var started = false

    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PF_TOUR"] != nil
    }

    func runIfRequested() async {
        guard !started, let script = ProcessInfo.processInfo.environment["PF_TOUR"] else { return }
        started = true
        for step in script.split(separator: ";") {
            let parts = step.split(separator: ":").map(String.init)
            guard let name = parts.first else { continue }
            switch name {
            case "wait":
                await pause(parts.dropFirst().first.flatMap(Double.init) ?? 1)
            case "tab":
                if let tab = parts.dropFirst().first.flatMap(AppTab.init(rawValue:)) {
                    withAnimation { self.tab = tab }
                }
            case "scroll" where parts.count == 4:
                guard let pane = Int(parts[1]), let points = Double(parts[2]), let seconds = Double(parts[3]) else { continue }
                await scroll(pane: pane, by: points, over: seconds)
            case "top" where parts.count == 3:
                guard let pane = Int(parts[1]), let seconds = Double(parts[2]) else { continue }
                await scroll(pane: pane, by: nil, over: seconds)
            default:
                continue
            }
        }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    /// Scrolls frame by frame, easing in and out, so rows load and draw as they would under a finger.
    private func scroll(pane: Int, by points: Double?, over seconds: Double) async {
        let lists = Self.scrollableLists()
        guard lists.indices.contains(pane) else { return }
        let list = lists[pane]
        let start = list.contentOffset.y
        let top = -list.adjustedContentInset.top
        let bottom = max(top, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
        let end = points.map { min(max(start + $0, top), bottom) } ?? top
        guard abs(end - start) > 1 else { return }
        let frames = max(1, Int(seconds * 60))
        for frame in 1...frames {
            let t = Double(frame) / Double(frames)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: start + (end - start) * eased), animated: false)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// The lists on screen that have something to scroll, from the leading edge.
    private static func scrollableLists() -> [UIScrollView] {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden }
        var found: [(view: UIScrollView, frame: CGRect)] = []
        func visit(_ view: UIView, in window: UIWindow) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if let scroll = view as? UIScrollView, scroll.window != nil,
               scroll.contentSize.height > scroll.bounds.height + 40,
               scroll.bounds.height > 200, scroll.bounds.width > 200 {
                let frame = scroll.convert(scroll.bounds, to: window)
                if frame.intersects(window.bounds) { found.append((scroll, frame)) }
            }
            for child in view.subviews { visit(child, in: window) }
        }
        for window in windows { visit(window, in: window) }
        return found
            .sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
            .map(\.view)
    }
}

extension View {
    /// Attached once to the root view: runs `PF_TOUR` and lets it switch tabs.
    func demoTourHook(tab: Binding<AppTab>) -> some View {
        self
            .task {
                guard DemoTour.isRequested else { return }
                await DemoTour.shared.runIfRequested()
            }
            .onChange(of: DemoTour.shared.tab) { _, wanted in
                if let wanted { tab.wrappedValue = wanted }
            }
    }
}
#else
import SwiftUI

extension View {
    func demoTourHook(tab: Binding<AppTab>) -> some View { self }
}
#endif
