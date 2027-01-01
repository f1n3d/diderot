import Foundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
import DocmostKit

/// Loads the files a page shows from behind the API (images, diagrams, PDFs): one download per address, however many
/// views wait for it, straight into a file. Nothing of a file is held in memory but what is decoded from it. The file
/// is the offline copy too, unless it is too large for the cache; then it stays for this session only.
actor MediaLoader {
    private let client: APIClient
    private let cache: DiskCache?
    private let maxCachedBytes: Int
    private let memory = NSCache<NSString, UIImage>()
    /// Loaded from the network in this session, and where: the copy is current, so showing it again (another width
    /// after a rotation, the viewer, the page once more) reads it instead of loading again.
    private var loaded: [URL: URL] = [:]
    private var downloads: [Request: Download] = [:]
    /// The files too large for the offline cache, which go with the loader.
    private let sessionFolder: URL
    /// Moved into the offline cache since this loader last capped it (`capCache`).
    private var storedSinceCapped = 0
    /// The latest capping of the offline cache, for the tests to wait for.
    private(set) var capping: Task<Void, Never>?
    /// How many wait for a file now, for the tests.
    var waiterCount: Int { downloads.values.reduce(0) { $0 + $1.waiters.count } }

    /// What a download is for: a file, and whether it may be of any size. A view that waits for a file within the
    /// limit must not get the answer of one that may be larger, nor the other way round.
    private struct Request: Hashable {
        let url: URL
        let maxBytes: Int64?
    }

    /// A download and the views waiting for it. It stops when the last of them leaves.
    private struct Download {
        let id = UUID()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<URL, any Error>] = [:]
    }

    /// Largest file the offline cache keeps: a larger one would push most of the rest out of its 300 MB
    /// (`DiskCache.prune` removes the oldest first).
    static let maxCachedBytes = 50_000_000

    /// Largest file that loads by itself when a page shows it; a larger one waits for a tap (`MediaStandIn.large`):
    /// scrolling past a PDF of some hundred MB shouldn't download it.
    nonisolated static let maxAutomaticBytes: Int64 = 25_000_000

    init(client: APIClient, cache: DiskCache? = nil, maxCachedBytes: Int = MediaLoader.maxCachedBytes) {
        self.client = client
        self.cache = cache
        self.maxCachedBytes = maxCachedBytes
        sessionFolder = TempFile.sessionMedia(server: client.baseURL)
        memory.totalCostLimit = 150 << 20
    }

    deinit {
        try? FileManager.default.removeItem(at: sessionFolder)
    }

    // MARK: - Files

    /// The file at `url`, on this device: from the network once per session, and the offline copy when that fails,
    /// unless the server says the file is gone. Whoever waits can stop waiting (its task is cancelled); the download
    /// goes on for the others and stops with the last. With `maxBytes`, a larger file that isn't on the device yet is
    /// refused with `APIError.tooLarge`, before any of it loads if the server names its size.
    func file(for url: URL, maxBytes: Int64? = nil) async throws -> URL {
        // A file on the device is where it is.
        if url.isFileURL { return url }
        if let file = loaded[url], FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return file }
        let waiter = UUID(), request = Request(url: url, maxBytes: maxBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                wait(continuation, as: waiter, for: request)
            }
        } onCancel: {
            Task { await self.leave(waiter, for: request) }
        }
    }

    /// Forgets the file at `url`, which a view couldn't read (a login page or an error sent as the file, a download cut
    /// short): the tap that tries again loads it anew, where it got the same file for the whole session.
    func forget(_ url: URL) async {
        loaded[url] = nil
        await cache?.remove(key: Self.key(for: url))
    }

    private static func key(for url: URL) -> String { "image/\(url.absoluteString)" }

    /// The file's content, for what is read whole (a diagram's SVG).
    func data(for url: URL, maxBytes: Int64? = nil) async throws -> Data {
        try await Self.read(try await file(for: url, maxBytes: maxBytes))
    }

    /// Reads a file whole, off the main thread. Not mapped: the files are readable only while the device is
    /// unlocked, and a mapping touched after it locked would end the app.
    @concurrent static func read(_ file: URL) async throws -> Data {
        try Data(contentsOf: file)
    }

    private func wait(_ continuation: CheckedContinuation<URL, any Error>, as waiter: UUID, for request: Request) {
        // Cancelled before it began to wait: `leave` found nobody.
        if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
        if downloads[request] == nil {
            var download = Download()
            let id = download.id
            download.task = Task {
                let result: Result<URL, any Error>
                do {
                    result = .success(try await self.load(request))
                } catch {
                    result = .failure(error)
                }
                self.finish(id, for: request, with: result)
            }
            downloads[request] = download
        }
        downloads[request]?.waiters[waiter] = continuation
    }

    private func leave(_ waiter: UUID, for request: Request) {
        guard let continuation = downloads[request]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if downloads[request]?.waiters.isEmpty == true {
            downloads.removeValue(forKey: request)?.task?.cancel()
        }
    }

    /// `id`: a download that was stopped ends later, when another for the same file may wait already.
    private func finish(_ id: UUID, for request: Request, with result: Result<URL, any Error>) {
        guard downloads[request]?.id == id, let download = downloads.removeValue(forKey: request) else { return }
        for continuation in download.waiters.values { continuation.resume(with: result) }
    }

    private func load(_ request: Request) async throws -> URL {
        let url = request.url
        let key = Self.key(for: url)
        do {
            let (download, _) = try await client.downloadFile(at: url, maxBytes: request.maxBytes)
            let file = try await keep(download, key: key)
            loaded[url] = file
            return file
        } catch {
            // Nobody waits any more.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // Deleted on the server, or access to it removed: a saved copy must not stand in for it (review V28).
            if (error as? APIError)?.isGone == true {
                await cache?.remove(key: key)
                throw error
            }
            // Also for a file over the limit: one that is on the device already shows.
            if let saved = await cache?.dataFile(key: key) { return saved }
            throw error
        }
    }

    /// Moves a download to where it stays: the offline cache, or this session's folder if it is too large for that.
    private func keep(_ download: URL, key: String) async throws -> URL {
        do {
            let size = try download.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            if let cache, size <= maxCachedBytes {
                let file = try await cache.storeFile(at: download, key: key)
                capCache(cache, after: size)
                return file
            }
            // The copy saved of an earlier, smaller version would stand in for this one offline.
            await cache?.remove(key: key)
            return try TempFile.move(download, into: sessionFolder)
        } catch {
            try? FileManager.default.removeItem(at: download)
            throw error
        }
    }

    /// Caps the offline cache again once as much as its largest file went in since: a sign-in caps it, and iOS may then
    /// keep the app running for days. It goes past its cap by about that much at most, and its folder is read only once
    /// in so many downloads. What a start without network reads stays (`CacheKey.offlineStart`).
    private func capCache(_ cache: DiskCache, after size: Int) {
        storedSinceCapped += size
        guard storedSinceCapped >= maxCachedBytes else { return }
        storedSinceCapped = 0
        capping = Task.detached(priority: .utility) { await cache.prune(keeping: CacheKey.offlineStart) }
    }

    // MARK: - Images

    /// The image at `url`, decoded for a width of `targetWidth` points.
    func image(for url: URL, targetWidth: CGFloat, scale: CGFloat, maxBytes: Int64? = nil) async throws -> UIImage {
        let pixelWidth = Self.pixelWidth(for: targetWidth, scale: scale)
        // 256 px buckets, so slightly different layout widths share a cache entry.
        let bucket = ((pixelWidth + 255) / 256) * 256
        let key = "\(url.absoluteString)@\(bucket)" as NSString
        if let cached = memory.object(forKey: key) {
            return cached
        }
        let file = try await file(for: url, maxBytes: maxBytes)
        guard let image = await Self.decode(file: file, targetPixelWidth: bucket) else {
            // Stopped while it decoded (`decode`): nobody waits.
            try Task.checkCancellation()
            throw MediaUnreadable()
        }
        memory.setObject(image, forKey: key, cost: Self.decodedBytes(image))
        return image
    }

    /// The memory an image takes decoded: an animation's every frame, once however often it repeats.
    nonisolated static func decodedBytes(_ image: UIImage) -> Int {
        let frames = Set((image.images ?? [image]).map(ObjectIdentifier.init)).count
        return Int(image.size.width * image.size.height * image.scale * image.scale * 4) * frames
    }

    /// Most pixels an image decodes to (about 48 MB): tall screenshots stay sharp in portrait on the iPhone; on wider
    /// screens (iPhone in landscape, iPad) they get slightly softer instead of taking up to 85 MB each.
    nonisolated static let maxPixels = 12_000_000.0
    /// Most pixels an animation's frames take together (about 12 MB). Every image on a page keeps what it decoded while
    /// the page is open, and an animation fills its budget at any size it shows in: at `maxPixels`, a page of screen
    /// recordings took 48 MB for each.
    nonisolated static let maxAnimationPixels = maxPixels / 4
    /// Largest image decoded at all, about twice a 48 MP photo; pixels that take more memory count more (`pixelWeight`).
    nonisolated static let maxSourcePixels = 100_000_000.0
    /// From here on, images decode one after another (`LargeImages`), weighted the same way. A 12 MP photo of up to 10 bits
    /// a color stays below.
    private nonisolated static let largeSourcePixels = 12_500_000.0

    /// The thumbnail size caps the longer side, so portrait images scale it by their height-to-width `ratio`, at most
    /// 4× (even taller images decode narrower), and the width shrinks to keep within `maxPixels`.
    nonisolated static func thumbnailSize(targetPixelWidth: Int, ratio: Double) -> Int {
        let tall = min(max(ratio, 1), 4)
        let target = Double(targetPixelWidth)
        let width = target * min(1, (maxPixels / (target * target * tall)).squareRoot())
        return Int((width * tall).rounded(.up))
    }

    /// Pixels for a width in points, bounded: a width from the document ("nan%", a huge negative number) can't be turned
    /// into an Int.
    nonisolated static func pixelWidth(for targetWidth: CGFloat, scale: CGFloat) -> Int {
        let pixels = (targetWidth * scale).rounded(.up)
        return pixels.isFinite ? Int(min(max(pixels, 64), 16_384)) : 64
    }

    /// Decodes an image file at the size it shows in, read from the file as the decoder needs it.
    @concurrent static func decode(file: URL, targetPixelWidth: Int, maxSourcePixels: Double = maxSourcePixels) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, sourceOptions) else { return nil }
        return await decodeInTurn(source, targetPixelWidth: targetPixelWidth, maxSourcePixels: maxSourcePixels) {
            UIImage(contentsOfFile: file.path(percentEncoded: false))
        }
    }

    /// The same for an image in memory (an avatar).
    @concurrent static func decode(_ data: Data, targetPixelWidth: Int, maxSourcePixels: Double = maxSourcePixels) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return await decodeInTurn(source, targetPixelWidth: targetPixelWidth, maxSourcePixels: maxSourcePixels) { UIImage(data: data) }
    }

    /// Decodes large images one at a time: a page's six at once took the app's memory.
    private actor LargeImages {
        static let shared = LargeImages()

        func decode(_ source: sending CGImageSource, targetPixelWidth: Int, maxSourcePixels: Double, whole: sending () -> UIImage?) -> UIImage? {
            // Scrolled away while it waited for its turn.
            Task.isCancelled ? nil : MediaLoader.decode(source, targetPixelWidth: targetPixelWidth, maxSourcePixels: maxSourcePixels, whole: whole)
        }
    }

    /// Not private for the tests.
    nonisolated static func decodeInTurn(
        _ source: sending CGImageSource, targetPixelWidth: Int, maxSourcePixels: Double, whole: sending () -> UIImage?
    ) async -> UIImage? {
        // Developing a camera's RAW file is too much work for a page's image: nothing of one is read but its type.
        if let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .rawImage) == true { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixels = (properties?[kCGImagePropertyPixelWidth] as? Double ?? 0) * (properties?[kCGImagePropertyPixelHeight] as? Double ?? 0)
        guard pixels * pixelWeight(of: source, properties ?? [:]) > largeSourcePixels else {
            return decode(source, targetPixelWidth: targetPixelWidth, maxSourcePixels: maxSourcePixels, whole: whole)
        }
        return await LargeImages.shared.decode(source, targetPixelWidth: targetPixelWidth, maxSourcePixels: maxSourcePixels, whole: whole)
    }

    /// How many ordinary pixels one of this image counts for: about 4 bytes unpacked, twice that with 16 bits a color
    /// (an interlaced PNG), four times with 32, and up to 25 bytes for float colors (OpenEXR, Radiance). Four times over in
    /// a GIF and in an animation (its frames have a delay, also a WebP's only one): ImageIO unpacks those whole for a
    /// thumbnail, too, at 8 to 24 bytes a pixel.
    private nonisolated static func pixelWeight(of source: CGImageSource, _ properties: [CFString: Any]) -> Double {
        let isGIF = CGImageSourceGetType(source) as String? == UTType.gif.identifier
        let delay = animationKeys(of: source).flatMap { (properties[$0.dictionary] as? [CFString: Any])?[$0.clamped] }
        let weight: Double = switch properties[kCGImagePropertyDepth] as? Int ?? 8 {
        case _ where properties[kCGImagePropertyIsFloat] as? Bool == true: 8
        case ...10: 1
        case ...16: 2
        default: 4
        }
        return isGIF || delay != nil ? 4 * weight : weight
    }

    private nonisolated static var sourceOptions: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    /// `whole`: the image as it is, for a format no thumbnail can be made of.
    private nonisolated static func decode(_ source: CGImageSource, targetPixelWidth: Int, maxSourcePixels: Double, whole: () -> UIImage?) -> UIImage? {
        var maxPixelSize = targetPixelWidth
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Double,
           let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 {
            // A small file that unpacks huge (a crafted avatar) would take the app's memory, also as a thumbnail.
            guard width * height * pixelWeight(of: source, properties) <= maxSourcePixels else { return nil }
            // Orientations 5–8 turn the image 90°.
            let ratio = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? width / height : height / width
            maxPixelSize = thumbnailSize(targetPixelWidth: targetPixelWidth, ratio: ratio)
            if let animation = animation(source, width: width, height: height, maxPixelSize: maxPixelSize) { return animation }
            // Stopped (the view scrolled away): nobody waits, and an animation's first frame alone mustn't stand in for
            // it where it is kept (the memory cache, a view).
            if Task.isCancelled { return nil }
        }
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(maxPixelSize: maxPixelSize)) {
            return UIImage(cgImage: cgImage)
        }
        return whole()
    }

    private nonisolated static func thumbnailOptions(maxPixelSize: Int) -> CFDictionary {
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
    }

    /// Most frames an animation plays; a longer one shows its first frame, as a still image. Within
    /// `maxAnimationPixels` its frames would be too small to make out, and decoding them all would take long.
    nonisolated static let maxAnimationFrames = 200
    /// Most steps an animation plays in, each a reference to one of its frames: odd delays (70 ms beside 30 ms) over
    /// a long animation would repeat its frames by the thousand.
    private nonisolated static let maxAnimationSteps = 1_000

    /// The frames of an animated GIF, PNG or WebP, which the web's `<img>` plays, each for as long as the file says
    /// and as often (`UIImage.plays`); nil for a still image and one of more than `maxAnimationFrames`. All frames
    /// together decode within `maxAnimationPixels`, each no larger than the still image, so a long animation plays
    /// less sharp.
    private nonisolated static func animation(_ source: CGImageSource, width: Double, height: Double, maxPixelSize: Int) -> UIImage? {
        let count = CGImageSourceGetCount(source)
        guard count > 1, count <= maxAnimationFrames, let keys = animationKeys(of: source) else { return nil }
        // The longer side that keeps all frames within the budget; a thumbnail is never larger than its source.
        let fitting = max(width, height) * (maxAnimationPixels / (Double(count) * width * height)).squareRoot()
        let options = thumbnailOptions(maxPixelSize: min(maxPixelSize, Int(fitting)))
        var frames: [(image: UIImage, seconds: Double)] = []
        for index in 0..<count {
            // Nobody waits any more: the other frames would be decoded for nothing.
            guard !Task.isCancelled, let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
            let properties = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[keys.dictionary] as? [CFString: Any]
            let delay = (properties?[keys.unclamped] ?? properties?[keys.clamped]) as? Double ?? 0
            // As in WebKit, a delay under 11 ms (often 0, "as fast as you can") is 100 ms.
            frames.append((UIImage(cgImage: frame), delay < 0.011 ? 0.1 : delay))
        }
        // UIImage plays its frames at equal intervals, so a frame that lasts longer (a screen recording's pause)
        // repeats: in steps of the delays' greatest common divisor in milliseconds (GIF counts in 10 ms, APNG and WebP
        // finer), or coarser where that would take too many. The whole lasts as long as the file's delays together.
        func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
        let milliseconds = frames.map { max(1, Int(($0.seconds * 1000).rounded())) }
        let total = milliseconds.reduce(0, +)
        let step = max(milliseconds.reduce(0, divisor), (total + maxAnimationSteps - 1) / maxAnimationSteps)
        let steps = zip(frames, milliseconds).flatMap { frame, length in
            repeatElement(frame.image, count: max(1, Int((Double(length) / Double(step)).rounded())))
        }
        let image = UIImage.animatedImage(with: steps, duration: frames.reduce(0) { $0 + $1.seconds })
        // ImageIO counts plays, not repetitions (a GIF's NETSCAPE value plus one, once without it); 0 is on and on.
        let plays = ((CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[keys.dictionary] as? [CFString: Any])?[keys.loopCount] as? Int
        image?.plays = plays.flatMap { $0 > 0 ? $0 : nil }
        return image
    }

    /// Where a format that animates keeps a frame's delay (as the file has it, and as ImageIO clamps it) and how often
    /// it plays. A TIFF's pages or an icon's sizes are frames too, but no animation.
    private nonisolated static func animationKeys(of source: CGImageSource) -> (dictionary: CFString, unclamped: CFString, clamped: CFString, loopCount: CFString)? {
        switch CGImageSourceGetType(source) as String? {
        case UTType.gif.identifier:
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime, kCGImagePropertyGIFLoopCount)
        case UTType.png.identifier:
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGLoopCount)
        case UTType.webP.identifier:
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime, kCGImagePropertyWebPLoopCount)
        default: nil
        }
    }

    // MARK: - PDFs

    /// Opens a PDF file off the main thread. PDFKit reads its pages from the file as they show.
    @concurrent static func pdf(at file: URL) async -> PDFDocument? {
        struct Opened: @unchecked Sendable { let document: PDFDocument? }
        return Opened(document: PDFDocument(url: file)).document
    }
}

extension UIImage {
    nonisolated(unsafe) private static var playsKey: UInt8 = 0

    /// How often an animated image plays before it stays on its last frame, as its file says (`MediaLoader.decode`);
    /// nil for on and on. UIImage has no such count, and UIImageView plays one on and on (`AnimatedImageView`).
    nonisolated fileprivate(set) var plays: Int? {
        get { objc_getAssociatedObject(self, &Self.playsKey) as? Int }
        set { objc_setAssociatedObject(self, &Self.playsKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
