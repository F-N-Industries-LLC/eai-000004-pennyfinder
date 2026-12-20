import SwiftUI
import WebKit

/// The store's own map of itself, as its site draws it, with the aisles in question marked.
///
/// The drawing is the one the store's site showed for this store (`StoreFloorMap`), kept on
/// the phone and drawn here without loading anything. Beside it is the same map as a list:
/// each aisle and what the store keeps in it.
struct StoreMapSheet: View {
    /// What to mark on the map, and what to say it is.
    struct Marking: Identifiable {
        let id = UUID()
        /// Aisle numbers as any source writes them: "5" and "05" are the same aisle.
        var aisles: [String]
        /// A line for above the map: "Ceiling fans: aisle 3".
        var caption: String?
        /// The marked aisles are where the item's kind is shelved, not the item's own bay.
        var isEstimate = false
    }

    private enum Mode: String, CaseIterable, Identifiable {
        case drawing = "Map", list = "Aisles"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    var map: StoreFloorMap
    var storeName: String
    var marking: Marking
    @State private var mode = StoreMapSheet.launchMode

    private static var launchMode: Mode {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PF_STOREMAP_VIEW"] == "list" { return .list }
        #endif
        return .drawing
    }

    /// The marked aisles as the map numbers them.
    private var marked: Set<String> { Set(marking.aisles.map { Self.plain($0) }) }

    static func plain(_ aisle: String) -> String {
        Int(aisle.trimmingCharacters(in: .whitespaces)).map(String.init) ?? aisle
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if let caption = marking.caption {
                        Label(caption, systemImage: marking.isEstimate ? "location.magnifyingglass" : "mappin.and.ellipse")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if map.drawing != nil {
                        Picker("View", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 10)

                if let drawing = map.drawing, mode == .drawing {
                    StoreMapDrawing(html: Self.page(drawing, marked: marked))
                        .accessibilityLabel(spokenMap)
                } else {
                    aisleList
                }
                Text("\(storeName)'s own map, read \(map.readAt.agoText). Pinch to zoom. Stores move things: the signs in the aisle have the last word.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            .navigationTitle("Store map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var spokenMap: String {
        guard !marked.isEmpty else { return "The store's map. The Aisles view lists every aisle." }
        return "The store's map, with \(ItemPlace.list(marking.aisles.map { Self.plain($0) })) marked. The Aisles view lists every aisle."
    }

    private var aisleList: some View {
        let rows = map.aisles.sorted { StoreAreaGuide.walkKey($0.number) < StoreAreaGuide.walkKey($1.number) }
        return ScrollViewReader { proxy in
            List(rows, id: \.number) { aisle in
                let isMarked = marked.contains(Self.plain(aisle.number))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(aisle.number)
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .frame(minWidth: 30, alignment: .trailing)
                    Text(aisle.names.map { StoreFloorMap.label($0) }.joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if isMarked {
                        Image(systemName: marking.isEstimate ? "location.magnifyingglass" : "mappin.and.ellipse")
                            .foregroundStyle(.tint)
                            .accessibilityLabel(marking.isEstimate ? "Where to look" : "This item's aisle")
                    }
                }
                .listRowBackground(isMarked ? Color.appAccent.opacity(0.18) : nil)
                .accessibilityElement(children: .combine)
                .id(aisle.number)
            }
            .listStyle(.plain)
            .onAppear {
                if let first = rows.first(where: { marked.contains(Self.plain($0.number)) }) {
                    proxy.scrollTo(first.number, anchor: .center)
                }
            }
        }
    }

    // MARK: The drawing as a page

    /// Only shapes are drawn. A drawing holding anything else is not shown.
    private static let allowedTags: Set<String> = [
        "g", "rect", "path", "polygon", "polyline", "line", "circle", "ellipse", "text", "tspan", "defs", "clippath", "marker", "title",
    ]

    /// True when the drawing is shapes and nothing else: no scripts, no handlers, nothing
    /// that loads from anywhere.
    static func isPlainDrawing(_ shapes: String) -> Bool {
        let lower = shapes.lowercased()
        for banned in ["javascript:", "http:", "https:", "data:", "<!", "<?", "@import", "url(\"http", "url('http", "url(http"] where lower.contains(banned) {
            return false
        }
        if lower.contains(#/\son[a-z]+\s*=/#) { return false }
        for tag in lower.matches(of: #/<\/?\s*([a-z][a-z0-9:-]*)/#) where !allowedTags.contains(String(tag.output.1)) {
            return false
        }
        return true
    }

    /// The page the drawing is shown as: the map's shapes in an SVG the width of a few
    /// screens, the marked aisles coloured, and the view moved to the first of them. Nothing
    /// on it loads from anywhere (the policy line forbids it).
    static func page(_ drawing: StoreFloorMap.Drawing, marked: Set<String>) -> String {
        guard isPlainDrawing(drawing.shapes), isPlainDrawing(drawing.css), drawing.view.count == 4 else {
            return "<!doctype html><html><body style=\"font: -apple-system-body; padding: 16px\">The map could not be drawn. The Aisles view lists every aisle.</body></html>"
        }
        let names = marked.filter { $0.allSatisfy { $0.isLetter || $0.isNumber } }.sorted()
        let racks = names.map { ".aisle-\($0) rect" }.joined(separator: ",")
        let numbers = names.map { ".aisle-\($0) text.aisle-number" }.joined(separator: ",")
        let labels = names.map { ".aisle-\($0) text.aisle-name" }.joined(separator: ",")
        let first = names.map { ".aisle-\($0) rect" }.joined(separator: ",")
        let view = drawing.view.map { String(format: "%.2f", $0) }.joined(separator: " ")
        let safe = { (text: String) in text.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "<", with: "") }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=0.4, maximum-scale=8">
        <style>
        :root { color-scheme: light; }
        html, body { margin: 0; background: #fff; }
        svg { display: block; width: 230vw; height: auto; }
        \(drawing.css)
        \(racks.isEmpty ? "" : "\(racks) { fill: #F96302 !important; fill-opacity: 0.85 !important; stroke: #B34700 !important; stroke-width: 0.8px !important; }")
        \(numbers.isEmpty ? "" : "\(numbers) { fill: #000 !important; font-weight: 700 !important; opacity: 1 !important; }")
        \(labels.isEmpty ? "" : "\(labels) { fill: #000 !important; opacity: 1 !important; }")
        </style></head><body>
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(view)" style="\(safe(drawing.base))"><g transform="\(safe(drawing.spin))">\(drawing.shapes)</g></svg>
        <script>
        (function () {
          var first = \(first.isEmpty ? "null" : "document.querySelector(\"\(first)\")");
          if (!first) return;
          var r = first.getBoundingClientRect();
          window.scrollTo(Math.max(0, r.left + r.width / 2 - window.innerWidth / 2), Math.max(0, r.top + r.height / 2 - window.innerHeight / 2));
        })();
        </script>
        </body></html>
        """
    }
}

/// The map's page in a web view of its own. It is given the page as text and never loads
/// an address.
private struct StoreMapDrawing: UIViewRepresentable {
    var html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: String?

        /// The page is text the app wrote. Any attempt to go anywhere else is refused.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.scheme == "about" ? .allow : .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Nothing is kept and nothing is shared with the tabs that read the stores' sites.
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .white
        view.scrollView.backgroundColor = .white
        view.scrollView.bounces = true
        view.allowsLinkPreview = false
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.shown != html else { return }
        context.coordinator.shown = html
        view.loadHTMLString(html, baseURL: nil)
    }
}
