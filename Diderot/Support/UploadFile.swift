import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A file to upload from Photos, the camera or Files (editor and database file properties), staged on disk: held in
/// memory, a large video (or many photos) took the app's memory, twice while its location was removed. `remove` deletes
/// it once uploaded.
nonisolated struct UploadFile: Sendable {
    let fileURL: URL
    let fileName: String
    let mimeType: String

    /// One folder per upload in the server's temporary folder (`TempFile`), which also takes its request body
    /// (`APIClient.uploadAttachment`). What an upload left when the app was ended goes at the next start
    /// (`TempFile.removeAbandonedFiles`).
    static func folder(server: URL) -> URL {
        TempFile.directory(server: server).appending(path: "uploads", directoryHint: .isDirectory)
    }

    /// A library video's first stop: its import (`VideoFile`) can't know the server, so `photo` moves it on.
    static let incoming = FileManager.default.temporaryDirectory.appending(path: "incoming", directoryHint: .isDirectory)

    private static func newFolder(in parent: URL) throws -> URL {
        let folder = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func staged(_ data: Data, fileName: String, mimeType: String, server: URL) throws -> UploadFile {
        let url = try newFolder(in: folder(server: server)).appending(path: "file")
        try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        return UploadFile(fileURL: url, fileName: fileName, mimeType: mimeType)
    }

    /// Deletes the staged copy.
    func remove() {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// A library video as a file, not as data: `Data.self` read it whole into memory.
    private struct VideoFile: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                let copy = try UploadFile.newFolder(in: UploadFile.incoming).appending(path: "original.\(received.file.pathExtension)")
                try FileManager.default.copyItem(at: received.file, to: copy)
                return VideoFile(url: copy)
            }
        }
    }

    /// Library photo or video, without its location: the photo picker hands it over "with location" unless that is
    /// switched off, and everyone who can read the page could download it. Images other than JPEG, PNG and GIF upload
    /// as JPEG: the web client can't show HEIC/HEIF.
    @concurrent static func photo(_ item: PhotosPickerItem, server: URL) async throws -> UploadFile? {
        let type = item.supportedContentTypes.first
        if let type, type.conforms(to: .movie) {
            guard let video = try await item.loadTransferable(type: VideoFile.self) else { return nil }
            defer { try? FileManager.default.removeItem(at: video.url.deletingLastPathComponent()) }
            let staged = try newFolder(in: folder(server: server)).appending(path: video.url.lastPathComponent)
            try FileManager.default.moveItem(at: video.url, to: staged)
            let shared = try await withoutLocation(videoAt: staged, type: type)
            return UploadFile(fileURL: shared, fileName: "Video-\(stamp()).\(shared.pathExtension)",
                              mimeType: type.preferredMIMEType ?? "video/quicktime")
        }
        guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
        return try await image(data, type: type, server: server)
    }

    /// A picture from the library or the clipboard, without its location; see `photo`.
    @concurrent static func image(_ original: Data, type: UTType?, server: URL) async throws -> UploadFile {
        var data = original
        var ext = type?.preferredFilenameExtension ?? "jpg"
        var mime = type?.preferredMIMEType ?? "image/jpeg"
        if let type, type.conforms(to: .image), !type.conforms(to: .jpeg), !type.conforms(to: .png), !type.conforms(to: .gif),
           let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9)
        {
            // Encoded anew, it keeps no metadata, the location included.
            data = jpeg
            ext = "jpg"
            mime = "image/jpeg"
        } else {
            data = try withoutLocation(image: data)
        }
        return try staged(data, fileName: "Bild-\(stamp()).\(ext)", mimeType: mime, server: server)
    }

    /// Whether a copied item is a picture. An item names its best form first: a picture from Safari comes with its address,
    /// and copied cells can come with a picture of themselves. Text that holds no words counts too: a browser on a Mac names
    /// HTML with nothing but the picture before the picture itself. Rich text with pictures (RTFD) isn't a kind of `.text`.
    @MainActor static func isPicture(_ provider: NSItemProvider) async -> Bool {
        let best = provider.registeredContentTypes.first { type in [.image, .text, .url, .flatRTFD].contains { type.conforms(to: $0) } }
        guard let best, pictureType(of: provider) != nil, !best.conforms(to: .url) else { return false }
        if best.conforms(to: .image) { return true }
        guard let text = try? await data(best, of: provider) else { return false }
        return await !holdsWords(text, type: best)
    }

    @concurrent private static func holdsWords(_ text: Data, type: UTType) async -> Bool {
        if type.conforms(to: .html) {
            // Blank, comments, the head and tags. Not read by the system, which first loads the pictures HTML links to.
            let wordless = /(?is)(?>\s|&nbsp;|<!--.*?-->|<(head|style)\b.*?<\/\1>|<(?:"[^"]*"|'[^']*'|[^'">])*>)*/
            return String(decoding: text, as: UTF8.self).wholeMatch(of: wordless) == nil
        }
        let form: NSAttributedString.DocumentType = type.conforms(to: .flatRTFD) ? .rtfd : type.conforms(to: .rtf) ? .rtf : .plain
        guard let read = try? NSAttributedString(data: text, options: [.documentType: form], documentAttributes: nil) else { return true }
        return read.string.contains { !$0.isWhitespace && $0 != "\u{FFFC}" }
    }

    /// The form a copied picture is taken in, nil where there is none: one the web shows as it is, if there is one. A Mac
    /// names a TIFF before the PNG, and as a JPEG it lost its transparency.
    static func pictureType(of provider: NSItemProvider) -> UTType? {
        let pictures = provider.registeredContentTypes.filter { $0.conforms(to: .image) }
        return pictures.first { [.png, .gif, .jpeg].contains($0) } ?? pictures.first
    }

    /// A copied picture's data.
    @MainActor static func picture(_ provider: NSItemProvider) async throws -> (Data, UTType) {
        guard let type = pictureType(of: provider) else { throw CocoaError(.fileReadUnknown) }
        return (try await data(type, of: provider), type)
    }

    @MainActor private static func data(_ type: UTType, of provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, error in
                continuation.resume(with: data.map { .success($0) } ?? .failure(error ?? CocoaError(.fileReadUnknown)))
            }
        }
    }

    /// The image without its location; one without a location stays as it is. A JPEG keeps its encoding (only its
    /// metadata is written anew), other formats are encoded anew with the rest of their metadata (PNG losslessly).
    /// ImageIO's own "exclude GPS" option misses PNG's and drops a JPEG's other metadata.
    static func withoutLocation(image data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
              hasLocation(source)
        else { return data }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil) else {
            throw LocationNotRemoved()
        }
        if (type as String) == UTType.jpeg.identifier, let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let kept = CGImageMetadataCreateMutableCopy(metadata)
        {
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, tag in
                if (CGImageMetadataTagCopyName(tag) as String?)?.hasPrefix("GPS") == true { CGImageMetadataRemoveTagWithPath(kept, nil, path) }
                return true
            }
            let options = [kCGImageDestinationMetadata: kept, kCGImageDestinationMergeMetadata: false] as CFDictionary
            guard CGImageDestinationCopyImageSource(destination, source, options, nil) else { throw LocationNotRemoved() }
        } else {
            for index in 0..<CGImageSourceGetCount(source) {
                CGImageDestinationAddImageFromSource(destination, source, index, [kCGImagePropertyGPSDictionary: kCFNull] as CFDictionary)
            }
            guard CGImageDestinationFinalize(destination) else { throw LocationNotRemoved() }
        }
        // Checked, not trusted: rather no upload than one with the location.
        guard let result = CGImageSourceCreateWithData(output, nil), !hasLocation(result) else { throw LocationNotRemoved() }
        return output as Data
    }

    private static func hasLocation(_ source: CGImageSource) -> Bool {
        (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil
    }

    /// The video at `input` (staged, in its own folder) without its location and other personal metadata (what sharing
    /// keeps), not encoded anew: the exported file beside it, file to file; the original goes. If that fails, it
    /// doesn't upload rather than with the location, and its folder goes.
    @concurrent static func withoutLocation(videoAt input: URL, type: UTType) async throws -> URL {
        let fileType: AVFileType = type.conforms(to: .mpeg4Movie) ? .mp4 : .mov
        let output = input.deletingLastPathComponent().appending(path: "shared.\(fileType == .mp4 ? "mp4" : "mov")")
        do {
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: input), presetName: AVAssetExportPresetPassthrough) else {
                throw LocationNotRemoved()
            }
            export.metadataItemFilter = .forSharing()
            try await export.export(to: output, as: fileType)
            try? FileManager.default.removeItem(at: input)
            // Best effort, as the export picks its own: the simulator refuses to set it.
            try? (output as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
            return output
        } catch {
            AppLog.ui.error("Video location not removed: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: input.deletingLastPathComponent())
            throw LocationNotRemoved()
        }
    }

    struct LocationNotRemoved: LocalizedError {
        var errorDescription: String? { String(localized: "The location couldn't be removed from the photo or video, so it wasn't uploaded.") }
    }

    /// JPEG from the camera.
    static func camera(_ data: Data, server: URL) throws -> UploadFile {
        try staged(data, fileName: "Foto-\(stamp()).jpg", mimeType: "image/jpeg", server: server)
    }

    /// File from the file importer (security-scoped URL), copied file to file.
    @concurrent static func file(at url: URL, server: URL) async throws -> UploadFile {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let copy = try newFolder(in: folder(server: server)).appending(path: "file")
        try FileManager.default.copyItem(at: url, to: copy)
        try? (copy as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return UploadFile(fileURL: copy, fileName: url.lastPathComponent, mimeType: mime)
    }

    static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: .now)
    }
}
