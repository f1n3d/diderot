import Foundation

/// Per-server key → data file cache for offline reading. No database on purpose: every access is by key (space list,
/// page tree level, page, image). Its files can be read only while the device is unlocked, so a locked device doesn't
/// give away its pages.
public actor DiskCache {
    public nonisolated let directory: URL
    private let decoder = JSONDecoding.makeDecoder()
    private let encoder = JSONDecoding.makeEncoder()

    /// - Parameter scope: e.g. a hash of the server URL, keeping servers apart.
    public init(scope: String, baseDirectory: URL? = nil) {
        let base = baseDirectory ?? URL.cachesDirectory
        directory = base.appending(path: "docmost-cache/\(Self.safeName(scope))")
    }

    // MARK: - Codable values

    public func read<Value: Decodable & Sendable>(_ type: Value.Type, key: String) -> Value? {
        guard let data = try? Data(contentsOf: fileURL(for: key, kind: "json")) else { return nil }
        return try? decoder.decode(Value.self, from: data)
    }

    public func write<Value: Encodable & Sendable>(_ value: Value, key: String) {
        guard let data = try? encoder.encode(value) else { return }
        try? store(data, at: fileURL(for: key, kind: "json"))
    }

    // MARK: - Raw data (images, files)

    /// The raw entry as a file, nil without one: to read it in place (an image source, a PDF) instead of into memory.
    /// The file can go at any time (`prune`, `remove`), as for every reader of a cache.
    public func dataFile(key: String) -> URL? {
        let url = fileURL(for: key, kind: "bin")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// Takes `file` (a download) as the raw entry by moving it in, so nothing of it passes through memory, and returns
    /// where it is now. It gets the cache's protection before it moves: no file is here without it. A file that can't
    /// be taken stays where it was.
    @discardableResult
    public func storeFile(at file: URL, key: String) throws -> URL {
        let url = fileURL(for: key, kind: "bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try protect(file)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: file)
        } else {
            try FileManager.default.moveItem(at: file, to: url)
        }
        return url
    }

    /// Gives a file that is there already the cache's protection. Only a device has file protection: a Mac (the
    /// package's tests, the simulator's files) has nothing to set, and some refuse the attempt (GitHub's runners:
    /// "Invalid argument").
    private func protect(_ file: URL) throws {
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #if os(macOS) || targetEnvironment(simulator)
        try? FileManager.default.setAttributes(attributes, ofItemAtPath: file.path(percentEncoded: false))
        #else
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path(percentEncoded: false))
        #endif
    }

    // MARK: - Maintenance

    public func remove(key: String) {
        for kind in ["json", "bin"] {
            try? FileManager.default.removeItem(at: fileURL(for: key, kind: kind))
        }
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Removes entries older than `maxAge` and caps the total size (oldest first). The entries of `keys` stay whatever
    /// their age, outside the cap: what has to be there without a network, which newer files would push out.
    public func prune(maxAge: TimeInterval = 30 * 24 * 3600, maxBytes: Int = 300 << 20, keeping keys: Set<String> = []) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let kept = Set(keys.map(Self.safeName))
        var entries = urls.compactMap { url -> (URL, Date, Int)? in
            guard !kept.contains(url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate else { return nil }
            return (url, date, values.fileSize ?? 0)
        }
        let cutoff = Date.now.addingTimeInterval(-maxAge)
        for entry in entries where entry.1 < cutoff {
            try? FileManager.default.removeItem(at: entry.0)
        }
        entries = entries.filter { $0.1 >= cutoff }.sorted { $0.1 < $1.1 }
        var total = entries.reduce(0) { $0 + $1.2 }
        for entry in entries where total > maxBytes {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.2
        }
    }

    /// The entries' size together, without those of `keys`.
    public func totalSize(excluding keys: Set<String> = []) -> Int {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        let excluded = Set(keys.map(Self.safeName))
        return urls.filter { !excluded.contains($0.deletingPathExtension().lastPathComponent) }
            .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: - Internal

    private func store(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(macOS)
        // Only the package's tests run on a Mac, which refuses files with complete protection while its screen is locked.
        try data.write(to: url, options: .atomic)
        #else
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #endif
    }

    private func fileURL(for key: String, kind: String) -> URL {
        directory.appending(path: "\(Self.safeName(key)).\(kind)")
    }

    /// File name for an arbitrary key: readable prefix plus stable hash.
    static func safeName(_ key: String) -> String {
        let allowed = key.unicodeScalars.map { scalar -> Character in
            let c = Character(scalar)
            return c.isLetter || c.isNumber || c == "-" || c == "_" ? c : "_"
        }
        let prefix = String(allowed.prefix(48))
        return "\(prefix)-\(stableHash(key))"
    }

    /// 64-bit FNV-1a, stable across process launches (unlike `hashValue`).
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
