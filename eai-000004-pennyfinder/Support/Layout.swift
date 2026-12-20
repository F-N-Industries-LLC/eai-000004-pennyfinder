import SwiftUI
import UIKit

/// How the window is shaped right now, including the iPhone Duo's hinge.
///
/// The Duo has two very different screens: a compact cover display and a wide, nearly square
/// inner display that folds across the middle of its long side. The app shows one column on the
/// cover display and two panes on the inner display, split along the long side so each pane
/// sits on its own half of the fold.
struct LayoutContext: Equatable {
    enum Fold: Equatable {
        /// No hinge, or the hinge is reported closed (cover display in use).
        case none
        /// Opened flat.
        case flat
        /// Held part-way open, like a laptop or a book. Content should stay clear of the crease.
        case partlyOpen
    }

    var size: CGSize = .zero
    var fold: Fold = .none

    /// The window has been measured. Before that the size is zero, and bar buttons added then
    /// are laid out in a zero-size bar (UIKit logs a constraint conflict for each one).
    var isMeasured: Bool {
        size.width > 0 && size.height > 0
    }

    /// Big enough in both directions to be a tablet-like canvas (the Duo's inner display, an iPad).
    var isExpansive: Bool {
        min(size.width, size.height) >= 580
    }

    /// Show two panes side by side or stacked.
    var twoPane: Bool {
        isExpansive || size.width >= 640
    }

    /// Panes run along the longer side, so the split lands on the fold.
    var paneAxis: Axis {
        if isExpansive { return size.width >= size.height ? .horizontal : .vertical }
        return .horizontal
    }

    /// Space left empty over the crease when the device is held part-way open.
    var paneGap: CGFloat {
        fold == .partlyOpen && isExpansive ? 28 : 0
    }
}

extension EnvironmentValues {
    @Entry var layoutContext = LayoutContext()

    /// The height the sample-data label takes above the tab bar, or zero when it is not
    /// there. A navigation stack does not pass that inset on to its pages (measured: their
    /// bottom safe area is the tab bar's alone), so a page that fills its height or ends in
    /// text takes this off itself. Without it the last line sat under the label.
    @Entry var bottomMarkerHeight: CGFloat = 0
}

/// Two panes on a wide or unfolded screen; just the primary pane otherwise.
///
/// The panes split the whole screen in half, so on an unfolded iPhone Duo the seam sits on the
/// hinge. The primary pane keeps its identity when the second pane appears or disappears, so
/// folding or unfolding the phone doesn't reset what the user was looking at.
struct AdaptivePanes<Primary: View, Secondary: View>: View {
    @Environment(\.layoutContext) private var layout
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    var body: some View {
        let sideBySide = layout.paneAxis == .horizontal
        let stack = sideBySide
            ? AnyLayout(HStackLayout(spacing: layout.paneGap))
            : AnyLayout(VStackLayout(spacing: layout.paneGap))
        stack {
            primary
                // Panes placed beside each other all inherit the window's full safe area, so
                // the pane away from the tab rail is still handed the rail's inset on its inner
                // edge. That edge is the seam, not the screen edge, so the inset is ignored
                // here (for the bar) and in `reportsPaneInsets` (for the content). Widening the
                // pane under its neighbour instead hid the trailing bar button and pushed
                // centered content off center.
                .ignoresSafeArea(.container, edges: layout.twoPane ? (sideBySide ? .trailing : .bottom) : [])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if layout.twoPane {
                if layout.paneGap == 0 {
                    Divider()
                }
                secondary
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
            }
        }
        // Split the whole screen, not just the area beside the tab rail, so the panes are equal.
        .ignoresSafeArea(.container, edges: layout.twoPane ? (sideBySide ? .horizontal : .vertical) : [])
    }
}

/// Lets a primary pane's root content use the pane up to the seam. SwiftUI hands each pane the
/// window's whole safe area, including the inset kept for the tab rail on the far side of the
/// other pane, so a list in the primary pane kept a wide empty strip on its seam side and its
/// centered content sat off center.
private struct PaneContentInsets: ViewModifier {
    @Environment(\.layoutContext) private var layout

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.container, edges: layout.twoPane ? (layout.paneAxis == .horizontal ? .trailing : .bottom) : [])
    }
}

extension View {
    /// Put this on the root content inside a primary pane's navigation stack, so the content
    /// runs to the seam with its normal margins (see `PaneContentInsets`).
    func reportsPaneInsets() -> some View {
        modifier(PaneContentInsets())
    }
}

extension Color {
    /// CentSeeker's one accent, a deep teal, the same whichever retailer is in play.
    ///
    /// The app is not either retailer's, so it does not dress in either's brand color: the
    /// two are told apart by name (the retailer switch, the store's title), never by color.
    /// Teal keeps clear of both brands (Home Depot orange, Lowe's blue) and of the verdict
    /// colors, which use bronze, orange, amber, red, yellow and green, with green also
    /// meaning "in stock" and "price dropped".
    ///
    /// Its hue (about 168 degrees) is some 40 degrees from Lowe's blue, 35 from the system
    /// green and on the far side of the wheel from Home Depot orange.
    ///
    /// Two values, because one cannot serve both appearances:
    /// - Light: #0A6B5A. 6.4:1 on white and 5.8:1 on the grouped background (#F2F2F7); white
    ///   text on a button filled with it is 6.4:1.
    /// - Dark: #1B9B82. 6.1:1 on black, 4.9:1 on the raised list surface (#1C1C1E); white text
    ///   on a button filled with it is 3.5:1, about what the system blue gives in dark.
    static let appAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x1B / 255.0, green: 0x9B / 255.0, blue: 0x82 / 255.0, alpha: 1)
            : UIColor(red: 0x0A / 255.0, green: 0x6B / 255.0, blue: 0x5A / 255.0, alpha: 1)
    })

    /// The fill behind white text: filled (`.borderedProminent`) buttons and badges. The same
    /// as `appAccent` in light. In dark it is a deeper teal, #14846E, because white text on
    /// the dark accent is only 3.5:1; on #14846E it is 4.6:1, which passes 4.5:1 at any size.
    static let appFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x14 / 255.0, green: 0x84 / 255.0, blue: 0x6E / 255.0, alpha: 1)
            : UIColor(red: 0x0A / 255.0, green: 0x6B / 255.0, blue: 0x5A / 255.0, alpha: 1)
    })
}

extension Retailer {
    /// The app's accent. It is the same for both retailers on purpose (see `Color.appAccent`):
    /// this used to be Home Depot orange and Lowe's blue, which dressed the whole app in the
    /// brand of whichever retailer was selected. The name is kept so every caller follows the
    /// one accent; new code should use `.tint` or `Color.appAccent` directly.
    var tint: Color { .appAccent }

    var symbol: String {
        switch self {
        case .homeDepot: "hammer.fill"
        case .lowes: "wrench.and.screwdriver.fill"
        }
    }
}

extension PennyVerdict.Level {
    var color: Color {
        switch self {
        case .penny: Color(red: 0.72, green: 0.45, blue: 0.2)
        case .pennyLead: .orange
        case .possiblePenny: Color(red: 0.85, green: 0.5, blue: 0.1)
        case .finalMarkdown: .red
        case .clearance: Color(red: 0.75, green: 0.6, blue: 0.0)
        case .deal: .green
        case .regular: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .penny: "centsign.circle.fill"
        case .pennyLead: "dot.radiowaves.left.and.right"
        case .possiblePenny: "questionmark.circle.fill"
        case .finalMarkdown: "flame.fill"
        case .clearance: "tag.fill"
        case .deal: "arrow.down.circle.fill"
        case .regular: "equal.circle"
        }
    }
}

extension Date {
    /// "5 min ago"-style text for list footers.
    var agoText: String {
        // Under a minute the formatter says "now" ("Refreshed now") or counts seconds.
        if abs(timeIntervalSinceNow) < 60 { return "just now" }
        return formatted(.relative(presentation: .named))
    }
}

enum DistanceText {
    static func miles(_ meters: Double) -> String {
        let miles = meters / 1609.344
        if miles < 0.1 { return "here" }
        return String(format: miles < 10 ? "%.1f mi" : "%.0f mi", miles)
    }
}
