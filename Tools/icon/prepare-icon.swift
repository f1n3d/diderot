// Prepares the app icons and the in-app logos from the mockups in Design/, which show each icon as a rounded tile on a
// dark backdrop. iOS wants the tile edge to edge and rounds it itself, so this cuts out the largest square just inside
// the tile (without its light edge), scales it and continues the tile's color into the corners. Each theme (see
// `AppTheme`) has a light icon and, if drawn, a dark one; the first is the primary icon. For GitHub it also writes the
// primary icon with transparent corners (README) and the link preview, which is uploaded by hand under Settings ›
// General › Social preview (GitHub has no API for it).
//
//   swift Tools/icon/prepare-icon.swift Design Diderot/Resources/Assets.xcassets Docs
import AppKit
import CoreGraphics

/// Theme name (as in `AppTheme`), light mockup, dark mockup.
let themes: [(name: String, light: String, dark: String?)] = [
    ("Sage", "diderot_icon_final_salbeigr_n.jpeg", "diderot_icon_dark_salbeigr_n.jpeg"),
    ("Slate", "diderot_icon_final_schieferblau.jpeg", "diderot_icon_dark_schieferblau.jpeg"),
    ("Stone", "diderot_icon_final_warmes_stein.jpeg", "diderot_icon_dark_warmes_stein.jpeg"),
    ("Plum", "diderot_icon_final_pflaumengrau.jpeg", "diderot_icon_dark_pflaumengrau.jpeg"),
    ("Moss", "diderot_icon_final_moos_graphit.jpeg", "diderot_icon_dark_moos_graphit.jpeg"),
    ("Classic", "diderot_icon.png", nil),
]

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    print("Usage: swift Tools/icon/prepare-icon.swift <Design> <Assets.xcassets> <Docs>")
    exit(1)
}
let design = arguments[1], assets = arguments[2], docs = arguments[3]

/// An RGB bitmap, with transparency if asked; its rows lie top to bottom in memory.
func bitmap(width: Int, height: Int, transparent: Bool = false) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (transparent ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
    )!
}

func pixels(_ context: CGContext) -> UnsafeMutablePointer<UInt8> {
    context.data!.bindMemory(to: UInt8.self, capacity: context.width * context.height * 4)
}

/// The largest square inside the mockup's tile, centered, a little in from its light edge.
func tileSquare(_ path: String) -> CGImage {
    guard let source = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("Can't read \(path)")
        exit(1)
    }
    let input = bitmap(width: source.width, height: source.height)
    input.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    let p = pixels(input)
    func pixel(_ x: Int, _ y: Int) -> [Int] {
        let index = (y * source.width + x) * 4
        return [Int(p[index]), Int(p[index + 1]), Int(p[index + 2])]
    }
    // The tile's light edge stands out from the backdrop at its lit top and left, dark tiles included; the backdrop's
    // noise stays below 20. Walk the middle row and column in to it. On the shadowed side the edge can vanish (the
    // dark Moss tile, the classic one), but the tile sits centered, so that side mirrors the lit one.
    let backdrop = pixel(10, 10)
    func isTile(_ x: Int, _ y: Int) -> Bool { zip(pixel(x, y), backdrop).map { abs($0 - $1) }.max()! > 25 }
    let left = (0..<source.width / 2).first { isTile($0, source.height / 2) }!
    let top = (0..<source.height / 2).first { isTile(source.width / 2, $0) }!
    let (right, bottom) = (source.width - 1 - left, source.height - 1 - top)
    let inset = 8
    let side = min(right - left, bottom - top) - 2 * inset
    let cropX = (left + right - side) / 2
    let cropY = (top + bottom - side) / 2
    print("\((path as NSString).lastPathComponent): tile \(right - left + 1) × \(bottom - top + 1) at \(left), \(top); square \(side) at \(cropX), \(cropY)")
    return source.cropping(to: CGRect(x: cropX, y: cropY, width: side, height: side))!
}

func render(_ crop: CGImage, size: Int) -> CGImage {
    let context = bitmap(width: size, height: size)
    context.interpolationQuality = .high
    context.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
    // iOS rounds the icon about as much as quarter circles of 22.5 % of its size. Outside them (the drawn rounding
    // with its light edge, the backdrop) each pixel takes the color just inside the circle in its direction, so none
    // of the drawing shows wherever iOS rounds a little less.
    let p = pixels(context)
    let original = Array(UnsafeBufferPointer(start: p, count: size * size * 4))
    let radius = Double(size) * 0.225
    let far = Double(size) - radius
    for (cx, cy) in [(radius, radius), (far, radius), (radius, far), (far, far)] {
        let xs = cx < Double(size) / 2 ? 0..<Int(cx) : Int(cx)..<size
        let ys = cy < Double(size) / 2 ? 0..<Int(cy) : Int(cy)..<size
        for y in ys {
            for x in xs {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let distance = (dx * dx + dy * dy).squareRoot()
                guard distance > radius - 3 else { continue }
                let inside = radius - 4
                let sx = min(size - 1, max(0, Int(cx + dx / distance * inside)))
                let sy = min(size - 1, max(0, Int(cy + dy / distance * inside)))
                for channel in 0..<3 { p[(y * size + x) * 4 + channel] = original[(sy * size + sx) * 4 + channel] }
            }
        }
    }
    return context.makeImage()!
}

func write(_ image: CGImage, to path: String) throws {
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try data.write(to: URL(fileURLWithPath: path))
    print("\(image.width) × \(image.height) → \(path)")
}

func write(_ text: String, to path: String) throws {
    try text.write(toFile: path, atomically: true, encoding: .utf8)
}

/// The icon as iOS shows it: rounded, with transparent corners.
func rounded(_ icon: CGImage) -> CGImage {
    let rect = CGRect(x: 0, y: 0, width: icon.width, height: icon.height)
    let context = bitmap(width: icon.width, height: icon.height, transparent: true)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.height * 0.225, transform: nil))
    context.clip()
    context.draw(icon, in: rect)
    return context.makeImage()!
}

/// GitHub's link preview (1280 × 640): the icon beside the name and what the app is, on the icon's color.
func socialPreview(_ crop: CGImage) -> CGImage {
    let context = bitmap(width: 1280, height: 640)
    let icon = render(crop, size: 400)
    // The tile's color at its top left, darker, so the icon stands out a little.
    let sample = bitmapWithImage(icon)
    let corner = pixels(sample)
    context.setFillColor(CGColor(srgbRed: CGFloat(corner[0]) / 255 * 0.8, green: CGFloat(corner[1]) / 255 * 0.8,
                                 blue: CGFloat(corner[2]) / 255 * 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 640))
    context.draw(rounded(icon), in: CGRect(x: 110, y: 120, width: 400, height: 400))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let ink = NSColor(srgbRed: 0.95, green: 0.94, blue: 0.91, alpha: 1)
    let serif = NSFont.systemFont(ofSize: 150).fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 150) }
    NSAttributedString(string: "Diderot", attributes: [.font: serif ?? NSFont.systemFont(ofSize: 150), .foregroundColor: ink])
        .draw(in: CGRect(x: 590, y: 300, width: 640, height: 190))
    NSAttributedString(string: "Native SwiftUI app for\nself-hosted Docmost", attributes: [
        .font: NSFont.systemFont(ofSize: 44), .foregroundColor: ink.withAlphaComponent(0.75),
    ]).draw(in: CGRect(x: 598, y: 150, width: 640, height: 130))
    return context.makeImage()!
}

/// A bitmap holding `image`, to read its pixels.
func bitmapWithImage(_ image: CGImage) -> CGContext {
    let context = bitmap(width: image.width, height: image.height)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context
}

/// An asset catalog image entry, for the dark appearance if `appearance` is given.
func entry(_ file: String, appearance: String? = nil, icon: Bool) -> String {
    let appearances = appearance.map { #""appearances" : [ { "appearance" : "luminosity", "value" : "\#($0)" } ], "# } ?? ""
    let size = icon ? #", "platform" : "ios", "size" : "1024x1024""# : ""
    return #"    { \#(appearances)"filename" : "\#(file)", "idiom" : "universal"\#(size) }"#
}

func contents(_ entries: [String]) -> String {
    "{\n  \"images\" : [\n\(entries.joined(separator: ",\n"))\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
}

let fileManager = FileManager.default
for (index, theme) in themes.enumerated() {
    let light = tileSquare("\(design)/\(theme.light)")
    let dark = theme.dark.map { tileSquare("\(design)/\($0)") }
    // The home screen's icon; the tinted one is made from the dark icon (a light letter on a dark tile).
    let iconSet = "\(assets)/\(index == 0 ? "AppIcon" : "AppIcon-\(theme.name)").appiconset"
    try fileManager.createDirectory(atPath: iconSet, withIntermediateDirectories: true)
    try write(render(light, size: 1024), to: "\(iconSet)/icon-1024.png")
    if let dark { try write(render(dark, size: 1024), to: "\(iconSet)/icon-1024-dark.png") }
    let darkIcon = dark == nil ? "icon-1024.png" : "icon-1024-dark.png"
    try write(contents([entry("icon-1024.png", icon: true), entry(darkIcon, appearance: "dark", icon: true),
                        entry(darkIcon, appearance: "tinted", icon: true)]), to: "\(iconSet)/Contents.json")
    // The same for the app's own views (settings, launch), which can't load an app icon set.
    let logoSet = "\(assets)/AppLogo-\(theme.name).imageset"
    try fileManager.createDirectory(atPath: logoSet, withIntermediateDirectories: true)
    try write(render(light, size: 360), to: "\(logoSet)/logo.png")
    if let dark { try write(render(dark, size: 360), to: "\(logoSet)/logo-dark.png") }
    try write(contents([entry("logo.png", icon: false)] + (dark == nil ? [] : [entry("logo-dark.png", appearance: "dark", icon: false)])),
              to: "\(logoSet)/Contents.json")
    if index == 0 {
        try write(rounded(render(light, size: 256)), to: "\(docs)/icon.png")
        try write(socialPreview(light), to: "\(docs)/social-preview.png")
    }
}
