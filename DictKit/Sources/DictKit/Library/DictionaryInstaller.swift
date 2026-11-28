import Foundation
import NaturalLanguage

/// A finished but uncommitted install: everything is extracted, prepared and indexed inside
/// `workDirectory`. `DictionaryLibrary.commit` moves it into place, so a crash mid-install never
/// leaves a half-installed dictionary.
public struct StagedInstall: Sendable {
    public let workDirectory: URL
    public let dictionaries: [StagedDictionary]
    let lease: StagingLease?

    init(workDirectory: URL, dictionaries: [StagedDictionary], lease: StagingLease? = nil) {
        self.workDirectory = workDirectory
        self.dictionaries = dictionaries
        self.lease = lease
    }
}

public struct StagedDictionary: Sendable {
    public let folder: URL
    public let manifest: DictionaryManifest
}

public struct DictionaryInstaller: Sendable {
    public struct Request: Sendable {
        public var sources: [URL]
        public var preferredID: DictionaryID?
        public var displayName: String?
        public var languages: DictionaryLanguages?
        public var license: String?
        public var origin: DictionaryOrigin?

        public init(
            sources: [URL],
            preferredID: DictionaryID? = nil,
            displayName: String? = nil,
            languages: DictionaryLanguages? = nil,
            license: String? = nil,
            origin: DictionaryOrigin? = nil
        ) {
            self.sources = sources
            self.preferredID = preferredID
            self.displayName = displayName
            self.languages = languages
            self.license = license
            self.origin = origin
        }
    }

    public enum Phase: Sendable, Equatable {
        case extracting
        case indexing(Double)
    }

    public let library: DictionaryLibrary

    public init(library: DictionaryLibrary) {
        self.library = library
    }

    @concurrent
    public func stage(
        _ request: Request,
        progress: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> StagedInstall {
        try await stage(request, budget: ExtractionBudget(), progress: progress)
    }

    @concurrent
    func stage(
        _ request: Request,
        budget: ExtractionBudget,
        progress: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> StagedInstall {
        if let preferredID = request.preferredID, !preferredID.isInstallable {
            throw DictKitError.unsafeArchivePath(preferredID.rawValue)
        }
        let fileManager = FileManager.default
        let (work, lease) = try library.createStagedWorkDirectory()
        let extracted = work.appending(path: "extracted", directoryHint: .isDirectory)
        let scratch = work.appending(path: "scratch", directoryHint: .isDirectory)

        do {
            try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
            progress(.extracting)
            var remainingBudget = budget
            for (index, source) in request.sources.enumerated() {
                try Task.checkCancellation()
                let destination = extracted.appending(path: "\(index)", directoryHint: .isDirectory)
                let looseFiles = extracted.appending(path: "loose", directoryHint: .isDirectory)
                try ArchiveExtractor.extract(
                    source,
                    into: destination,
                    looseFiles: looseFiles,
                    scratch: scratch,
                    budget: &remainingBudget
                )
            }
            try? fileManager.removeItem(at: scratch)

            let fileSets = try FormatRegistry.locateAll(in: extracted)
            guard !fileSets.isEmpty else { throw DictKitError.noDictionariesFound }

            var staged: [StagedDictionary] = []
            for (index, fileSet) in fileSets.enumerated() {
                try Task.checkCancellation()
                let folder = work.appending(path: "dictionary-\(index)", directoryHint: .isDirectory)
                let dictionary = try stageDictionary(
                    fileSet,
                    in: folder,
                    request: request,
                    // An underscore, which catalog IDs never contain, so "pack_1" can't collide
                    // with another entry's ID.
                    suffix: fileSets.count > 1 ? "_\(index + 1)" : ""
                ) { fraction in
                    progress(.indexing((Double(index) + fraction) / Double(fileSets.count)))
                }
                staged.append(dictionary)
            }
            try? fileManager.removeItem(at: extracted)
            try Task.checkCancellation()
            return StagedInstall(workDirectory: work, dictionaries: staged, lease: lease)
        } catch {
            try? fileManager.removeItem(at: work)
            lease.release()
            if error is CancellationError { throw DictKitError.cancelled }
            throw error
        }
    }

    private func stageDictionary(
        _ fileSet: DictionaryFileSet,
        in folder: URL,
        request: Request,
        suffix: String,
        progress: (Double) -> Void
    ) throws -> StagedDictionary {
        let fileManager = FileManager.default
        guard let format = FormatRegistry.format(fileSet.format) else {
            throw DictKitError.unsupportedArchive(fileSet.format)
        }
        if let preferredID = request.preferredID, !preferredID.isInstallable {
            throw DictKitError.unsafeArchivePath(preferredID.rawValue)
        }
        try rejectSymbolicLinks(in: fileSet)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in fileSet.files {
            try fileManager.moveItem(at: file, to: folder.appending(path: file.lastPathComponent))
        }
        if let resources = fileSet.resourceDirectory {
            try fileManager.copyItem(at: resources, to: folder.appending(path: "res", directoryHint: .isDirectory))
        }
        try format.prepare(folder: folder)

        let source = try format.open(folder: folder)
        let result = try HeadwordIndex.build(
            at: folder.appending(path: HeadwordIndex.fileName),
            from: source,
            progress: progress,
            isCancelled: { Task.isCancelled }
        )

        var metadata = source.metadata
        if let displayName = request.displayName, suffix.isEmpty {
            metadata.name = displayName
        }
        let id = request.preferredID.map { DictionaryID($0.rawValue + suffix) } ?? DictionaryID.make(from: metadata.name)
        guard id.isFolderSafe else { throw DictKitError.unsafeArchivePath(id.rawValue) }
        let manifest = DictionaryManifest(
            id: id,
            format: format.identifier,
            metadata: metadata,
            languages: request.languages ?? LanguageGuesser.languages(name: source.metadata.name, headwords: result.sampleWords),
            license: request.license,
            origin: request.origin,
            installedAt: Date(),
            sizeInBytes: folder.directorySize(),
            entryCount: result.entryCount,
            synonymCount: result.synonymCount
        )
        try JSONEncoder.manifest.encode(manifest).write(to: folder.appending(path: "manifest.json"), options: .atomic)
        return StagedDictionary(folder: folder, manifest: manifest)
    }

    private func rejectSymbolicLinks(in fileSet: DictionaryFileSet) throws {
        for file in fileSet.files {
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw DictKitError.unsafeArchivePath(file.lastPathComponent)
            }
        }
        if let resources = fileSet.resourceDirectory {
            if try resources.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw DictKitError.unsafeArchivePath(resources.lastPathComponent)
            }
            guard let enumerator = FileManager.default.enumerator(
                at: resources,
                includingPropertiesForKeys: [.isSymbolicLinkKey]
            ) else {
                throw DictKitError.malformed("could not inspect resource directory")
            }
            for case let item as URL in enumerator {
                if try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    throw DictKitError.unsafeArchivePath(item.lastPathComponent)
                }
            }
        }
    }
}

/// StarDict has no language field. For imported dictionaries, use the "(om-en)" codes many
/// dictionary names include, or else a confident guess from the headwords. Unknown is better
/// than wrong: the language picks the pronunciation voice.
enum LanguageGuesser {
    static func languages(name: String, headwords: [String]) -> DictionaryLanguages {
        if let codes = codes(in: name) { return codes }
        return DictionaryLanguages(from: guess(headwords))
    }

    static func codes(in name: String) -> DictionaryLanguages? {
        guard let regex = try? NSRegularExpression(pattern: "[(\\[]([a-z]{2,3})[-_ ]([a-z]{2,3})[)\\]]") else {
            return nil
        }
        let matches = regex.matches(in: name, range: NSRange(name.startIndex..., in: name))
        guard !matches.isEmpty else { return nil }
        let known = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
        for match in matches {
            guard let from = Range(match.range(at: 1), in: name),
                  let to = Range(match.range(at: 2), in: name)
            else { continue }
            let pair = (String(name[from]), String(name[to]))
            guard known.contains(pair.0) else { continue }
            if known.contains(pair.1) {
                let isRegion = !spellsOut(pair.1, in: name) && namesRegion(pair.1, after: pair.0)
                return DictionaryLanguages(from: pair.0, to: isRegion ? nil : pair.1)
            }
            if namesRegion(pair.1, after: pair.0) {
                return DictionaryLanguages(from: pair.0, to: nil)
            }
        }
        return nil
    }

    /// Whether the name spells out the language as a word, in English or in that language:
    /// "Français-Català", but not "Twi" in "Twitter".
    private static func spellsOut(_ code: String, in name: String) -> Bool {
        func fold(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let folded = fold(name)
        return [Locale(identifier: "en"), Locale(identifier: code)]
            .compactMap { $0.localizedString(forLanguageCode: code) }
            .contains { language in
                let word = "(?<!\\p{L})" + NSRegularExpression.escapedPattern(for: fold(language)) + "(?!\\p{L})"
                return folded.range(of: word, options: .regularExpression) != nil
            }
    }

    /// Whether `code` is a region rather than a second language, as in "(fr-ca)" for French in
    /// Canada rather than French–Catalan: the first language has a locale in that region and the
    /// code, read as a language, doesn't. "(en-de)" stays English–German, since German has one
    /// there. Only consulted when the name doesn't spell the language out.
    static func namesRegion(_ code: String, after language: String) -> Bool {
        let region = "_" + code.uppercased()
        func hasLocale(_ language: String) -> Bool {
            Locale.availableIdentifiers.contains { $0.hasPrefix(language + "_") && $0.hasSuffix(region) }
        }
        return hasLocale(language) && !hasLocale(code)
    }

    static func guess(_ words: [String]) -> String? {
        guard words.count >= 50 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.joined(separator: "\n"))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.85
        else { return nil }
        return language.rawValue
    }
}

extension URL {
    func directorySize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: self,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
