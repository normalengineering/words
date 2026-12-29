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
        case let .malformed(detail): String(localized: "The dictionary file is damaged (\(detail)).", bundle: .module)
        case let .unsupportedArchive(kind): String(localized: "\(kind) archives aren't supported. Use .zip, .tar.gz or .tar.xz.", bundle: .module)
        case let .unsafeArchivePath(path): String(localized: "The archive contains an unsafe path: \(path)", bundle: .module)
        case .archiveTooLarge: String(localized: "The archive is too large to extract.", bundle: .module)
        case .noDictionariesFound: String(localized: "No dictionaries were found. Dictionaries need a StarDict .ifo file.", bundle: .module)
        case let .missingFile(name): String(localized: "The dictionary is missing \(name).", bundle: .module)
        case let .decompressionFailed(detail): String(localized: "Couldn't decompress the file (\(detail)).", bundle: .module)
        case let .database(detail): String(localized: "The search index couldn't be built (\(detail)).", bundle: .module)
        case .checksumMismatch: String(localized: "The download is corrupt. Try again.", bundle: .module)
        case .cancelled: String(localized: "Cancelled.", bundle: .module)
        }
    }
}
