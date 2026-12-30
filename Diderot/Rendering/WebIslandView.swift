import SwiftUI
import WebKit

/// Small web island for content SwiftUI can't render natively (KaTeX, Mermaid, SVG), sized to its content height.
/// The app bundle is the base URL, so the bundled scripts and fonts resolve.
struct WebIslandView: View {
    let html: String
    /// What the island's height is remembered by (`lastHeight`) where its page is too large to hash each time the
    /// island is built: a diagram's address, the SVG of some MB inside. Without one, the page itself.
    var heightKey: String?
    var minHeight: CGFloat = 44

    @State private var page = WebViews.island()
    @State private var height: CGFloat?
    /// What is shown at the measured height; back in view, it isn't rendered again unless the web process ended (iOS
    /// reclaimed its memory, a crash) and left the page blank, without a URL.
    @State private var rendered: Look?
    @State private var width: CGFloat = 0
    /// Counts renders after the web process ended while the island stayed in view (the app in the background).
    @State private var revivals = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    /// Everything the rendered page depends on; the width only changes its height.
    private struct Look: Equatable {
        let html: String
        let colorScheme: ColorScheme
        let typeSize: DynamicTypeSize
        let revivals: Int
    }

    var body: some View {
        let look = Look(html: html, colorScheme: colorScheme, typeSize: typeSize, revivals: revivals)
        WebView(page)
            // Else WebKit fills it with the system's grey in a sheet, which shows on a colored card.
            .webViewContentBackground(.hidden)
            // One element for VoiceOver, read with the label its user sets (formula, diagram): not the web content
            // and its two scroll bars.
            .accessibilityElement(children: .ignore)
            .frame(height: height ?? Self.lastHeight(of: heightKey ?? html, width: width, typeSize: typeSize) ?? minHeight)
            .opacity(height == nil ? 0 : 1)
            .overlay {
                if height == nil { ProgressView() }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width = $0 }
            .task(id: look) { await render(look) }
            // A new width (rotation, iPad window, columns) reflows the content: measure again.
            .task(id: width) { if rendered == look { try? await measureHeight() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, rendered != nil, page.url == nil { revivals += 1 }
            }
    }

    private func render(_ look: Look) async {
        guard rendered != look || page.url == nil else { return }
        rendered = nil
        height = nil
        page.load(html: look.html, baseURL: IslandHTML.baseURL)
        do {
            try await waitForLoad()
            try await measureHeight(afterFonts: true)
            // A cancelled render may have measured before its page loaded; it renders again on return.
            if !Task.isCancelled { rendered = look }
        } catch {
            // Cancelled (the island scrolled away), a render fails late: once the one back in view loaded the page
            // anew. Its minimum height came after the right one then, and stayed while the island was in view (code
            // review R49).
            guard !Task.isCancelled else { return }
            AppLog.ui.debug("Island failed: \(error.localizedDescription, privacy: .public)")
            height = minHeight
        }
    }

    /// Waits for the page's next `.finished`, or until the render is cancelled. Page-wide events, not the load's: those
    /// stop the load on task cancel, then callJavaScript never returns. So a load this one replaced (the island
    /// scrolled away while it loaded, and back) reports its cancellation here too: not this load's failure (R49).
    private func waitForLoad() async throws {
        while true {
            do {
                for try await event in page.navigations {
                    if case .finished = event { return }
                }
                return
            } catch WebPage.NavigationError.failedProvisionalNavigation(let error)
                where (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled {}
        }
    }

    /// The body's height: the document's scroll height never drops below the view's current height.
    private func measureHeight(afterFonts: Bool = false) async throws {
        let script = (afterFonts ? "await document.fonts.ready; " : "") + "return Math.ceil(document.body.getBoundingClientRect().height);"
        let measured = try await page.callJavaScript(script)
        let height = Self.height(measured: (measured as? NSNumber)?.doubleValue ?? 0, minHeight: minHeight)
        self.height = height
        Self.remember(height, of: heightKey ?? html, width: width, typeSize: typeSize)
    }

    /// The heights islands last measured, by content (`heightKey` or page), width and text size. The page's list drops
    /// an island scrolled out of view, and builds it anew when it shows again: without its height it came back at
    /// `minHeight` while it rendered, then grew, and what was below it jumped (code review R48).
    private static var lastHeights: [HeightKey: CGFloat] = [:]

    private struct HeightKey: Hashable {
        let content: Int
        let width: CGFloat
        let typeSize: DynamicTypeSize
    }

    static func lastHeight(of content: String, width: CGFloat, typeSize: DynamicTypeSize) -> CGFloat? {
        lastHeights[HeightKey(content: content.hashValue, width: width, typeSize: typeSize)]
    }

    static func remember(_ height: CGFloat, of content: String, width: CGFloat, typeSize: DynamicTypeSize) {
        // Pages with many islands, many pages: a few hundred heights are plenty for the pages in reach.
        if lastHeights.count > 500 { lastHeights.removeAll() }
        lastHeights[HeightKey(content: content.hashValue, width: width, typeSize: typeSize)] = height
    }

    /// At most this tall; the rest is cut off, as the island doesn't scroll. A diagram or picture from the page can be
    /// any height, and a formula could ask for 1.7 million points before KaTeX's `maxSize`.
    static let maxHeight: CGFloat = 10_000

    static func height(measured: Double, minHeight: CGFloat) -> CGFloat {
        guard measured.isFinite else { return minHeight }
        return min(max(CGFloat(measured), minHeight), maxHeight)
    }
}

/// HTML templates for the islands. Text is embedded as JSON and diagram SVGs as `<img>`, where their scripts don't run.
/// The bundled scripts and fonts load; nothing from the network, so not even a flaw in KaTeX or Mermaid could send
/// content anywhere.
nonisolated enum IslandHTML {
    /// The app bundle, where the scripts and fonts are.
    static let baseURL = Bundle.main.resourceURL ?? Bundle.main.bundleURL

    private static let baseStyle = """
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src file: 'unsafe-inline'; style-src file: 'unsafe-inline'; font-src file:; img-src file: data:">
    <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
    <meta name="color-scheme" content="light dark">
    <style>
      :root { color-scheme: light dark; }
      html, body { margin: 0; padding: 0; background: transparent; color: CanvasText;
                   font: -apple-system-body; font-family: -apple-system, system-ui; overflow: hidden; }
      body { padding: 4px 0; }
      svg, img { max-width: 100%; height: auto; }
    </style>
    """

    /// The largest size a formula may give anything, in em (KaTeX's default is unlimited): `\rule{1em}{100000em}` asked
    /// for a web view about 1.7 million points tall.
    static let mathMaxSize = 50

    static func math(_ latex: String, displayMode: Bool) -> String {
        """
        <!doctype html><html><head>\(baseStyle)
        <link rel="stylesheet" href="katex.min.css">
        <script src="katex.min.js"></script>
        <script src="katex-mhchem.min.js"></script>
        <style>.katex-display { margin: 0; overflow-x: auto; overflow-y: hidden; } .error { color: #e03131; font-family: ui-monospace, monospace; }</style>
        </head><body><div id="m"></div>
        <script>
          try {
            katex.render(\(json(latex)), document.getElementById("m"), { displayMode: \(displayMode), throwOnError: false, maxSize: \(mathMaxSize) });
          } catch (e) { Object.assign(document.getElementById("m"), { className: "error", textContent: String(e) }); }
        </script></body></html>
        """
    }

    /// In the theme's colors, except where the colors tell things apart (a pie's pieces, a mind map's branches): those keep
    /// Mermaid's own, as on the web and as every diagram does in the classic theme. So does one that names a theme itself.
    static func mermaid(_ code: String, theme: AppTheme = .classic) -> String {
        """
        <!doctype html><html><head>\(baseStyle)
        <script src="mermaid.min.js"></script>
        <style>#d svg { max-width: 100%; } .error { color: #e03131; font-family: ui-monospace, monospace; white-space: pre-wrap; }</style>
        </head><body><div id="d"></div>
        <script>
          (async () => {
            const dark = window.matchMedia("(prefers-color-scheme: dark)").matches;
            const code = \(json(code));
            const colors = dark ? \(diagramColors(theme, dark: true)) : \(diagramColors(theme, dark: false));
            const look = { startOnLoad: false, securityLevel: "strict", theme: dark ? "dark" : "default" };
            mermaid.initialize(look);
            const kind = colors && !/\\btheme(Variables)?["']?\\s*:/.test(code) && (await mermaid.parse(code, { suppressErrors: true })).diagramType;
            if (/^(flowchart|sequence|class|state|er$|gantt)/.test(kind)) {
              mermaid.initialize({ ...look, theme: "base", themeVariables: colors });
            }
            try {
              const { svg } = await mermaid.render("diagram", code);
              document.getElementById("d").innerHTML = svg;
            } catch (e) {
              Object.assign(document.getElementById("d"), { className: "error", textContent: String(e) });
            }
          })();
        </script></body></html>
        """
    }

    /// Mermaid's `themeVariables`, or `null` in the classic theme.
    private static func diagramColors(_ theme: AppTheme, dark: Bool) -> String {
        func css(_ role: ThemeStyle.Role) -> String? { theme.rgb(role, dark: dark).map { String(format: "\"#%06X\"", $0) } }
        guard let box = css(.fill), let quiet = css(.block), let line = css(.mark), let ink = css(.ink) else { return "null" }
        return """
        { darkMode: \(dark), background: "\(dark ? "#000000" : "#FFFFFF")", primaryColor: \(box), primaryBorderColor: \(line), primaryTextColor: \(ink),
          secondaryColor: \(quiet), tertiaryColor: \(quiet), lineColor: \(line), textColor: \(ink), noteBkgColor: \(quiet), noteBorderColor: \(line), noteTextColor: \(ink) }
        """
    }

    /// A diagram's file as its island's page, off the main thread: a drawing with pictures pasted in can be some MB of
    /// SVG (Excalidraw keeps its scene in the file too), which took the main thread milliseconds to decode, copy and
    /// encode. The file's `<svg>` element, without the XML prolog, and the drawing's width (`svgWidth`); nil if it has
    /// none or isn't UTF-8.
    @concurrent static func diagram(from file: Data, zoomable: Bool = false) async -> (html: String, width: Double?)? {
        guard let text = String(data: file, encoding: .utf8), let start = text.range(of: "<svg") else { return nil }
        let markup = String(text[start.lowerBound...])
        return (svg(markup, zoomable: zoomable), svgWidth(markup))
    }

    /// A drawing's own width in CSS pixels, at which the web's `<img>` shows it where its block sets none: the `<svg>`
    /// element's `width` (a number, or pixels), else its `viewBox`'s.
    static func svgWidth(_ markup: String) -> Double? {
        let tag = markup.prefix { $0 != ">" }
        // After a space: a `stroke-width` is no width. No two runs side by side take the same characters: a long one was
        // tried in every split, which took seconds.
        if let match = tag.firstMatch(of: /\swidth\s*=\s*["']\s*([0-9.]+)\s*(?:px\s*)?["']/),
           let width = Double(match.1), width > 0, width.isFinite {
            return width
        }
        if let match = tag.firstMatch(of: /\sviewBox\s*=\s*["']([^"']*)["']/) {
            let values = match.1.split { $0 == " " || $0 == "," }.compactMap { Double($0) }
            if values.count == 4, values[2] > 0, values[2].isFinite { return values[2] }
        }
        return nil
    }

    /// `zoomable`: full screen (`MediaViewer`), it fits the view and zooms up to 4×, as on the web. On the page the
    /// drawing fills its island, which `DiagramView` makes as wide as the drawing or its block's width, at its alignment.
    static func svg(_ markup: String, zoomable: Bool = false) -> String {
        // The later viewport takes effect.
        let layout = zoomable ? """
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=4">
        <style>html, body { height: 100%; overflow: visible; touch-action: pan-x pan-y pinch-zoom; }
               body { display: flex; align-items: center; justify-content: center; padding: 0; }
               img { max-height: 100%; -webkit-touch-callout: none; -webkit-user-select: none; }</style>
        """ : "<style>img { width: 100%; }</style>"
        return """
        <!doctype html><html><head>\(baseStyle)\(layout)</head><body><img src="data:image/svg+xml;base64,\(Data(markup.utf8).base64EncodedString())" alt=""></body></html>
        """
    }

    private static func json(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text), let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
        // Escaping `<` keeps `</script>` and `<!--` in the content from ending or breaking the script element.
        return encoded.replacingOccurrences(of: "<", with: "\\u003C")
    }
}
