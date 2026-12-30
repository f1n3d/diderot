import SwiftUI
import Testing
@testable import Diderot

struct HiddenWhileInactiveTests {
    /// A key or code shows only while the app is in front: iOS takes its picture for the app switcher after that.
    @Test(arguments: [(ScenePhase.active, true), (.inactive, false), (.background, false)])
    func showsOnlyInFront(phase: ScenePhase, shows: Bool) throws {
        let view = Color.black.frame(width: 1, height: 1).modifier(HiddenWhileInactive()).environment(\.scenePhase, phase)
        let image = try #require(ImageRenderer(content: view).cgImage)
        var pixel: [UInt8] = [0, 0, 0, 0]
        try pixel.withUnsafeMutableBytes {
            let context = try #require(CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        #expect((pixel[3] > 0) == shows)
    }
}
