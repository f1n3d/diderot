import SwiftUI
import Testing
@testable import Diderot

struct HiddenWhileInactiveTests {
    /// A key or code shows only while the app is in front: iOS takes its picture for the app switcher after that.
    @Test(arguments: [(ScenePhase.active, true), (.inactive, false), (.background, false)])
    func showsOnlyInFront(phase: ScenePhase, shows: Bool) throws {
        // White on black: where a view draws nothing at all, ImageRenderer's picture shows what was in memory before.
        let view = Color.white.modifier(HiddenWhileInactive()).background(.black).frame(width: 1, height: 1)
        let image = try #require(ImageRenderer(content: view.environment(\.scenePhase, phase)).cgImage)
        var pixel: [UInt8] = [0, 0, 0, 0]
        try pixel.withUnsafeMutableBytes {
            let context = try #require(CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        #expect((pixel[0] > 0) == shows)
    }
}
