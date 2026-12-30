import Foundation
import Testing
import UIKit
import WebKit
@testable import Diderot

/// Island pages run JavaScript, so page content must reach them as data, never as markup.
struct IslandHTMLTests {
    @Test func diagramIsAnImage() {
        let markup = #"<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>"#
        let html = IslandHTML.svg(markup)

        #expect(html.contains(#"<img src="data:image/svg+xml;base64,\#(Data(markup.utf8).base64EncodedString())""#))
        #expect(!html.contains("<svg"))
    }

    /// A diagram's file shows its `<svg>` element, without the XML prolog before it; a file without one, or not
    /// UTF-8, shows nothing ("Diagram could not be loaded.").
    @Test func diagramFileShowsItsSVG() async {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
        let file = Data(("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">

            """ + svg).utf8)
        #expect(await IslandHTML.diagram(from: file)?.html == IslandHTML.svg(svg))
        #expect(await IslandHTML.diagram(from: file)?.width == 10)
        #expect(await IslandHTML.diagram(from: file, zoomable: true)?.html == IslandHTML.svg(svg, zoomable: true))
        #expect(await IslandHTML.diagram(from: Data("<html><body>Not found</body></html>".utf8)) == nil)
        #expect(await IslandHTML.diagram(from: Data([0xFF, 0xFE, 0x3C, 0x73, 0x76, 0x67])) == nil)
    }

    /// A drawing shows at its own width where its block sets none, as the web's `<img>`: draw.io's and Excalidraw's files
    /// give it in `width`, others in `viewBox` only.
    @Test func diagramWidth() {
        #expect(IslandHTML.svgWidth(#"<svg xmlns="http://www.w3.org/2000/svg" width="321px" height="141px" viewBox="-0.5 -0.5 321 141">"#) == 321)
        #expect(IslandHTML.svgWidth(#"<svg version="1.1" viewBox="0 0 400 200" width="400.5" height="200">"#) == 400.5)
        #expect(IslandHTML.svgWidth(#"<svg stroke-width="2" viewBox="0 0 50 20"><rect width="5"/></svg>"#) == 50)
        #expect(IslandHTML.svgWidth(#"<svg width="100%" viewBox="0,0,80,40">"#) == 80)
        #expect(IslandHTML.svgWidth(#"<svg xmlns="http://www.w3.org/2000/svg"><rect width="5"/></svg>"#) == nil)
    }

    /// A `width` of any length is read in no time: 10,000 digits took 16 s on a Mac, and no other file loaded meanwhile.
    @Test func aLongDiagramWidthIsReadAtOnce() {
        let time = ContinuousClock().measure {
            #expect(IslandHTML.svgWidth("<svg width=\"\(String(repeating: "1", count: 10_000))x\">") == nil)
            #expect(IslandHTML.svgWidth("<svg width=\"1\(String(repeating: " ", count: 40_000))x\">") == nil)
        }
        #expect(time < .seconds(5))
        #expect(IslandHTML.svgWidth(#"<svg width=" 12.5 px ">"#) == 12.5)
        #expect(IslandHTML.svgWidth(#"<svg width="1.2.3" viewBox="0 0 80 40">"#) == 80)
    }

    @Test func textCannotEndTheScript() {
        let html = IslandHTML.mermaid("</script><!--<script>")

        #expect(html.contains(#""\u003C\/script>\u003C!--\u003Cscript>""#))
        #expect(!html.contains("<!--"))
    }

    /// An island is at most `maxHeight` tall, whatever its page measures: a diagram or picture from the page can be any
    /// height, and a web view millions of points tall is no use to anyone (code review R34).
    @Test func islandHeightIsCapped() {
        #expect(WebIslandView.height(measured: 1_700_000, minHeight: 44) == WebIslandView.maxHeight)
        #expect(WebIslandView.height(measured: .nan, minHeight: 44) == 44)
        #expect(WebIslandView.height(measured: 10, minHeight: 44) == 44)
        #expect(WebIslandView.height(measured: 500, minHeight: 44) == 500)
    }

    /// The bundled KaTeX and Mermaid (Tools/build-islands.mjs) draw, one island after another in one page: on GitHub's
    /// runners a page's web process took up to 70 s to launch, and each check here had its own.
    /// - Chemistry, as on Docmost 0.98's web, which loads KaTeX's mhchem: `\ce{…}` showed KaTeX's error before.
    /// - A formula's sizes are capped (KaTeX's `maxSize`): `\rule{1em}{100000em}` asked for a web view about 1.7 million
    ///   points tall (code review R34).
    /// - Every kind of diagram, also one asking for the ELK layout, which the bundle leaves out: dagre lays that one out
    ///   instead of an error.
    @Test func islandsRender() async throws {
        let page = WebPage()
        func load(_ html: String) async throws {
            for try await _ in page.load(html: html, baseURL: IslandHTML.baseURL) {}
        }

        try await load(IslandHTML.math(#"\ce{2H2 + O2 -> 2H2O}"#, displayMode: true))
        let chemistry = try await page.callJavaScript("return document.querySelector('.katex') !== null && document.querySelector('.katex-error') === null;")
        #expect(chemistry as? Bool == true, "chemistry renders")

        try await load(IslandHTML.math(#"\rule{1em}{100000em}"#, displayMode: true))
        let height = try await page.callJavaScript("await document.fonts.ready; return document.body.getBoundingClientRect().height;")
        #expect(((height as? NSNumber)?.doubleValue ?? .infinity) < 2_000, "a formula's size is capped: \(String(describing: height))")

        for code in [
            "flowchart TD\n  A --> B",
            "sequenceDiagram\n  Alice->>Bob: Hi",
            "mindmap\n  root\n    Child",
            "%%{init: {\"layout\": \"elk\"}}%%\nflowchart TD\n  A --> B",
            "flowchart-elk TD\n  A --> B",
        ] {
            try await load(IslandHTML.mermaid(code))
            var state = ""
            // Beside the other tests (or on GitHub's runners) a web process draws far slower than alone.
            await until(every: .milliseconds(100)) {
                state = (try? await page.callJavaScript("""
                    const d = document.getElementById("d");
                    return d.querySelector("svg") ? "drawn" : (d.className === "error" ? "error: " + d.textContent : "");
                    """)) as? String ?? ""
                return !state.isEmpty
            }
            #expect(state == "drawn", "\(code)")
        }

        // In the theme's colors, but for a pie, whose pieces' colors tell them apart, and a diagram with a theme of its own.
        for (code, box, color) in [
            ("flowchart TD\n  A --> B", ".node rect", "rgb(207, 233, 216)"),
            ("pie\n  \"A\": 1\n  \"B\": 2", ".pieCircle", "rgb(236, 236, 255)"),
            ("%%{init: {'theme': 'forest'}}%%\nflowchart TD\n  A --> B", ".node rect", "rgb(205, 228, 152)"),
        ] {
            try await load(IslandHTML.mermaid(code, theme: .sage))
            var fill: String?
            await until(every: .milliseconds(100)) {
                fill = try? await page.callJavaScript("const box = document.querySelector('\(box)'); return box && getComputedStyle(box).fill;") as? String
                return fill != nil
            }
            // Dark where the simulator is.
            if UITraitCollection.current.userInterfaceStyle != .dark { #expect(fill == color, "\(code)") }
        }
    }
}
