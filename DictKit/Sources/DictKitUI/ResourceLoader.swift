import DictKit
import Foundation
import UniformTypeIdentifiers

/// Resolves and reads `ndres://<dictionary-id>/<path>` resources safely with bounded memory usage.
enum ResourceLoader {
    /// Caps individual dictionary resource loads so a malformed file cannot OOM the app or extension.
    static let maxResourceBytes = 32 * 1024 * 1024
    /// Caps aggregate resource bytes admitted for a single rendered page load.
    static let maxPageBytes = 64 * 1024 * 1024
    /// Bounds concurrent disk reads per web view so peak in-flight memory stays within `maxPageBytes`.
    static let maxConcurrentLoads = 2

    /// Tracks remaining byte allowance across all resources loaded for a single page.
    struct PageBudget: Sendable {
        private(set) var remainingBytes: Int

        init(limit: Int = ResourceLoader.maxPageBytes) {
            remainingBytes = max(0, limit)
        }

        /// The maximum single-file read size currently permitted by both per-file and page budgets.
        func maxReadBytes(perFileLimit: Int = ResourceLoader.maxResourceBytes) -> Int {
            min(max(0, perFileLimit), remainingBytes)
        }

        /// Charges `bytes` against the page budget, returning `false` without mutating if it exceeds the remainder.
        mutating func consume(_ bytes: Int) -> Bool {
            guard bytes >= 0, bytes <= remainingBytes else { return false }
            remainingBytes -= bytes
            return true
        }
    }

    private static let fallbackMIMETypes: [String: String] = [
        "aac": "audio/aac",
        "avif": "image/avif",
        "bmp": "image/bmp",
        "flac": "audio/flac",
        "gif": "image/gif",
        "heic": "image/heic",
        "ico": "image/vnd.microsoft.icon",
        "jpeg": "image/jpeg",
        "jpg": "image/jpeg",
        "m4a": "audio/mp4",
        "mp3": "audio/mpeg",
        "oga": "audio/ogg",
        "ogg": "audio/ogg",
        "opus": "audio/ogg",
        "png": "image/png",
        "spx": "audio/ogg",
        "svg": "image/svg+xml",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "wav": "audio/wav",
        "webp": "image/webp",
    ]

    static func resolve(url: URL, in library: DictionaryLibrary) -> URL? {
        guard url.scheme?.lowercased() == DefinitionRenderer.resourceScheme,
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { return nil }
        return library.resourceURL(for: DictionaryID(host), path: url.path(percentEncoded: false))
    }

    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if let preferred = UTType(filenameExtension: ext)?.preferredMIMEType {
            return preferred
        }
        return fallbackMIMETypes[ext] ?? "application/octet-stream"
    }

    /// Reads a regular file off the main actor while enforcing `maxBytes` even if the file grows
    /// concurrently, and honoring cooperative task cancellation.
    nonisolated static func load(file: URL, maxBytes: Int = maxResourceBytes) async -> Data? {
        guard maxBytes >= 0, !Task.isCancelled else { return nil }
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size >= 0, size <= maxBytes,
              let handle = try? FileHandle(forReadingFrom: file)
        else { return nil }
        defer { try? handle.close() }
        guard !Task.isCancelled else { return nil }
        do {
            var data = Data()
            data.reserveCapacity(min(size, maxBytes))
            let chunkSize = 256 * 1024
            while !Task.isCancelled {
                let remaining = maxBytes - data.count
                let toRead = remaining < chunkSize ? remaining + 1 : chunkSize
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                    return Task.isCancelled ? nil : data
                }
                if chunk.count > remaining {
                    return nil
                }
                data.append(chunk)
            }
            return nil
        } catch {
            return nil
        }
    }
}
