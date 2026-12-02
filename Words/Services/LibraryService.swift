import CryptoKit
import DictKit
import Foundation
import Observation
import os
import SwiftUI

private nonisolated let logger = Logger(subsystem: "org.normalengineering.words", category: "LibraryService")

/// Installs, removes and orders dictionaries, and keeps the search engine in sync with them.
/// Downloads, file imports and Files-app drops all go through the same staged install.
@MainActor
@Observable
final class LibraryService {
    enum Phase: Equatable {
        case downloading(Double?)
        case installing(Double?)
        case failed(String)
    }

    struct Install: Identifiable, Equatable {
        let id: String
        var title: String
        var phase: Phase
        var catalogEntry: CatalogEntry?
        /// Started with "Download on Wi‑Fi" while on cellular.
        var waitsForWiFi = false
        /// The download this row shows. Events from an earlier, cancelled or replaced one are ignored.
        var attempt: UUID?
    }

    enum CatalogState: Equatable {
        case notInstalled
        case installed
        case inProgress(Phase)
    }

    private(set) var dictionaries: [InstalledDictionary] = []
    private(set) var installs: [Install] = []
    private(set) var hasLoaded = false
    /// Incremented after every serialized update to `engine` so views re-query once handles match.
    private(set) var engineRevision = 0
    /// Removed in the last few seconds and still restorable with Undo.
    private(set) var recentlyRemoved: [InstalledDictionary] = []

    let library: DictionaryLibrary
    let engine = SearchEngine()
    private let installer: DictionaryInstaller
    private let downloader: any Downloading
    private let inbox: URL
    private let dropFolder: URL?
    private nonisolated enum InstallOutcome: Equatable {
        case succeeded
        case cancelled
        case failed
    }

    private nonisolated struct FileIdentity: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let modified: Date?
    }

    /// A dropped item as it was scanned, so cleanup leaves it alone if it changed during the
    /// install: replaced, rewritten, or a folder with files added.
    private nonisolated struct DropSource: Sendable {
        let url: URL
        let identity: FileIdentity?
        /// A folder's files; nil for a file.
        let contents: [String]?
    }

    private var activeEngineDictionaries: [InstalledDictionary] {
        dictionaries.filter { (closingForInstall[$0.id] ?? 0) == 0 }
    }

    private nonisolated struct CopiedImport: Sendable {
        let copies: [URL]
        let inboxOriginals: [(url: URL, identity: FileIdentity)]
    }

    private var installTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var closingForInstall: [DictionaryID: Int] = [:]
    private var engineSyncTask: Task<Void, Never>?
    private var importCopyTasks: [String: Task<CopiedImport, any Error>] = [:]
    private var cancelledImports: Set<String> = []
    /// Downloads that finished, failed or were cancelled, so a late event for one changes nothing.
    private var endedAttempts: Set<UUID> = []
    private var isScanningDropFolder = false
    private let undoWindow: Duration
    private var emptyTrashTask: Task<Void, Never>?
    /// Removed but not yet in the trash, with a token per removal. A reinstall in the meantime
    /// takes its ID back out, so a later removal of it gets a cleanup of its own.
    private var trashing: [DictionaryID: UUID] = [:]
    private var isUndoing = false
    private var hasStarted = false
    private var removalTask: Task<Void, Never>?

    nonisolated static let notImportedFolderName = "Not Imported"

    init(
        library: DictionaryLibrary,
        downloader: any Downloading,
        inbox: URL,
        dropFolder: URL?,
        undoWindow: Duration = .seconds(8)
    ) {
        self.library = library
        self.undoWindow = undoWindow
        installer = DictionaryInstaller(library: library)
        self.downloader = downloader
        self.inbox = inbox
        self.dropFolder = dropFolder
        // Imports are copied here and deleted once installed. No import has started yet, so
        // anything here is from an earlier run that ended mid-install.
        try? FileManager.default.removeItem(at: inbox)
    }

    var enabledDictionaries: [InstalledDictionary] { dictionaries.filter(\.isEnabled) }

    var totalSize: Int64 { dictionaries.reduce(0) { $0 + $1.manifest.sizeInBytes } }

    /// Free space as the system reports it for content the user asked for.
    var availableCapacity: Int64? {
        let values = try? library.root.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Space for a download, its extracted files and the index. Nil when the size is unknown or
    /// too large to count.
    func requiredSpace(for entry: CatalogEntry) -> Int64? {
        guard let size = entry.size else { return nil }
        let (required, overflow) = size.multipliedReportingOverflow(by: 3)
        return overflow ? nil : required
    }

    /// Whether there's room for a download, its extracted files and the index.
    func hasRoom(for entry: CatalogEntry) -> Bool {
        guard let size = entry.size, let available = availableCapacity else { return true }
        guard let required = requiredSpace(for: entry) else { return size < 0 }
        return available > required
    }

    var isEmpty: Bool { hasLoaded && dictionaries.isEmpty }

    /// Dictionaries are installed, but every one is turned off, so there's nothing to search.
    var isAllOff: Bool { !dictionaries.isEmpty && enabledDictionaries.isEmpty }

    /// Attaches the download delegate synchronously, e.g. on a background URLSession relaunch
    /// before any SwiftUI scene runs `start()`.
    func attachDownloader() {
        downloader.delegate = self
    }

    /// Once per process: every window calls it, and a second window's start would empty the
    /// trash while the first still offers Undo.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        attachDownloader()
        library.removeLeftoverStaging()
        emptyLibraryTrash()
        await reload()
        for download in await downloader.activeDownloads() {
            let decoded = DownloadContext.decode(download.context)
            if let shown = installs.first(where: { $0.id == download.id }) {
                // An attempt replaced just before the app was killed, so it was never cancelled.
                // Its row is gone once the replacement installs, so mark it ended now.
                if let decoded, decoded.attempt != shown.attempt { endedAttempts.insert(decoded.attempt) }
                continue
            }
            guard let decoded else {
                downloader.cancel(id: download.id)
                continue
            }
            // It may have ended while the list was fetched.
            if endedAttempts.contains(decoded.attempt) { continue }
            installs.append(Install(
                id: download.id,
                title: decoded.entry.name,
                phase: .downloading(nil),
                catalogEntry: decoded.entry,
                waitsForWiFi: decoded.waitsForWiFi,
                attempt: decoded.attempt
            ))
        }
        await importDropFolder()
    }

    func reload() async {
        dictionaries = library.dictionaries().filter { !isRemoved($0.id) }
        await syncEngineDictionaries()
        hasLoaded = true
    }

    /// Removed ones stay hidden until they're in the trash, then gone, even once Undo has expired.
    private func isRemoved(_ id: DictionaryID) -> Bool {
        trashing[id] != nil || recentlyRemoved.contains { $0.id == id }
    }

    @discardableResult
    private func scheduleEngineWork(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = engineSyncTask
        let task = Task {
            await previous?.value
            await work()
        }
        engineSyncTask = task
        return task
    }

    @discardableResult
    private func scheduleEngineSync() -> Task<Void, Never> {
        scheduleEngineWork {
            // Snapshot inside the serialized step so no pre-reservation update can reopen
            // a dictionary after `closeEngineDictionaries(_:)` closes its handles.
            await self.engine.setDictionaries(self.activeEngineDictionaries)
            self.engineRevision += 1
        }
    }

    private func syncEngineDictionaries() async {
        await scheduleEngineSync().value
    }

    /// Waits for any queued `engine` update to finish before querying it directly.
    func waitForEngineSync() async {
        while let task = engineSyncTask {
            await task.value
            if engineSyncTask == task { break }
        }
    }

    private func closeEngineDictionaries(_ ids: Set<DictionaryID>) async {
        await scheduleEngineWork {
            await self.engine.close(ids)
            self.engineRevision += 1
        }.value
    }

    // MARK: Library

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = dictionaries
        reordered.move(fromOffsets: source, toOffset: destination)
        // Ones Undo can still bring back keep their place; the rest fill the other places in
        // their new order.
        let removed = Set(recentlyRemoved.map(\.id))
        let shown = Set(reordered.map(\.id))
        var visible = reordered.map(\.id).makeIterator()
        let order = library.savedOrder
            .filter { removed.contains($0) || shown.contains($0) }
            .compactMap { removed.contains($0) ? $0 : visible.next() }
        do {
            try library.setOrder(order + IteratorSequence(visible) + recentlyRemoved.map(\.id))
            dictionaries = reordered
            scheduleEngineSync()
        } catch {
            Task { await reload() }
        }
    }

    func setEnabled(_ isEnabled: Bool, for id: DictionaryID) {
        do {
            try library.setEnabled(isEnabled, for: id)
            if let index = dictionaries.firstIndex(where: { $0.id == id }) {
                dictionaries[index].isEnabled = isEnabled
            }
            scheduleEngineSync()
        } catch {
            Task { await reload() }
        }
    }

    /// Removes a dictionary, restorable with `undoRemoval()` for a few seconds. The list updates
    /// immediately, inside the caller's transaction, so a swipe animates the row out like any iOS
    /// list. Cleanup then closes the index before moving the folder to the trash: iOS's SQLite
    /// traps if a database file disappears under an open connection.
    func remove(_ id: DictionaryID) {
        guard let index = dictionaries.firstIndex(where: { $0.id == id }) else { return }
        recentlyRemoved.append(dictionaries.remove(at: index))
        let token = UUID()
        trashing[id] = token
        emptyTrashTask?.cancel()
        let previousCleanup = removalTask
        removalTask = Task {
            await previousCleanup?.value
            await closeEngineDictionaries([id])
            // Reinstalled meanwhile: that copy stays.
            guard trashing[id] == token else {
                await reload()
                if !recentlyRemoved.isEmpty { restartUndoTimer() }
                return
            }
            trashing[id] = nil
            do {
                try library.trash(id)
            } catch {
                // Still installed, so show it again.
                recentlyRemoved.removeAll { $0.id == id }
                await reload()
                if !recentlyRemoved.isEmpty { restartUndoTimer() }
                return
            }
            // Emptied while this waited, so nothing can bring it back. The trash holds only this:
            // anything trashed earlier went with it, and later removals wait for this one.
            guard recentlyRemoved.contains(where: { $0.id == id }) else {
                emptyLibraryTrash()
                return
            }
            restartUndoTimer()
        }
    }

    /// One timer for every removal Undo can still bring back; each removal restarts it.
    private func restartUndoTimer() {
        emptyTrashTask?.cancel()
        // Undo sets it again when it's done, for whatever it leaves.
        guard !isUndoing else { return }
        emptyTrashTask = Task {
            try? await Task.sleep(for: undoWindow)
            guard !Task.isCancelled else { return }
            emptyTrash()
        }
    }

    /// The background work of the latest removal, for callers that need the files gone.
    var removalCleanup: Task<Void, Never>? { removalTask }

    func undoRemoval() async {
        emptyTrashTask?.cancel()
        isUndoing = true
        // Only what Undo was shown for: a removal made meanwhile keeps its own Undo.
        let restoring = recentlyRemoved
        await removalTask?.value
        // One whose restore fails stays in the list, so Undo can be tried again. `false` means
        // there's nothing to put back (reinstalled meanwhile, or already gone), so it leaves too.
        var restoredIDs = Set<DictionaryID>()
        for dictionary in restoring where (try? library.restore(dictionary.id)) != nil {
            restoredIDs.insert(dictionary.id)
        }
        recentlyRemoved.removeAll { restoredIDs.contains($0.id) }
        dictionaries = library.dictionaries().filter { !isRemoved($0.id) }
        await syncEngineDictionaries()
        isUndoing = false
        if !recentlyRemoved.isEmpty { restartUndoTimer() }
    }

    /// Deletes removed dictionaries for good. Runs when Undo expires and when the app goes to
    /// the background.
    func emptyTrash() {
        emptyTrashTask?.cancel()
        emptyTrashTask = nil
        recentlyRemoved = []
        emptyLibraryTrash()
    }

    /// The library keeps whatever it couldn't confirm deleted, so the next call finishes it.
    private func emptyLibraryTrash() {
        do {
            try library.emptyTrash()
        } catch {
            logger.error("Failed to empty the trash: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Removes every dictionary installed from this catalog entry (an archive can hold several).
    func removeDownload(of entry: CatalogEntry) {
        for dictionary in dictionaries where dictionary.manifest.origin?.catalogID == entry.id {
            remove(dictionary.id)
        }
    }

    func dictionary(_ id: DictionaryID) -> InstalledDictionary? {
        dictionaries.first { $0.id == id }
    }

    // MARK: Catalog downloads

    func state(for entry: CatalogEntry) -> CatalogState {
        if let install = installs.first(where: { $0.id == entry.id }) {
            return .inProgress(install.phase)
        }
        if dictionaries.contains(where: { $0.manifest.origin?.catalogID == entry.id }) {
            return .installed
        }
        return .notInstalled
    }

    func download(_ entry: CatalogEntry, allowsCellular: Bool = true) {
        if let install = installs.first(where: { $0.id == entry.id }) {
            // Already downloading or installing; a second copy would race the first.
            guard case .failed = install.phase else { return }
        }
        let attempt = UUID()
        installs.removeAll { $0.id == entry.id }
        installs.append(Install(
            id: entry.id,
            title: entry.name,
            phase: .downloading(nil),
            catalogEntry: entry,
            waitsForWiFi: !allowsCellular,
            attempt: attempt
        ))
        let context = DownloadContext(entry: entry, attempt: attempt, waitsForWiFi: !allowsCellular).encoded
        downloader.start(id: entry.id, url: entry.url, context: context, allowsCellular: allowsCellular)
    }

    func cancel(_ id: String) {
        if let attempt = installs.first(where: { $0.id == id })?.attempt {
            endedAttempts.insert(attempt)
        }
        if importCopyTasks[id] != nil {
            cancelledImports.insert(id)
        }
        downloader.cancel(id: id)
        importCopyTasks[id]?.cancel()
        installTasks[id]?.task.cancel()
        installs.removeAll { $0.id == id }
    }

    func dismissInstall(_ id: String) {
        installs.removeAll { $0.id == id }
    }

    // MARK: Imports

    /// Imports files chosen in the document picker or opened from another app. Loose files are
    /// grouped together, so picking a `.ifo`, `.idx` and `.dict.dz` at once works.
    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let id = "import-\(UUID().uuidString)"
        let title = urls.count == 1
            ? urls[0].deletingPathExtension().deletingPathExtension().lastPathComponent
            : String(localized: "\(urls.count) Files")
        installs.append(Install(id: id, title: title, phase: .installing(nil)))

        let folder = inbox.appending(path: id, directoryHint: .isDirectory)
        let copyTask = Task {
            try await Self.copySecurityScoped(urls, into: folder)
        }
        importCopyTasks[id] = copyTask
        defer {
            importCopyTasks[id] = nil
            cancelledImports.remove(id)
        }
        do {
            let copied = try await copyTask.value
            guard !cancelledImports.contains(id), !Task.isCancelled else {
                try? FileManager.default.removeItem(at: folder)
                installs.removeAll { $0.id == id }
                return
            }
            runInstall(id: id, request: DictionaryInstaller.Request(sources: copied.copies), sha512: nil) { outcome in
                try? FileManager.default.removeItem(at: folder)
                if outcome == .succeeded {
                    for original in copied.inboxOriginals where Self.fileIdentity(of: original.url) == original.identity {
                        try? FileManager.default.removeItem(at: original.url)
                    }
                }
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: folder)
            installs.removeAll { $0.id == id }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if cancelledImports.contains(id) {
                installs.removeAll { $0.id == id }
            } else {
                setPhase(.failed(error.localizedDescription), for: id)
            }
        }
    }

    /// Imports dictionaries dropped into the app's folder in the Files app. Only dictionary files,
    /// archives and folders containing a `.ifo` are touched; each installs on its own and is
    /// removed once installed (from a folder, only the files the install used). Ones that fail
    /// move to "Not Imported" so they aren't retried.
    func importDropFolder() async {
        let hasActiveDrop = isScanningDropFolder || installs.contains { install in
            guard install.id.hasPrefix("drop-") else { return false }
            if case .failed = install.phase { return false }
            return true
        } || installTasks.keys.contains { $0.hasPrefix("drop-") }
        guard let dropFolder, !hasActiveDrop else { return }
        isScanningDropFolder = true
        defer { isScanningDropFolder = false }

        for batch in await Self.dropFolderSources(in: dropFolder) {
            let id = "drop-\(UUID().uuidString)"
            let title = batch.count == 1
                ? batch[0].url.deletingPathExtension().lastPathComponent
                : String(localized: "Files App")
            installs.append(Install(id: id, title: title, phase: .installing(nil)))
            runInstall(id: id, request: DictionaryInstaller.Request(sources: batch.map(\.url)), sha512: nil) { outcome in
                await Self.cleanUpDrop(batch, installed: outcome == .succeeded, dropFolder: dropFolder)
            }
        }
    }

    @concurrent
    private static func dropFolderSources(in dropFolder: URL) async -> [[DropSource]] {
        let fileManager = FileManager.default
        let items = ((try? fileManager.contentsOfDirectory(
            at: dropFolder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )) ?? []).filter { !["Inbox", notImportedFolderName].contains($0.lastPathComponent) }
        return dropFolderBatches(items).map { batch in
            batch.map { url in
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                return DropSource(url: url, identity: fileIdentity(of: url), contents: isFolder ? contents(of: url) : nil)
            }
        }
    }

    nonisolated private static let starDictSuffixes = [".ifo", ".idx.gz", ".idx", ".dict.dz", ".dict.gz", ".dict", ".syn.gz", ".syn"]

    /// Archives and dictionary folders install one by one; loose StarDict files (`.ifo`, `.idx`,
    /// `.dict.dz`…) are matched per `.ifo` by exact-case stem (picking one companion per role in
    /// `StarDictFormat`'s priority order) so orphan or case-variant files are never bundled and
    /// deleted unused. Anything else is left alone.
    nonisolated static func dropFolderBatches(_ items: [URL]) -> [[URL]] {
        let archiveSuffixes = [".zip", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".txz"]
        let indexSuffixes = [".idx", ".idx.gz"]
        let dataSuffixes = [".dict.dz", ".dict", ".dict.gz"]
        let synonymSuffixes = [".syn", ".syn.gz"]
        var batches: [[URL]] = []
        var looseIFOs: [URL] = []
        var looseCompanions: [URL] = []
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let rawName = item.lastPathComponent
            let lowerName = rawName.lowercased()
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let isDirectory = values?.isDirectory ?? false
            if isDirectory {
                if containsDictionary(item) { batches.append([item]) }
            } else if lowerName.hasSuffix(".ifo") {
                looseIFOs.append(item)
            } else if starDictSuffixes.contains(where: { lowerName.hasSuffix($0) }) {
                looseCompanions.append(item)
            } else if archiveSuffixes.contains(where: { lowerName.hasSuffix($0) }) {
                batches.append([item])
            }
        }
        let exactIFOStems = Set(looseIFOs.map { String($0.lastPathComponent.dropLast(4)) })
        var claimed = Set<URL>()
        for ifo in looseIFOs {
            let base = String(ifo.lastPathComponent.dropLast(4))
            func match(_ suffixes: [String]) -> URL? {
                for ext in suffixes {
                    let exact = base + ext
                    if let hit = looseCompanions.first(where: { !claimed.contains($0) && $0.lastPathComponent == exact }) {
                        return hit
                    }
                }
                for ext in suffixes {
                    let target = base + ext
                    let ciMatches = looseCompanions.filter { candidate in
                        guard !claimed.contains(candidate),
                              candidate.lastPathComponent.caseInsensitiveCompare(target) == .orderedSame
                        else { return false }
                        let candidateStem = String(candidate.lastPathComponent.dropLast(ext.count))
                        return candidateStem == base || !exactIFOStems.contains(candidateStem)
                    }
                    if ciMatches.count == 1 {
                        return ciMatches[0]
                    }
                }
                return nil
            }
            var batch = [ifo]
            for role in [indexSuffixes, dataSuffixes, synonymSuffixes] {
                if let companion = match(role) {
                    claimed.insert(companion)
                    batch.append(companion)
                }
            }
            batches.append(batch.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }))
        }
        return batches
    }

    nonisolated private static func fileIdentity(of url: URL) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        else { return nil }
        return FileIdentity(device: device, inode: inode, modified: attributes[.modificationDate] as? Date)
    }

    /// Installed items go; from a folder, only the dictionary files, so nothing else in it is
    /// lost. Ones that failed or were cancelled move to "Not Imported", so the next scan doesn't
    /// install them anyway. Anything put in an item's place meanwhile stays.
    @concurrent
    private static func cleanUpDrop(_ batch: [DropSource], installed: Bool, dropFolder: URL) async {
        // Loose files are one dictionary: if any changed, all of them stay.
        guard batch.allSatisfy(isUnchanged) else { return }
        let fileManager = FileManager.default
        var rejected = dropFolder.appending(path: notImportedFolderName, directoryHint: .isDirectory)
        if !installed, batch.count > 1 {
            // Together and under their own names, so they can be dropped again as they are.
            let ifo = batch.first { $0.url.pathExtension.lowercased() == "ifo" }
            rejected = reserveFolder(named: ifo?.url.deletingPathExtension().lastPathComponent ?? "Dictionary", in: rejected) ?? rejected
        }
        for source in batch {
            if installed {
                if source.contents == nil {
                    try? fileManager.removeItem(at: source.url)
                } else {
                    removeInstalledFiles(in: source.url)
                }
            } else {
                try? fileManager.createDirectory(at: rejected, withIntermediateDirectories: true)
                try? fileManager.moveItem(at: source.url, to: uniqueDestination(for: source.url.lastPathComponent, in: rejected))
            }
        }
    }

    /// Deletes each dictionary's files and resource folder, as DictKit finds them in `folder`, then
    /// any folders that leaves empty, deepest first.
    nonisolated private static func removeInstalledFiles(in folder: URL) {
        let fileManager = FileManager.default
        for fileSet in (try? FormatRegistry.locateAll(in: folder)) ?? [] {
            for item in fileSet.files + [fileSet.resourceDirectory].compactMap(\.self) {
                try? fileManager.removeItem(at: item)
            }
        }
        let subfolders = (fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for candidate in subfolders.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) + [folder] {
            if (try? fileManager.contentsOfDirectory(atPath: candidate.path))?.isEmpty == true {
                try? fileManager.removeItem(at: candidate)
            }
        }
    }

    nonisolated private static func isUnchanged(_ source: DropSource) -> Bool {
        guard let scanned = source.identity, let current = fileIdentity(of: source.url) else { return false }
        guard let contents = source.contents else { return current == scanned }
        // Adding a file changes a folder's date but not its identity; its files tell.
        return current.device == scanned.device && current.inode == scanned.inode && Self.contents(of: source.url) == contents
    }

    /// A folder's files with their identities, sizes and dates, to tell whether it changed. A
    /// file replaced by another gets a new identity. One whose details can't be read never
    /// matches, so the folder is left alone.
    nonisolated private static func contents(of folder: URL) -> [String] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        var entries: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard let identity = fileIdentity(of: url), let values = try? url.resourceValues(forKeys: keys) else {
                entries.append("\(url.path) unreadable \(UUID().uuidString)")
                continue
            }
            let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            entries.append("\(url.path) \(identity.device):\(identity.inode) \(values.fileSize ?? -1) \(modified)")
        }
        return entries.sorted()
    }

    nonisolated private static func isInAppInbox(_ url: URL) -> Bool {
        guard url.isFileURL,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        let inboxComponents = documents
            .appending(path: "Inbox", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .pathComponents
        let fileComponents = url
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .pathComponents
        return fileComponents.count > inboxComponents.count
            && fileComponents.starts(with: inboxComponents)
    }

    nonisolated private static func containsDictionary(_ folder: URL) -> Bool {
        let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "ifo" else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true && values?.isSymbolicLink != true { return true }
        }
        return false
    }

    /// Creates a new, empty folder called `name` (or "name 2", "name 3"…) in `directory`.
    /// Creating it is the reservation, so cleanups running at the same time never share one.
    nonisolated private static func reserveFolder(named name: String, in directory: URL) -> URL? {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for suffix in 1 ... 1000 {
            let candidate = directory.appending(path: suffix == 1 ? name : "\(name) \(suffix)", directoryHint: .isDirectory)
            do {
                try fileManager.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    nonisolated private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appending(path: name)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let url = URL(filePath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            candidate = directory.appending(path: numbered)
            suffix += 1
        }
        return candidate
    }

    // MARK: Installing

    private func runInstall(
        id: String,
        attempt: UUID? = nil,
        request: DictionaryInstaller.Request,
        sha512: String?,
        onFinish: @escaping (InstallOutcome) async -> Void
    ) {
        setPhase(.installing(nil), for: id)
        let taskToken = attempt ?? UUID()
        installTasks[id] = (taskToken, Task {
            let outcome: Result<Void, any Error>
            do {
                if let sha512, let file = request.sources.first {
                    try await Checksum.verify(file, sha512: sha512)
                }
                let staged = try await installer.stage(request) { phase in
                    Task { @MainActor in
                        guard self.installTasks[id]?.token == taskToken else { return }
                        self.report(phase, for: id)
                    }
                }
                guard !Task.isCancelled else {
                    // Not committed, so nothing else removes it until the next launch.
                    try? FileManager.default.removeItem(at: staged.workDirectory)
                    throw CancellationError()
                }
                // Reinstalling replaces files; keep them closed in the search engine until commit finishes.
                let replacingIDs = Set(staged.dictionaries.map(\.manifest.id))
                for replacedID in replacingIDs {
                    closingForInstall[replacedID, default: 0] += 1
                }
                var holdingClose = true
                let releaseClose = {
                    guard holdingClose else { return }
                    holdingClose = false
                    for replacedID in replacingIDs {
                        let remaining = (self.closingForInstall[replacedID] ?? 1) - 1
                        if remaining > 0 {
                            self.closingForInstall[replacedID] = remaining
                        } else {
                            self.closingForInstall.removeValue(forKey: replacedID)
                        }
                    }
                }
                defer { releaseClose() }

                await closeEngineDictionaries(replacingIDs)
                guard !Task.isCancelled else {
                    // Close released indexes for replaced dictionaries; reopen them from disk.
                    releaseClose()
                    await reload()
                    try? FileManager.default.removeItem(at: staged.workDirectory)
                    throw CancellationError()
                }
                let installed: [InstalledDictionary]
                do {
                    installed = try library.commit(staged)
                } catch {
                    // Close released indexes for replaced dictionaries; reopen the surviving ones,
                    // and remove staged work in case commit threw before its own cleanup ran.
                    try? FileManager.default.removeItem(at: staged.workDirectory)
                    releaseClose()
                    await reload()
                    throw error
                }
                releaseClose()
                // A dictionary reinstalled while its removal was pending is back for good.
                let installedIDs = Set(installed.map(\.id))
                for id in installedIDs { trashing[id] = nil }
                recentlyRemoved.removeAll { installedIDs.contains($0.id) }
                // Catalog downloads can be downloaded again, so keep them out of iCloud backups.
                for dictionary in installed where dictionary.manifest.origin?.catalogID != nil {
                    var folder = dictionary.folder
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try? folder.setResourceValues(values)
                }
                await reload()
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }

            // Clean up before publishing the result, so a finished install is fully finished.
            let finishOutcome: InstallOutcome = switch outcome {
            case .success:
                .succeeded
            case let .failure(error) where error is CancellationError || error as? DictKitError == .cancelled:
                .cancelled
            case .failure:
                .failed
            }
            await onFinish(finishOutcome)
            let stillOwnsTask = installTasks[id]?.token == taskToken
            if stillOwnsTask {
                installTasks[id] = nil
            }
            // A retried download has a row of its own; leave it alone.
            let ownsRow = attempt.map { installs.first(where: { $0.id == id })?.attempt == $0 } ?? stillOwnsTask
            guard ownsRow else { return }
            switch outcome {
            case .success:
                installs.removeAll { $0.id == id }
            case let .failure(error) where error is CancellationError || error as? DictKitError == .cancelled:
                installs.removeAll { $0.id == id }
            case let .failure(error):
                setPhase(.failed(error.localizedDescription), for: id)
            }
        })
    }

    private func report(_ phase: DictionaryInstaller.Phase, for id: String) {
        guard let index = installs.firstIndex(where: { $0.id == id }),
              case .installing = installs[index].phase
        else { return }
        switch phase {
        case .extracting: installs[index].phase = .installing(nil)
        case let .indexing(fraction): installs[index].phase = .installing(fraction)
        }
    }

    private func setPhase(_ phase: Phase, for id: String) {
        guard let index = installs.firstIndex(where: { $0.id == id }) else { return }
        installs[index].phase = phase
    }

    /// Whether a download event belongs to the download its row shows.
    private func isCurrent(id: String, attempt: UUID?) -> Bool {
        if let attempt, endedAttempts.contains(attempt) { return false }
        guard let shown = installs.first(where: { $0.id == id })?.attempt else { return true }
        return attempt == shown
    }

    @concurrent
    private static func copySecurityScoped(_ urls: [URL], into folder: URL) async throws -> CopiedImport {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var copies: [URL] = []
        var inboxOriginals: [(url: URL, identity: FileIdentity)] = []
        var groupDirs: [URL: URL] = [:]
        var nextGroup = 0
        for url in urls {
            try Task.checkCancellation()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let inboxIdentity = isInAppInbox(url) ? fileIdentity(of: url) : nil
            let parent = url.deletingLastPathComponent().standardizedFileURL
            let targetDir: URL
            if let existingDir = groupDirs[parent],
               !fileManager.fileExists(atPath: existingDir.appending(path: url.lastPathComponent).path) {
                targetDir = existingDir
            } else {
                let dir = folder.appending(path: "\(nextGroup)", directoryHint: .isDirectory)
                nextGroup += 1
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                if groupDirs[parent] == nil {
                    groupDirs[parent] = dir
                }
                targetDir = dir
            }
            let destination = targetDir.appending(path: url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destination)
            copies.append(destination)
            if let inboxIdentity {
                inboxOriginals.append((url: url, identity: inboxIdentity))
            }
        }
        return CopiedImport(copies: copies, inboxOriginals: inboxOriginals)
    }
}

extension LibraryService: DownloadDelegate {
    func downloadDidProgress(id: String, context: String, fraction: Double?) {
        guard isCurrent(id: id, attempt: DownloadContext.decode(context)?.attempt),
              let index = installs.firstIndex(where: { $0.id == id }),
              case .downloading = installs[index].phase
        else { return }
        installs[index].phase = .downloading(fraction)
        installs[index].waitsForWiFi = false
    }

    func downloadDidFinish(id: String, context: String, file: URL) {
        guard let decoded = DownloadContext.decode(context), isCurrent(id: id, attempt: decoded.attempt) else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        endedAttempts.insert(decoded.attempt)
        let entry = decoded.entry
        if !installs.contains(where: { $0.id == id }) {
            // Finished while the app wasn't running, before its row was shown again.
            installs.append(Install(id: id, title: entry.name, phase: .installing(nil), catalogEntry: entry, attempt: decoded.attempt))
        }
        downloader.beginBackgroundWork()
        runInstall(id: id, attempt: decoded.attempt, request: entry.installRequest(for: file), sha512: entry.sha512) { [weak self] _ in
            try? FileManager.default.removeItem(at: file)
            self?.downloader.endBackgroundWork()
        }
    }

    func downloadDidFail(id: String, context: String, error: any Error) {
        let decoded = DownloadContext.decode(context)
        guard isCurrent(id: id, attempt: decoded?.attempt) else { return }
        if let attempt = decoded?.attempt { endedAttempts.insert(attempt) }
        if (error as? URLError)?.code == .cancelled {
            installs.removeAll { $0.id == id }
        } else if installs.contains(where: { $0.id == id }) {
            setPhase(.failed(error.localizedDescription), for: id)
        } else if let entry = decoded?.entry {
            installs.append(Install(
                id: id,
                title: entry.name,
                phase: .failed(error.localizedDescription),
                catalogEntry: entry,
                attempt: decoded?.attempt
            ))
        }
    }
}

/// Stored with the download task, so a download that finishes after a relaunch can still be
/// installed and matched to its row.
nonisolated struct DownloadContext: Codable, Sendable {
    let entry: CatalogEntry
    let attempt: UUID
    let waitsForWiFi: Bool

    var encoded: String {
        (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? ""
    }

    static func decode(_ context: String) -> DownloadContext? {
        try? JSONDecoder().decode(DownloadContext.self, from: Data(context.utf8))
    }
}

enum Checksum {
    @concurrent
    static func verify(_ file: URL, sha512 expected: String) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA512()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.lowercased() else { throw DictKitError.checksumMismatch }
    }
}
