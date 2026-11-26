import Foundation

public enum DictKitError: Error, Equatable, Sendable {
    case malformed(String)
    case unsupportedArchive(String)
    case unsafeArchivePath(String)
    case archiveTooLarge
    case noDictionariesFound
    case missingFile(String)
    case decompressionFailed(String)
    case database(String)
    case checksumMismatch
    case cancelled
}

extension DictKitError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .malformed(detail): "The dictionary file is damaged (\(detail))."
        case let .unsupportedArchive(kind): "\(kind) archives aren't supported. Use .zip, .tar.gz or .tar.xz."
        case let .unsafeArchivePath(path): "The archive contains an unsafe path: \(path)"
        case .archiveTooLarge: "The archive is too large to extract."
        case .noDictionariesFound: "No dictionaries were found. Dictionaries need a StarDict .ifo file."
        case let .missingFile(name): "The dictionary is missing \(name)."
        case let .decompressionFailed(detail): "Couldn't decompress the file (\(detail))."
        case let .database(detail): "The search index couldn't be built (\(detail))."
        case .checksumMismatch: "The download is corrupt. Try again."
        case .cancelled: "Cancelled."
        }
    }
}
