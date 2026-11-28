import Darwin
import Foundation
import os

/// The on-disk library. Disk is the source of truth for what's installed: one folder per
/// dictionary holding its original files, `index.sqlite` and `manifest.json`. `library.json`
/// stores the user's priority order and which dictionaries are turned off.
///
/// Stateless and cheap to copy; the app and the Look Up extension each make their own. Only the
/// app writes, and it does so from one actor.
public struct DictionaryLibrary: Sendable {
    public let root: URL
    var onBeforeReadLock: (@Sendable () -> Void)?
    var onReadingPreferences: (@Sendable () -> Void)?

    public init(root: URL) {
        self.root = root
    }

    /// The shared App Group container, so the Look Up extension sees the same dictionaries.
    /// Falls back to Application Support when the group isn't provisioned (tests, unsigned builds).
    public static func shared(appGroup: String) -> DictionaryLibrary {
        let fileManager = FileManager.default
        let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return DictionaryLibrary(root: base.appending(path: "Dictionaries", directoryHint: .isDirectory))
    }

    var installedDirectory: URL { root.appending(path: "Installed", directoryHint: .isDirectory) }
    /// Where this process stages installs. Each process gets its own folder, so clearing leftovers
    /// from one that was killed never touches an install that's still running.
    var stagingDirectory: URL { stagingRoot.appending(path: Self.processID, directoryHint: .isDirectory) }
    private var stagingRoot: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
    private static let processID = UUID().uuidString
    var trashDirectory: URL { root.appending(path: "Trash", directoryHint: .isDirectory) }
    /// Journals each commit and holds replaced originals, per process like staging, until the
    /// transaction completes. Unlike staging, a relaunch recovers the transaction rather than
    /// deleting originals blindly.
    var replacedDirectory: URL { replacedRoot.appending(path: Self.processID, directoryHint: .isDirectory) }
    private var replacedRoot: URL { root.appending(path: "Replaced", directoryHint: .isDirectory) }
    private var preferencesURL: URL { root.appending(path: "library.json") }
    static let transactionFileName = ".transaction.json"
    static let transactionDirectoryPrefix = ".tx-"
    static let pendingPurgeFileName = ".pending-purge.json"
    static let lockFileName = ".library.lock"
    static let stagingLockFileName = ".staging.lock"
    static let trashReplacingDirectoryName = ".replacing"
    static let trashDisposingDirectoryName = ".disposing"
    static let purgeDisposingPrefix = ".purge-"
    static let trashConfirmedMarkerName = ".confirmed"
    private var lockFileURL: URL {
        root.appending(path: Self.lockFileName)
    }
    private var trashReplacingDirectory: URL {
        trashDirectory.appending(path: Self.trashReplacingDirectoryName, directoryHint: .isDirectory)
    }
    private var trashDisposingDirectory: URL {
        trashDirectory.appending(path: Self.trashDisposingDirectoryName, directoryHint: .isDirectory)
    }

    struct Preferences: Codable, Equatable {
        var order: [DictionaryID] = []
        var disabled: Set<DictionaryID> = []
    }

    struct CommitTransaction: Codable, Equatable {
        enum State: String, Codable {
            case pending
            case committed
        }

        struct Member: Codable, Equatable {
            var id: DictionaryID
            var hadOriginal: Bool
        }

        var state: State
        var members: [Member]
        var addedOrderIDs: [DictionaryID]
    }

    // MARK: Reading

    /// The saved priority order, including dictionaries in the trash that Undo can bring back,
    /// while excluding entries from uncommitted install transactions.
    public var savedOrder: [DictionaryID] {
        withReadLock(fallback: []) {
            guard let pending = pendingSnapshot(),
                  let preferences = try? readPreferences()
            else { return [] }
            return preferences.order.filter { !pending.addedOrderIDs.contains($0) }
        }
    }

    /// Installed dictionaries in priority order, excluding uncommitted new dictionaries and
    /// serving preserved originals for interrupted replacements until recovery settles them.
    public func dictionaries() -> [InstalledDictionary] {
        withReadLock(fallback: []) {
            guard let pending = pendingSnapshot(),
                  let preferences = try? readPreferences()
            else { return [] }
            let fileManager = FileManager.default
            let folders = (try? fileManager.contentsOfDirectory(
                at: installedDirectory,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )) ?? []

            let decoder = JSONDecoder.manifest
            var installed = folders.compactMap { folder -> InstalledDictionary? in
                guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
                      let manifest = try? decoder.decode(DictionaryManifest.self, from: data),
                      manifest.id.isFolderSafe,
                      manifest.id.rawValue == folder.lastPathComponent,
                      !pending.excludedIDs.contains(manifest.id),
                      pending.preservedOriginals[manifest.id] == nil
                else { return nil }
                return InstalledDictionary(
                    manifest: manifest,
                    isEnabled: !preferences.disabled.contains(manifest.id),
                    folder: folder
                )
            }
            for (id, asideFolder) in pending.preservedOriginals {
                guard let data = try? Data(contentsOf: asideFolder.appending(path: "manifest.json")),
                      let manifest = try? decoder.decode(DictionaryManifest.self, from: data),
                      manifest.id == id
                else { continue }
                installed.append(InstalledDictionary(
                    manifest: manifest,
                    isEnabled: !preferences.disabled.contains(id),
                    folder: asideFolder
                ))
            }

            // First occurrence wins: a duplicate in library.json must not crash every launch.
            let order = preferences.order.filter { !pending.addedOrderIDs.contains($0) }
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            return installed.sorted { lhs, rhs in
                switch (rank[lhs.id], rank[rhs.id]) {
                case let (left?, right?): left < right
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): lhs.manifest.installedAt < rhs.manifest.installedAt
                }
            }
        }
    }

    public func folder(for id: DictionaryID) -> URL {
        installedDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
    }

    /// Resolves a path inside a dictionary's `res/` folder, refusing anything that escapes it.
    /// `path` may be a URL's path, which starts with `/`.
    public func resourceURL(for id: DictionaryID, path: String) -> URL? {
        guard id.isFolderSafe else { return nil }
        return withReadLock(fallback: nil) {
            guard let pending = pendingSnapshot(),
                  !pending.excludedIDs.contains(id)
            else { return nil }
            let dictionaryFolder: URL
            if let asideFolder = pending.preservedOriginals[id] {
                dictionaryFolder = asideFolder
            } else {
                guard (try? exactEntryExists(named: id.rawValue, in: installedDirectory)) == true else { return nil }
                dictionaryFolder = folder(for: id)
            }
            let resolvedFolder = dictionaryFolder.resolvingSymlinksInPath()
            let relative = String(path.unicodeScalars.drop { $0 == "/" })
            guard let url = try? ArchiveExtractor.safeDestination(for: relative, in: resolvedFolder.appending(path: "res", directoryHint: .isDirectory))
            else { return nil }
            // Compare real paths as raw UTF-8 bytes so symbolic links can't escape `res/` and
            // combining marks after `/` don't alter prefix matching.
            let resolved = url.resolvingSymlinksInPath().path
            let resPrefix = resolvedFolder.appending(path: "res").path + "/"
            return resolved.utf8.starts(with: resPrefix.utf8) ? url : nil
        }
    }

    // MARK: Writing

    public func setOrder(_ ids: [DictionaryID]) throws {
        try withWriteLock {
            try recoverAllTransactions()
            cleanupDisposing()
            var preferences = try readPreferences()
            var seen = Set<DictionaryID>()
            preferences.order = ids.filter { seen.insert($0).inserted }
            try save(preferences)
        }
    }

    public func setEnabled(_ isEnabled: Bool, for id: DictionaryID) throws {
        try withWriteLock {
            try recoverAllTransactions()
            cleanupDisposing()
            var preferences = try readPreferences()
            if isEnabled {
                preferences.disabled.remove(id)
            } else {
                preferences.disabled.insert(id)
            }
            try save(preferences)
        }
    }

    /// Permanently removes an installed dictionary and forgets its settings when no trashed copy
    /// remains for Undo. Moves the folder into `Trash/.disposing/<id>/` on the same volume before
    /// deleting its files so a partial recursive deletion can never leave a broken dictionary
    /// under `Installed/`, and a subsequent `remove(id)` retries any deferred disposal for `id`.
    public func remove(_ id: DictionaryID) throws {
        guard id.isFolderSafe else { return }
        try withWriteLock {
            try recoverAllTransactions()
            try recoverTrashBackups()
            cleanupDisposing(excluding: id)
            var preferences = try readPreferences()
            let fileManager = FileManager.default
            let hadFolder = try exactEntryExists(named: id.rawValue, in: installedDirectory)
            let hasTrashedCopy = try exactEntryExists(named: id.rawValue, in: trashDirectory)
            var pendingPurge = try readPendingPurge()
            let wasAlreadyPending = pendingPurge.contains(id)
            let shouldClearPreferences = !hasTrashedCopy
            let disposingForID = trashDisposingDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
            var movedDisposingURL: URL?

            if hadFolder {
                // Record pending cleanup (when settings will be cleared) and move out of Installed
                // atomically before deleting files, so a move failure leaves Installed and settings
                // untouched, while a crash or partial deletion never leaves a damaged folder behind.
                if shouldClearPreferences {
                    try fileManager.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
                    pendingPurge.insert(id)
                    try writePendingPurge(pendingPurge)
                }
                do {
                    try fileManager.createDirectory(at: disposingForID, withIntermediateDirectories: true)
                    let target = disposingForID.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                    try fileManager.moveItem(at: folder(for: id), to: target)
                    movedDisposingURL = target
                } catch {
                    if shouldClearPreferences, !wasAlreadyPending {
                        pendingPurge.remove(id)
                        try? updatePendingPurge(pendingPurge)
                    }
                    removeDirectoryIfEmpty(disposingForID)
                    removeDirectoryIfEmpty(trashDisposingDirectory)
                    removeDirectoryIfEmpty(trashDirectory)
                    throw error
                }
            }

            if shouldClearPreferences {
                preferences.order.removeAll { $0 == id }
                preferences.disabled.remove(id)
                do {
                    try save(preferences)
                } catch {
                    if let movedDisposingURL {
                        try? fileManager.removeItem(at: movedDisposingURL)
                        removeDirectoryIfEmpty(disposingForID)
                        removeDirectoryIfEmpty(trashDisposingDirectory)
                    }
                    throw error
                }

                if pendingPurge.remove(id) != nil {
                    try? updatePendingPurge(pendingPurge)
                }
            }

            try disposePendingRemoval(for: id)
        }
    }

    /// Removes a dictionary in a way that can be undone: its folder moves to the trash and its
    /// place in the order is kept until `emptyTrash()`. Close its index first.
    public func trash(_ id: DictionaryID) throws {
        guard id.isFolderSafe else { return }
        try withWriteLock {
            try recoverAllTransactions()
            try recoverTrashBackups()
            cleanupDisposing()
            let fileManager = FileManager.default
            guard try exactEntryExists(named: id.rawValue, in: installedDirectory) else { return }
            let destination = trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: trashDirectory, withIntermediateDirectories: true)

            var previousTrashTx: URL?
            var previousTrashBackup: URL?
            if try exactEntryExists(named: id.rawValue, in: trashDirectory) {
                let txDirectory = trashReplacingDirectory.appending(
                    path: Self.transactionDirectoryPrefix + UUID().uuidString,
                    directoryHint: .isDirectory
                )
                try fileManager.createDirectory(at: txDirectory, withIntermediateDirectories: true)
                let backup = txDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
                do {
                    try fileManager.moveItem(at: destination, to: backup)
                } catch {
                    removeDirectoryIfEmpty(txDirectory)
                    removeDirectoryIfEmpty(trashReplacingDirectory)
                    throw error
                }
                previousTrashTx = txDirectory
                previousTrashBackup = backup
            }

            do {
                try fileManager.moveItem(at: folder(for: id), to: destination)
            } catch {
                if let backup = previousTrashBackup {
                    try? fileManager.moveItem(at: backup, to: destination)
                }
                if let txDirectory = previousTrashTx {
                    removeDirectoryIfEmpty(txDirectory)
                    removeDirectoryIfEmpty(trashReplacingDirectory)
                }
                throw error
            }

            // Replacement is now confirmed. Move the obsolete copy into Trash/.disposing/ (or mark
            // the replacement transaction `.confirmed`) so disposal can be deferred without blocking
            // unrelated writes and can never restore the obsolete copy back into Trash/<id>.
            if let backup = previousTrashBackup, let txDirectory = previousTrashTx {
                if moveIntoDisposing(backup) {
                    removeDirectoryIfEmpty(txDirectory)
                    removeDirectoryIfEmpty(trashReplacingDirectory)
                } else {
                    let confirmedURL = txDirectory.appending(path: Self.trashConfirmedMarkerName)
                    try? Data().write(to: confirmedURL, options: .atomic)
                    if (try? fileManager.removeItem(at: backup)) != nil {
                        try? fileManager.removeItem(at: confirmedURL)
                        removeDirectoryIfEmpty(txDirectory)
                        removeDirectoryIfEmpty(trashReplacingDirectory)
                    }
                }
            }
        }
    }

    /// Puts a trashed dictionary back. Does nothing if it was reinstalled in the meantime or its
    /// trashed folder no longer contains a complete, openable dictionary.
    @discardableResult
    public func restore(_ id: DictionaryID) throws -> Bool {
        guard id.isFolderSafe else { return false }
        return try withWriteLock {
            try recoverAllTransactions()
            try recoverTrashBackups()
            cleanupDisposing()
            let fileManager = FileManager.default
            let trashed = trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
            let folder = folder(for: id)
            guard try exactEntryExists(named: id.rawValue, in: trashDirectory),
                  try folderExistence(at: folder) == .missing,
                  isOpenableDictionary(at: trashed, id: id)
            else {
                return false
            }
            try fileManager.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
            try fileManager.moveItem(at: trashed, to: folder)
            removeDirectoryIfEmpty(trashDirectory)
            return true
        }
    }

    /// Deletes trashed dictionaries for good and forgets their order and on/off settings.
    /// Records IDs durably and moves each entry into `Trash/.disposing/` atomically before
    /// deleting its files so a partial recursive deletion can never leave a damaged dictionary
    /// restorable under `Trash/`. Clears preferences only for dictionaries confirmed absent from
    /// both `Installed` and `Trash`, and retains IDs whose cleanup could not be confirmed so a
    /// subsequent call can finish it.
    public func emptyTrash() throws {
        try withWriteLock {
            try recoverAllTransactions()
            let fileManager = FileManager.default
            guard try folderExistence(at: trashDirectory) == .exists else { return }
            try recoverTrashBackups()
            var firstError = disposePendingEmptyTrash()
            cleanupDisposing(skippingPurge: true)
            guard try folderExistence(at: trashDirectory) == .exists else {
                if let firstError {
                    throw firstError
                }
                return
            }

            let pendingPurge = try readPendingPurge()
            let entries = try fileManager.contentsOfDirectory(at: trashDirectory, includingPropertiesForKeys: nil)
            let trashedEntries = entries.filter {
                $0.lastPathComponent != Self.pendingPurgeFileName
                    && $0.lastPathComponent != Self.trashReplacingDirectoryName
                    && $0.lastPathComponent != Self.trashDisposingDirectoryName
            }
            let trashedIDs = Set(trashedEntries.map { DictionaryID($0.lastPathComponent) }.filter(\.isFolderSafe))
            let combinedPending = pendingPurge.union(trashedIDs)

            // Write pending IDs before moving or deleting any folder so a crash before saving
            // library.json still lets the next emptyTrash() finish clearing their preferences.
            if !trashedIDs.isEmpty {
                try writePendingPurge(combinedPending)
            }

            var stillTrashed = Set<DictionaryID>()
            for entry in trashedEntries {
                let id = DictionaryID(entry.lastPathComponent)
                let target: URL
                do {
                    try fileManager.createDirectory(at: trashDisposingDirectory, withIntermediateDirectories: true)
                    target = trashDisposingDirectory.appending(path: Self.purgeDisposingPrefix + UUID().uuidString)
                    try fileManager.moveItem(at: entry, to: target)
                } catch {
                    if id.isFolderSafe {
                        stillTrashed.insert(id)
                    }
                    firstError = firstError ?? error
                    continue
                }
                do {
                    try fileManager.removeItem(at: target)
                } catch {
                    firstError = firstError ?? error
                }
            }
            removeDirectoryIfEmpty(trashDisposingDirectory)

            var toForget = Set<DictionaryID>()
            var retryLater = Set<DictionaryID>()
            for id in combinedPending.subtracting(stillTrashed) {
                do {
                    if try folderExistence(at: folder(for: id)) == .missing {
                        toForget.insert(id)
                    }
                } catch {
                    retryLater.insert(id)
                    firstError = firstError ?? error
                }
            }

            var prefsCleaned = true
            if !toForget.isEmpty {
                do {
                    var preferences = try readPreferences()
                    let changed = preferences.order.contains(where: { toForget.contains($0) })
                        || !preferences.disabled.isDisjoint(with: toForget)
                    if changed {
                        preferences.order.removeAll { toForget.contains($0) }
                        preferences.disabled.subtract(toForget)
                        try save(preferences)
                    }
                } catch {
                    prefsCleaned = false
                    firstError = firstError ?? error
                }
            }

            var remainingPending = retryLater
            if !prefsCleaned {
                remainingPending.formUnion(toForget)
            }
            do {
                try updatePendingPurge(remainingPending)
            } catch {
                firstError = firstError ?? error
            }

            if firstError == nil {
                removeDirectoryIfEmpty(trashDirectory)
            }
            if let firstError {
                throw firstError
            }
        }
    }

    /// Moves staged dictionaries into the library, replacing any with the same ID, and appends
    /// new ones to the end of the priority order. The full membership is journaled before the
    /// first move so a failure or kill rolls back every member — both replacements and new
    /// dictionaries — leaving the install whole or not at all.
    @discardableResult
    public func commit(_ staged: StagedInstall) throws -> [InstalledDictionary] {
        let fileManager = FileManager.default
        defer {
            try? fileManager.removeItem(at: staged.workDirectory)
            staged.lease?.release()
        }
        return try withWriteLock {
            defer {
                try? fileManager.removeItem(at: staged.workDirectory)
                staged.lease?.release()
                removeDirectoryIfEmpty(stagingDirectory)
                removeDirectoryIfEmpty(stagingRoot)
            }
            try fileManager.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
            // Check every ID before moving anything: an unsafe one could point outside the library,
            // and a repeated one would overwrite another dictionary from the same install.
            var seen = Set<DictionaryID>()
            for dictionary in staged.dictionaries {
                let id = dictionary.manifest.id
                guard id.isFolderSafe, id.rawValue == id.rawValue.lowercased() else {
                    throw DictKitError.unsafeArchivePath(id.rawValue)
                }
                guard seen.insert(id).inserted else { throw DictKitError.malformed("duplicate dictionary ID \(id.rawValue)") }
            }
            // Finish rolling back any unresolved pending/ambiguous commit (from this process or a
            // killed one) before mutating Installed or library.json, and retry deferred cleanup of
            // already-committed backups without blocking on them.
            try recoverAllTransactions()
            cleanupDisposing()
            guard !staged.dictionaries.isEmpty else { return [] }
            // If any ID being installed was already purged from Trash before its settings were cleared,
            // finish clearing those stale settings now without touching unrelated trashed dictionaries.
            try reconcilePendingPurge(for: seen)

            var preferences = try readPreferences()
            let members = try staged.dictionaries.map { dictionary in
                let id = dictionary.manifest.id
                return CommitTransaction.Member(
                    id: id,
                    hadOriginal: try folderExistence(at: folder(for: id)) == .exists
                )
            }
            let addedOrderIDs = members.map(\.id).filter { !preferences.order.contains($0) }
            // Each commit gets its own transaction folder under Replaced/<process>/ so a retained
            // committed journal waiting for backup deletion never collides with a later commit.
            let transactionDirectory = replacedDirectory.appending(
                path: Self.transactionDirectoryPrefix + UUID().uuidString,
                directoryHint: .isDirectory
            )
            try fileManager.createDirectory(at: transactionDirectory, withIntermediateDirectories: true)
            var transaction = CommitTransaction(state: .pending, members: members, addedOrderIDs: addedOrderIDs)
            try write(transaction, in: transactionDirectory)

            var installed: [InstalledDictionary] = []
            do {
                for (dictionary, member) in zip(staged.dictionaries, members) {
                    let id = dictionary.manifest.id
                    let manifestData = try Data(contentsOf: dictionary.folder.appending(path: "manifest.json"))
                    let onDiskManifest = try JSONDecoder.manifest.decode(DictionaryManifest.self, from: manifestData)
                    guard onDiskManifest.id == id else {
                        throw DictKitError.malformed("staged manifest ID \(onDiskManifest.id.rawValue) does not match \(id.rawValue)")
                    }
                    let destination = folder(for: id)
                    if member.hadOriginal {
                        let aside = transactionDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
                        try fileManager.moveItem(at: destination, to: aside)
                    }
                    try fileManager.moveItem(at: dictionary.folder, to: destination)
                    if !preferences.order.contains(id) {
                        preferences.order.append(id)
                    }
                    installed.append(InstalledDictionary(
                        manifest: onDiskManifest,
                        isEnabled: !preferences.disabled.contains(id),
                        folder: destination
                    ))
                }
                try save(preferences)
                transaction.state = .committed
                try write(transaction, in: transactionDirectory)
            } catch {
                // Roll back through the journal. If a file can't be removed or moved back, the
                // pending journal and set-aside originals remain so a retry or relaunch restores them.
                _ = recoverTransaction(in: transactionDirectory)
                removeDirectoryIfEmpty(replacedDirectory)
                removeDirectoryIfEmpty(replacedRoot)
                throw error
            }
            // The transaction is durably committed; clean up set-aside originals and the journal.
            // If cleanup can't finish now, the `.committed` journal stays retryable without blocking writes.
            _ = recoverTransaction(in: transactionDirectory)
            removeDirectoryIfEmpty(replacedDirectory)
            removeDirectoryIfEmpty(replacedRoot)
            return installed
        }
    }

    /// Creates a new staging work directory and acquires an exclusive `flock` lease on it under
    /// the library lock so concurrent `removeLeftoverStaging()` can never delete an active install.
    func createStagedWorkDirectory() throws -> (workDirectory: URL, lease: StagingLease) {
        try withWriteLock {
            let fileManager = FileManager.default
            let work = stagingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
            let lockURL = work.appending(path: Self.stagingLockFileName)
            let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else {
                let err = errno
                try? fileManager.removeItem(at: work)
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            do {
                try lock(fd: fd, operation: LOCK_EX)
            } catch {
                close(fd)
                try? fileManager.removeItem(at: work)
                throw error
            }
            return (work, StagingLease(fileDescriptor: fd))
        }
    }

    /// Clears half-finished installs left behind if the app was killed mid-install, rolling back
    /// incomplete commits as a unit and removing set-aside originals from commits that already
    /// finished. Active staging folders owned by this process or another live process are left alone.
    public func removeLeftoverStaging() {
        let fd = open(lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard (try? lock(fd: fd, operation: LOCK_EX)) != nil else { return }
        defer { _ = flock(fd, LOCK_UN) }

        let fileManager = FileManager.default
        let interrupted = (try? fileManager.contentsOfDirectory(
            at: replacedRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )) ?? []
        for process in interrupted {
            guard (try? process.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            _ = recoverProcess(in: process)
        }
        removeDirectoryIfEmpty(replacedRoot)
        let folders = (try? fileManager.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        for folder in folders {
            cleanStaleStagingProcessFolder(folder)
        }
        removeDirectoryIfEmpty(stagingRoot)
        cleanupDisposing()
    }

    private func cleanStaleStagingProcessFolder(_ processFolder: URL) {
        let fileManager = FileManager.default
        guard let isProcessDirectory = try? processFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
            return
        }
        guard isProcessDirectory else {
            try? fileManager.removeItem(at: processFolder)
            return
        }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: processFolder,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }
        for entry in entries {
            guard let isEntryDirectory = try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                continue
            }
            guard isEntryDirectory else {
                try? fileManager.removeItem(at: entry)
                continue
            }
            let lockURL = entry.appending(path: Self.stagingLockFileName)
            let lockExistence: FolderExistence
            do {
                lockExistence = try folderExistence(at: lockURL)
            } catch {
                continue
            }
            guard lockExistence == .exists else {
                try? fileManager.removeItem(at: entry)
                continue
            }
            let leaseFD = open(lockURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard leaseFD >= 0 else { continue }
            defer { close(leaseFD) }
            guard flock(leaseFD, LOCK_EX | LOCK_NB) == 0 else {
                // An active install in this or another process still holds this staging lease.
                continue
            }
            defer { _ = flock(leaseFD, LOCK_UN) }
            try? fileManager.removeItem(at: entry)
        }
        removeDirectoryIfEmpty(processFolder)
    }

    // MARK: Locking

    /// Acquires an exclusive advisory file lock (`flock`) across processes and threads for writes.
    private func withWriteLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        try lock(fd: fd, operation: LOCK_EX)
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    /// Acquires a shared advisory file lock (`flock`) across processes and threads so reads never
    /// overlap an in-flight commit or rollback. Returns `fallback` when the library root does not
    /// exist yet or the lock cannot be acquired, rather than returning an unvalidated scan.
    private func withReadLock<T>(fallback: T, _ body: () -> T) -> T {
        var fd = open(lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return fallback
            }
            if err == EACCES || err == EROFS || err == EPERM {
                fd = open(lockFileURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            }
            if fd < 0 {
                return fallback
            }
        }
        defer { close(fd) }
        onBeforeReadLock?()
        do {
            try lock(fd: fd, operation: LOCK_SH)
        } catch {
            return fallback
        }
        defer { _ = flock(fd, LOCK_UN) }
        return body()
    }

    private func lock(fd: Int32, operation: Int32) throws {
        while flock(fd, operation) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private struct PendingSnapshot {
        var excludedIDs: Set<DictionaryID> = []
        var preservedOriginals: [DictionaryID: URL] = [:]
        var addedOrderIDs: Set<DictionaryID> = []
    }

    /// Inspects `Replaced/` for uncommitted transactions left behind by a killed writer so
    /// read-only callers never expose partially committed install batches. Returns `nil` when
    /// `Replaced/` or any existing journal cannot be read or decoded, signalling an indeterminate
    /// state so read APIs fall back instead of exposing potentially uncommitted members.
    private func pendingSnapshot() -> PendingSnapshot? {
        let rootExistence: FolderExistence
        do {
            rootExistence = try folderExistence(at: replacedRoot)
        } catch {
            return nil
        }
        guard rootExistence == .exists else { return PendingSnapshot() }
        let fileManager = FileManager.default
        guard let processes = try? fileManager.contentsOfDirectory(
            at: replacedRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ) else {
            return nil
        }
        var snapshot = PendingSnapshot()
        for process in processes {
            guard let isDirectory = try? process.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                return nil
            }
            guard isDirectory == true else { continue }
            let directJournal = process.appending(path: Self.transactionFileName)
            let directExistence: FolderExistence
            do {
                directExistence = try folderExistence(at: directJournal)
            } catch {
                return nil
            }
            if directExistence == .exists {
                guard inspectPendingTransaction(in: process, into: &snapshot) else { return nil }
                continue
            }
            guard let entries = try? fileManager.contentsOfDirectory(
                at: process,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else {
                return nil
            }
            for entry in entries {
                let name = entry.lastPathComponent
                if name.hasPrefix(Self.transactionDirectoryPrefix) {
                    guard let entryIsDirectory = try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                        return nil
                    }
                    guard entryIsDirectory == true else { continue }
                    guard inspectPendingTransaction(in: entry, into: &snapshot) else { return nil }
                } else if DictionaryID(name).isFolderSafe {
                    guard let entryIsDirectory = try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                        return nil
                    }
                    guard entryIsDirectory == true else { continue }
                    let id = DictionaryID(name)
                    guard let installedExistence = try? folderExistence(at: folder(for: id)),
                          installedExistence == .missing,
                          !snapshot.excludedIDs.contains(id),
                          snapshot.preservedOriginals[id] == nil
                    else { return nil }
                    snapshot.preservedOriginals[id] = entry
                }
            }
        }
        return snapshot
    }

    /// Returns `false` if the journal exists (or cannot be checked) and cannot be read or decoded,
    /// or if a missing-journal directory contains an unjournaled backup that conflicts with `Installed/`.
    private func inspectPendingTransaction(in transactionDirectory: URL, into snapshot: inout PendingSnapshot) -> Bool {
        let transactionURL = transactionDirectory.appending(path: Self.transactionFileName)
        let existence: FolderExistence
        do {
            existence = try folderExistence(at: transactionURL)
        } catch {
            return false
        }
        guard existence == .exists else {
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: transactionDirectory,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else { return false }
            for child in children {
                let id = DictionaryID(child.lastPathComponent)
                guard id.isFolderSafe else { continue }
                guard let isDirectory = try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                    return false
                }
                guard isDirectory == true else { continue }
                guard let installedExistence = try? folderExistence(at: folder(for: id)),
                      installedExistence == .missing,
                      !snapshot.excludedIDs.contains(id),
                      snapshot.preservedOriginals[id] == nil
                else { return false }
                snapshot.preservedOriginals[id] = child
            }
            return true
        }
        guard let data = try? Data(contentsOf: transactionURL),
              let transaction = try? JSONDecoder().decode(CommitTransaction.self, from: data)
        else { return false }
        guard transaction.state == .pending else { return true }
        for member in transaction.members where member.id.isFolderSafe {
            if !member.hadOriginal {
                guard snapshot.preservedOriginals[member.id] == nil else { return false }
                snapshot.excludedIDs.insert(member.id)
            } else {
                let aside = transactionDirectory.appending(path: member.id.rawValue, directoryHint: .isDirectory)
                guard let asideExistence = try? folderExistence(at: aside) else { return false }
                if asideExistence == .exists {
                    guard !snapshot.excludedIDs.contains(member.id),
                          snapshot.preservedOriginals[member.id] == nil
                    else { return false }
                    snapshot.preservedOriginals[member.id] = aside
                }
            }
        }
        snapshot.addedOrderIDs.formUnion(transaction.addedOrderIDs.filter(\.isFolderSafe))
        return true
    }

    private enum RecoveryOutcome {
        case clean
        /// Committed backup cleanup couldn't finish yet; kept retryable without blocking writes.
        case deferredCleanup
        /// A pending, unreadable, or ambiguous transaction could not be settled; blocks writes.
        case blocked(any Error)

        mutating func merge(_ other: RecoveryOutcome) {
            switch (self, other) {
            case (.blocked, _): break
            case (_, .blocked): self = other
            case (.clean, .deferredCleanup): self = .deferredCleanup
            default: break
            }
        }
    }

    /// Finishes clearing stale preferences for any IDs in `ids` that were previously purged from
    /// Trash before `library.json` was saved, without touching unrelated trashed dictionaries.
    private func reconcilePendingPurge(for ids: Set<DictionaryID>) throws {
        try recoverTrashBackups()
        var pending = try readPendingPurge()
        let affected = pending.intersection(ids)
        guard !affected.isEmpty else { return }

        var toForget = Set<DictionaryID>()
        var alreadyInstalled = Set<DictionaryID>()
        for id in affected {
            if try folderExistence(at: folder(for: id)) == .exists {
                alreadyInstalled.insert(id)
                continue
            }
            let trashed = trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
            if try folderExistence(at: trashed) == .missing {
                toForget.insert(id)
            }
        }

        if !toForget.isEmpty {
            var preferences = try readPreferences()
            let changed = preferences.order.contains(where: { toForget.contains($0) })
                || !preferences.disabled.isDisjoint(with: toForget)
            if changed {
                preferences.order.removeAll { toForget.contains($0) }
                preferences.disabled.subtract(toForget)
                try save(preferences)
            }
        }

        guard !toForget.isEmpty || !alreadyInstalled.isEmpty else { return }
        pending.subtract(toForget)
        pending.subtract(alreadyInstalled)
        try updatePendingPurge(pending)
    }

    /// Settles any previous Trash copy left in `Trash/.replacing/` if `trash(_:)` was killed
    /// mid-replacement. Unresolved replacements block writes until settled; once a replacement is
    /// confirmed (via `.confirmed` or `Trash/<id>` existing), the obsolete backup moves to
    /// `Trash/.disposing/` (or is marked `.confirmed`) so disposal never blocks unrelated writes
    /// and can never restore the obsolete copy back into `Trash/<id>`.
    private func recoverTrashBackups() throws {
        guard try folderExistence(at: trashReplacingDirectory) == .exists else { return }
        let fileManager = FileManager.default
        let entries = try fileManager.contentsOfDirectory(at: trashReplacingDirectory, includingPropertiesForKeys: [.isDirectoryKey])
        var firstError: (any Error)?
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(Self.transactionDirectoryPrefix) {
                let isDirectory: Bool
                do {
                    isDirectory = try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                } catch {
                    firstError = firstError ?? error
                    continue
                }
                guard isDirectory else { continue }
                do {
                    try recoverTrashTransaction(in: entry)
                } catch {
                    firstError = firstError ?? error
                }
            } else if DictionaryID(name).isFolderSafe {
                do {
                    try settleTrashBackup(entry, id: DictionaryID(name), transactionDirectory: nil)
                } catch {
                    firstError = firstError ?? error
                }
            }
        }
        removeDirectoryIfEmpty(trashReplacingDirectory)
        if let firstError {
            throw firstError
        }
    }

    private func recoverTrashTransaction(in txDirectory: URL) throws {
        let fileManager = FileManager.default
        let confirmedURL = txDirectory.appending(path: Self.trashConfirmedMarkerName)
        if try folderExistence(at: confirmedURL) == .exists {
            // Replacement was already confirmed; dispose best-effort without blocking unrelated writes.
            guard let children = try? fileManager.contentsOfDirectory(at: txDirectory, includingPropertiesForKeys: nil) else {
                return
            }
            var allCleared = true
            for child in children where child.lastPathComponent != Self.trashConfirmedMarkerName {
                if !disposeObsoleteTrashBackup(child) {
                    allCleared = false
                }
            }
            if allCleared {
                try? fileManager.removeItem(at: confirmedURL)
                removeDirectoryIfEmpty(txDirectory)
            }
            return
        }

        let children = try fileManager.contentsOfDirectory(at: txDirectory, includingPropertiesForKeys: nil)
        let backups = children.filter { DictionaryID($0.lastPathComponent).isFolderSafe }
        for backup in backups {
            try settleTrashBackup(backup, id: DictionaryID(backup.lastPathComponent), transactionDirectory: txDirectory)
        }
        if (try? folderExistence(at: confirmedURL)) != .exists {
            removeDirectoryIfEmpty(txDirectory)
        }
    }

    private func settleTrashBackup(_ backup: URL, id: DictionaryID, transactionDirectory: URL?) throws {
        let fileManager = FileManager.default
        let destination = trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
        if try exactEntryExists(named: id.rawValue, in: trashDirectory) {
            // The new Trash entry is in place, so `backup` is confirmed obsolete.
            // Move it into `.disposing/` (or record `.confirmed`) before attempting deletion so a
            // later restore/purge of `Trash/<id>` can never resurrect this obsolete copy.
            if moveIntoDisposing(backup) {
                return
            }
            if let transactionDirectory {
                let confirmedURL = transactionDirectory.appending(path: Self.trashConfirmedMarkerName)
                try Data().write(to: confirmedURL, options: .atomic)
                _ = disposeObsoleteTrashBackup(backup)
                return
            }
            try fileManager.removeItem(at: backup)
        } else {
            try fileManager.moveItem(at: backup, to: destination)
        }
    }

    @discardableResult
    private func moveIntoDisposing(_ folder: URL) -> Bool {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: trashDisposingDirectory, withIntermediateDirectories: true)
            let target = trashDisposingDirectory.appending(path: ".trash-" + UUID().uuidString, directoryHint: .isDirectory)
            try fileManager.moveItem(at: folder, to: target)
            try? fileManager.removeItem(at: target)
            removeDirectoryIfEmpty(trashDisposingDirectory)
            return true
        } catch {
            removeDirectoryIfEmpty(trashDisposingDirectory)
            return false
        }
    }

    @discardableResult
    private func disposeObsoleteTrashBackup(_ folder: URL) -> Bool {
        if moveIntoDisposing(folder) {
            return true
        }
        do {
            try FileManager.default.removeItem(at: folder)
            return true
        } catch {
            return false
        }
    }

    private func disposePendingRemoval(for id: DictionaryID) throws {
        guard try exactEntryExists(named: id.rawValue, in: trashDisposingDirectory) else { return }
        let fileManager = FileManager.default
        let disposingForID = trashDisposingDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
        let children = try fileManager.contentsOfDirectory(at: disposingForID, includingPropertiesForKeys: nil)
        var firstError: (any Error)?
        for child in children {
            do {
                try fileManager.removeItem(at: child)
            } catch {
                firstError = firstError ?? error
            }
        }
        removeDirectoryIfEmpty(disposingForID)
        removeDirectoryIfEmpty(trashDisposingDirectory)
        removeDirectoryIfEmpty(trashDirectory)
        if let firstError {
            throw firstError
        }
    }

    private func disposePendingEmptyTrash() -> (any Error)? {
        let fileManager = FileManager.default
        let entries: [URL]
        do {
            guard try folderExistence(at: trashDisposingDirectory) == .exists else { return nil }
            entries = try fileManager.contentsOfDirectory(at: trashDisposingDirectory, includingPropertiesForKeys: nil)
        } catch {
            return error
        }
        var firstError: (any Error)?
        for entry in entries where entry.lastPathComponent.hasPrefix(Self.purgeDisposingPrefix) {
            do {
                try fileManager.removeItem(at: entry)
            } catch {
                firstError = firstError ?? error
            }
        }
        removeDirectoryIfEmpty(trashDisposingDirectory)
        removeDirectoryIfEmpty(trashDirectory)
        return firstError
    }

    private func cleanupDisposing(excluding excludedID: DictionaryID? = nil, skippingPurge: Bool = false) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(at: trashDisposingDirectory, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            if skippingPurge, name.hasPrefix(Self.purgeDisposingPrefix) {
                continue
            }
            if let excludedID, name.utf8.elementsEqual(excludedID.rawValue.utf8) {
                continue
            }
            if DictionaryID(name).isFolderSafe,
               let children = try? fileManager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                for child in children {
                    try? fileManager.removeItem(at: child)
                }
                removeDirectoryIfEmpty(entry)
            } else {
                try? fileManager.removeItem(at: entry)
            }
        }
        removeDirectoryIfEmpty(trashDisposingDirectory)
        removeDirectoryIfEmpty(trashDirectory)
    }

    /// Resolves every leftover transaction under `Replaced/` (both older processes and this one).
    /// Throws if `Replaced/` cannot be inspected or any pending/ambiguous transaction remains
    /// unresolved; failed cleanup of already-committed backups stays retryable without blocking.
    private func recoverAllTransactions() throws {
        guard try folderExistence(at: replacedRoot) == .exists else { return }
        let processes = try FileManager.default.contentsOfDirectory(
            at: replacedRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )
        var outcome = RecoveryOutcome.clean
        for process in processes {
            let isDirectory: Bool
            do {
                isDirectory = try process.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            } catch {
                outcome.merge(.blocked(error))
                continue
            }
            guard isDirectory else { continue }
            outcome.merge(recoverProcess(in: process))
        }
        if case let .blocked(error) = outcome {
            throw error
        }
        removeDirectoryIfEmpty(replacedRoot)
    }

    /// Recovers a `Replaced/<process>` folder, handling per-commit `.tx-<uuid>` subdirectories as
    /// well as legacy direct journals or unjournaled backup folders placed in the process folder.
    private func recoverProcess(in processDirectory: URL) -> RecoveryOutcome {
        do {
            guard try folderExistence(at: processDirectory) == .exists else { return .clean }
            let directJournal = processDirectory.appending(path: Self.transactionFileName)
            if try folderExistence(at: directJournal) == .exists {
                return recoverTransaction(in: processDirectory)
            }
        } catch {
            return .blocked(error)
        }

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: processDirectory,
                includingPropertiesForKeys: [.isDirectoryKey]
            )
        } catch {
            return .blocked(error)
        }

        var outcome = RecoveryOutcome.clean
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(Self.transactionDirectoryPrefix) {
                let isDirectory: Bool
                do {
                    isDirectory = try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                } catch {
                    outcome.merge(.blocked(error))
                    continue
                }
                guard isDirectory else { continue }
                outcome.merge(recoverTransaction(in: entry))
            } else if DictionaryID(name).isFolderSafe {
                outcome.merge(recoverUnjournaledAside(entry))
            }
        }

        if case .clean = outcome {
            removeDirectoryIfEmpty(processDirectory)
        }
        return outcome
    }

    /// Settles one transaction directory according to its journal.
    /// Pending, corrupt, or unjournaled failures return `.blocked`; failed deletion of backups
    /// authorized by a `.committed` journal returns `.deferredCleanup`.
    private func recoverTransaction(in transactionDirectory: URL) -> RecoveryOutcome {
        let fileManager = FileManager.default
        let transactionURL = transactionDirectory.appending(path: Self.transactionFileName)
        do {
            guard try folderExistence(at: transactionDirectory) == .exists else { return .clean }
            guard try folderExistence(at: transactionURL) == .exists else {
                return recoverUnjournaled(in: transactionDirectory)
            }
        } catch {
            return .blocked(error)
        }

        let transaction: CommitTransaction
        do {
            let data = try Data(contentsOf: transactionURL)
            transaction = try JSONDecoder().decode(CommitTransaction.self, from: data)
        } catch {
            // The journal exists but cannot be read or decoded, so the transaction's outcome is
            // unknown. Leave the journal and every backup untouched until it can be inspected.
            return .blocked(error)
        }

        var firstError: (any Error)?
        switch transaction.state {
        case .committed:
            for member in transaction.members where member.id.isFolderSafe {
                let aside = transactionDirectory.appending(path: member.id.rawValue, directoryHint: .isDirectory)
                do {
                    guard try folderExistence(at: aside) == .exists else { continue }
                    try fileManager.removeItem(at: aside)
                } catch {
                    firstError = firstError ?? error
                }
            }
            if firstError == nil {
                do {
                    try fileManager.removeItem(at: transactionURL)
                } catch {
                    firstError = error
                }
            }
            if firstError != nil {
                return .deferredCleanup
            }
            do {
                let remaining = try fileManager.contentsOfDirectory(atPath: transactionDirectory.path)
                if remaining.isEmpty {
                    try? fileManager.removeItem(at: transactionDirectory)
                    return .clean
                }
                return recoverUnjournaled(in: transactionDirectory)
            } catch {
                return .blocked(error)
            }

        case .pending:
            for member in transaction.members.reversed() where member.id.isFolderSafe {
                let destination = folder(for: member.id)
                let aside = transactionDirectory.appending(path: member.id.rawValue, directoryHint: .isDirectory)
                if member.hadOriginal {
                    do {
                        guard try folderExistence(at: aside) == .exists else { continue }
                        if try folderExistence(at: destination) == .exists {
                            try fileManager.removeItem(at: destination)
                        }
                        try fileManager.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
                        try fileManager.moveItem(at: aside, to: destination)
                    } catch {
                        firstError = firstError ?? error
                    }
                } else {
                    do {
                        if try folderExistence(at: destination) == .exists {
                            try fileManager.removeItem(at: destination)
                        }
                    } catch {
                        firstError = firstError ?? error
                    }
                }
            }
            if !transaction.addedOrderIDs.isEmpty {
                let added = Set(transaction.addedOrderIDs)
                do {
                    var preferences = try readPreferences()
                    if preferences.order.contains(where: { added.contains($0) }) {
                        preferences.order.removeAll { added.contains($0) }
                        try save(preferences)
                    }
                } catch {
                    firstError = firstError ?? error
                }
            }
            if firstError == nil {
                do {
                    try fileManager.removeItem(at: transactionURL)
                } catch {
                    firstError = error
                }
            }
            if let firstError {
                return .blocked(firstError)
            }
            do {
                let remaining = try fileManager.contentsOfDirectory(atPath: transactionDirectory.path)
                if remaining.isEmpty {
                    try? fileManager.removeItem(at: transactionDirectory)
                    return .clean
                }
                return recoverUnjournaled(in: transactionDirectory)
            } catch {
                return .blocked(error)
            }
        }
    }

    /// Fallback when a transaction folder has no valid journal: restore originals whose installed
    /// folder is confirmed missing, and preserve any backup whose destination exists or cannot be inspected.
    private func recoverUnjournaled(in directory: URL) -> RecoveryOutcome {
        let asides: [URL]
        do {
            asides = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            return .blocked(error)
        }
        var outcome = RecoveryOutcome.clean
        for aside in asides where DictionaryID(aside.lastPathComponent).isFolderSafe {
            outcome.merge(recoverUnjournaledAside(aside))
        }
        if case .clean = outcome {
            removeDirectoryIfEmpty(directory)
        }
        return outcome
    }

    private func recoverUnjournaledAside(_ aside: URL) -> RecoveryOutcome {
        let id = DictionaryID(aside.lastPathComponent)
        guard id.isFolderSafe else { return .clean }
        let destination = folder(for: id)
        do {
            if try folderExistence(at: destination) == .exists {
                return .blocked(DictKitError.malformed("unresolved backup for \(id.rawValue)"))
            }
            try FileManager.default.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: aside, to: destination)
            return .clean
        } catch {
            return .blocked(error)
        }
    }

    private var pendingPurgeURL: URL {
        trashDirectory.appending(path: Self.pendingPurgeFileName)
    }

    private func readPendingPurge() throws -> Set<DictionaryID> {
        guard try folderExistence(at: pendingPurgeURL) == .exists else { return [] }
        let data = try Data(contentsOf: pendingPurgeURL)
        return Set(try JSONDecoder().decode([DictionaryID].self, from: data).filter(\.isFolderSafe))
    }

    private func writePendingPurge(_ ids: Set<DictionaryID>) throws {
        try JSONEncoder().encode(Array(ids).sorted { $0.rawValue < $1.rawValue })
            .write(to: pendingPurgeURL, options: .atomic)
    }

    private func updatePendingPurge(_ ids: Set<DictionaryID>) throws {
        if ids.isEmpty {
            if try folderExistence(at: pendingPurgeURL) == .exists {
                try FileManager.default.removeItem(at: pendingPurgeURL)
            }
            removeDirectoryIfEmpty(trashDirectory)
        } else {
            try writePendingPurge(ids)
        }
    }

    private func removeDirectoryIfEmpty(_ directory: URL) {
        // rmdir(2) atomically fails with ENOTEMPTY if a child appears concurrently.
        _ = rmdir(directory.path)
    }

    /// Whether `directory` contains an entry whose name matches `name` byte for byte.
    /// Prevents case-insensitive filesystems from mutating a differently-cased folder.
    private func exactEntryExists(named name: String, in directory: URL) throws -> Bool {
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return false
        }
        return entries.contains { $0.utf8.elementsEqual(name.utf8) }
    }

    private func write(_ transaction: CommitTransaction, in processDirectory: URL) throws {
        try JSONEncoder().encode(transaction).write(
            to: processDirectory.appending(path: Self.transactionFileName),
            options: .atomic
        )
    }

    private enum FolderExistence {
        case exists
        case missing
    }

    private func folderExistence(at url: URL) throws -> FolderExistence {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return .exists
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return .missing
        }
    }

    private func isOpenableDictionary(at folder: URL, id: DictionaryID) -> Bool {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONDecoder.manifest.decode(DictionaryManifest.self, from: data),
              manifest.id == id,
              let format = FormatRegistry.format(manifest.format),
              (try? format.open(folder: folder)) != nil,
              let index = try? HeadwordIndex(url: folder.appending(path: HeadwordIndex.fileName))
        else { return false }
        index.close()
        return true
    }

    /// Reads `library.json`, returning empty preferences only when the file does not exist.
    /// Read and decode failures propagate so mutations and recovery never overwrite unreadable settings.
    private func readPreferences() throws -> Preferences {
        let data: Data
        do {
            data = try Data(contentsOf: preferencesURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            onReadingPreferences?()
            return Preferences()
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            onReadingPreferences?()
            return Preferences()
        }
        onReadingPreferences?()
        return try JSONDecoder().decode(Preferences.self, from: data)
    }

    private func save(_ preferences: Preferences) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(preferences).write(to: preferencesURL, options: .atomic)
    }
}

/// Holds an exclusive `flock` lease on a staging work directory from `stage()` through `commit()`,
/// preventing another process's startup cleanup from deleting an active install.
final class StagingLease: @unchecked Sendable {
    private let fileDescriptor: OSAllocatedUnfairLock<Int32>

    init(fileDescriptor: Int32) {
        self.fileDescriptor = OSAllocatedUnfairLock(initialState: fileDescriptor)
    }

    func release() {
        let fd = fileDescriptor.withLock { current -> Int32 in
            let previous = current
            current = -1
            return previous
        }
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
    }

    deinit {
        release()
    }
}

extension JSONDecoder {
    static var manifest: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension JSONEncoder {
    static var manifest: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
