import Foundation

/// Shared file mechanics; repositories own schema validation and recovery decisions.
public enum PersistenceIO {
    enum ReadError: Error { case tooLarge }

    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maximumBytes {
            throw ReadError.tooLarge
        }
        let data = try Data(contentsOf: url)
        // Check again in case the file changed after the resource-value lookup.
        guard data.count <= maximumBytes else { throw ReadError.tooLarge }
        return data
    }

    static func write(_ data: Data, _ url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    public static func excludeFromBackup(_ url: URL) throws {
        #if os(iOS)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
    }

    public static func protect(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
        try excludeFromBackup(url)
    }

    public static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    public static func filePrefix(_ url: URL, maxBytes: Int = 4096) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: maxBytes) ?? Data()
    }

    /// Available volume space for important usage at `url` (defaults to the app container), or nil if unreadable.
    public static func availableBytes(at url: URL = URL(filePath: NSHomeDirectory())) -> Int64? {
        #if os(iOS) || os(macOS)
        if let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]) {
            if let capacity = values.volumeAvailableCapacityForImportantUsage, capacity >= 0 {
                return capacity
            }
            if let capacity = values.volumeAvailableCapacity, capacity >= 0 { return Int64(capacity) }
        }
        #endif
        return ((try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize])
            as? NSNumber)?.int64Value
    }
}
