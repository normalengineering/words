@testable import DictKit
import Darwin
import Foundation
import os
import Testing
import ZIPFoundation

/// Archive → install → library.
struct LibraryTests {
    private let fixture: LibraryFixture
    private var library: DictionaryLibrary { fixture.library }

    init() throws {
        fixture = try LibraryFixture()
    }

    private func expectEmptyOrAbsent(_ directory: URL) throws {
        do {
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        }
    }

    @Test func installsEveryDictionaryInAnArchive() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        try #require(installed.count == 2)
        #expect(installed.map(\.name) == ["English", "Thesaurus"])
        #expect(installed.map(\.id.rawValue) == ["pack_1", "pack_2"])
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
        #expect(installed[0].manifest.entryCount == 8)
        #expect(installed[0].manifest.synonymCount == 1)
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test func trashedDictionariesCanBeRestoredOrDeleted() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        try #require(installed.count == 2)
        let first = installed[0].id
        try library.setOrder([installed[1].id, first])

        try library.trash(first)
        #expect(library.dictionaries().map(\.id) == [installed[1].id])
        #expect(!FileManager.default.fileExists(atPath: library.folder(for: first).path))

        #expect(try library.restore(first))
        #expect(library.dictionaries().map(\.id) == [installed[1].id, first], "Restored in its old place")

        try library.trash(first)
        try library.emptyTrash()
        #expect(try !library.restore(first))
        #expect(library.dictionaries().map(\.id) == [installed[1].id])
        #expect(!FileManager.default.fileExists(atPath: library.trashDirectory.path))
    }

    @Test func reinstallingReplacesTheDictionaryInPlace() async throws {
        let first = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus")
        let english = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")
        let firstID = try #require(first.first?.id)
        let englishID = try #require(english.first?.id)
        try library.setOrder([firstID, englishID])
        try library.setEnabled(false, for: firstID)
        try library.trash(firstID)

        let second = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus")
        #expect(first.map(\.id) == second.map(\.id))
        let dictionaries = library.dictionaries()
        #expect(dictionaries.map(\.id) == [firstID, englishID], "Keeps its place in the order")
        #expect(dictionaries.first { $0.id == firstID }?.isEnabled == false, "Stays switched off")
        #expect(try !library.restore(firstID), "The trashed copy doesn't replace the reinstall")
    }

    @Test func replacingAnInstalledDictionarySwapsInTheNewContent() async throws {
        let original = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "dict")
        let id = try #require(original.first?.id)
        #expect(library.dictionaries().map(\.name) == ["English"])

        // Leave the original in Installed and commit distinct replacement content under the same ID.
        let replacement = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "dict")
        #expect(replacement.map(\.id) == [id])
        #expect(library.dictionaries().map(\.name) == ["Thesaurus"])
        let source = try StarDictFormat.open(folder: library.folder(for: id))
        #expect(source.metadata.name == "Thesaurus")
        #expect(library.dictionaries().first?.manifest.entryCount == 2)
        try expectEmptyOrAbsent(library.replacedDirectory)
    }

    @Test func aFailedCommitPutsBackWhatItMoved() async throws {
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        // The same IDs with the contents swapped, so the copies can be told apart.
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus, LibraryFixture.english])],
            preferredID: DictionaryID("pack"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        try #require(staged.dictionaries.count == 2)
        // The second can't be moved in, after the first already replaced its copy.
        try FileManager.default.removeItem(at: staged.dictionaries[1].folder)
        #expect(throws: (any Error).self) { try library.commit(staged) }

        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
        #expect(!FileManager.default.fileExists(atPath: staged.workDirectory.path))
        try expectEmptyOrAbsent(library.replacedDirectory)
    }

    @Test func anInterruptedMultiDictionaryCommitDuringMovesRollsBackWholeAtLaunch() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        let newID = DictionaryID("added")
        let unmovedID = DictionaryID("unmoved")

        // Stage replacement/new folders in a killed process's `.tx-*` transaction layout.
        let earlierStaging = library.root.appending(path: "Staging/earlier-run", directoryHint: .isDirectory)
        let earlierProcess = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        let earlierTx = earlierProcess.appending(
            path: DictionaryLibrary.transactionDirectoryPrefix + "interrupted",
            directoryHint: .isDirectory
        )
        let earlierWork = earlierStaging.appending(path: "work-1/dictionary-3", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierWork, withIntermediateDirectories: true)
        try Data("unmoved".utf8).write(to: earlierWork.appending(path: "manifest.json"))

        // Simulate a kill mid-moves (old order still on disk in library.json):
        // - `english` was replaced on disk (new copy in Installed, original in Replaced/.tx-*)
        // - `thesaurus` was set aside before its replacement moved in
        // - `added` had no previous folder, and its new folder already landed in Installed
        // - `unmoved` never left Staging
        let stagedNew = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let stagedAdded = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: newID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer {
            try? fileManager.removeItem(at: stagedNew.workDirectory)
            try? fileManager.removeItem(at: stagedAdded.workDirectory)
        }
        try fileManager.createDirectory(at: earlierTx, withIntermediateDirectories: true)
        try fileManager.moveItem(at: english.folder, to: earlierTx.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: try #require(stagedNew.dictionaries.first?.folder), to: english.folder)
        try fileManager.moveItem(at: try #require(stagedAdded.dictionaries.first?.folder), to: library.folder(for: newID))
        try fileManager.moveItem(at: thesaurus.folder, to: earlierTx.appending(path: thesaurus.id.rawValue))

        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [
                .init(id: english.id, hadOriginal: true),
                .init(id: newID, hadOriginal: false),
                .init(id: thesaurus.id, hadOriginal: true),
                .init(id: unmovedID, hadOriginal: false),
            ],
            addedOrderIDs: [newID, unmovedID]
        )
        try JSONEncoder().encode(transaction).write(
            to: earlierTx.appending(path: DictionaryLibrary.transactionFileName)
        )

        library.removeLeftoverStaging()
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
        #expect(library.savedOrder == [english.id, thesaurus.id])
        #expect(!fileManager.fileExists(atPath: library.folder(for: newID).path))
        #expect(!fileManager.fileExists(atPath: earlierProcess.path))
        #expect(!fileManager.fileExists(atPath: earlierStaging.path))
    }

    @Test func anInterruptedMultiDictionaryCommitAfterSavingOrderRollsBackWholeAtLaunch() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let newID = DictionaryID("added")

        // Simulate a kill after every member moved and library.json saved the new order,
        // right before the `.committed` marker was written.
        let earlierProcess = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        let earlierTx = earlierProcess.appending(
            path: DictionaryLibrary.transactionDirectoryPrefix + "interrupted",
            directoryHint: .isDirectory
        )
        let stagedNew = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let stagedAdded = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: newID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer {
            try? fileManager.removeItem(at: stagedNew.workDirectory)
            try? fileManager.removeItem(at: stagedAdded.workDirectory)
        }
        try library.setOrder([english.id, newID])
        try fileManager.createDirectory(at: earlierTx, withIntermediateDirectories: true)
        try fileManager.moveItem(at: english.folder, to: earlierTx.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: try #require(stagedNew.dictionaries.first?.folder), to: english.folder)
        try fileManager.moveItem(at: try #require(stagedAdded.dictionaries.first?.folder), to: library.folder(for: newID))

        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [
                .init(id: english.id, hadOriginal: true),
                .init(id: newID, hadOriginal: false),
            ],
            addedOrderIDs: [newID]
        )
        try JSONEncoder().encode(transaction).write(
            to: earlierTx.appending(path: DictionaryLibrary.transactionFileName)
        )

        library.removeLeftoverStaging()
        #expect(library.dictionaries().map(\.name) == ["English"])
        #expect(library.savedOrder == [english.id])
        #expect(!fileManager.fileExists(atPath: library.folder(for: newID).path))
        #expect(!fileManager.fileExists(atPath: earlierProcess.path))
    }

    @Test func aCommittedTransactionCleansUpSetAsideOriginalsAtLaunch() async throws {
        let fileManager = FileManager.default
        let original = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")[0]
        let savedOriginal = fixture.directory.appending("saved-original-english")
        try fileManager.copyItem(at: original.folder, to: savedOriginal)

        // Replace `english` with distinct contents under the same ID, then leave behind the
        // `.tx-*` committed transaction and set-aside original as if the process died before cleanup.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "english")
        let earlierRun = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        let earlierTx = earlierRun.appending(
            path: DictionaryLibrary.transactionDirectoryPrefix + "committed",
            directoryHint: .isDirectory
        )
        try fileManager.createDirectory(at: earlierTx, withIntermediateDirectories: true)
        try fileManager.moveItem(at: savedOriginal, to: earlierTx.appending(path: original.id.rawValue))
        let transaction = DictionaryLibrary.CommitTransaction(
            state: .committed,
            members: [.init(id: original.id, hadOriginal: true)],
            addedOrderIDs: []
        )
        try JSONEncoder().encode(transaction).write(
            to: earlierTx.appending(path: DictionaryLibrary.transactionFileName)
        )

        library.removeLeftoverStaging()
        #expect(library.dictionaries().map(\.id) == [original.id])
        #expect(library.dictionaries().map(\.name) == ["Thesaurus"])
        #expect(try StarDictFormat.open(folder: library.folder(for: original.id)).metadata.name == "Thesaurus")
        #expect(!fileManager.fileExists(atPath: earlierRun.path))
    }

    @Test func anUnjournaledBackupIsNotDeletedJustBecauseDestinationExists() async throws {
        let fileManager = FileManager.default
        let english = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")[0]
        let thesaurus = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus")[0]
        let earlierRun = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierRun, withIntermediateDirectories: true)
        // Ambiguous backup (destination exists without a committed journal) must be preserved.
        let ambiguousAside = earlierRun.appending(path: thesaurus.id.rawValue)
        try fileManager.copyItem(at: english.folder, to: ambiguousAside)
        // Missing destination still restores the only copy.
        try fileManager.moveItem(at: english.folder, to: earlierRun.appending(path: english.id.rawValue))

        library.removeLeftoverStaging()
        #expect(fileManager.fileExists(atPath: english.folder.path), "Missing destination must restore the only copy")
        #expect(fileManager.fileExists(atPath: ambiguousAside.path), "Backup must stay when transaction outcome is unknown")
        // Unresolved legacy backup conflict is indeterminate for readers too.
        #expect(library.dictionaries().isEmpty)
        #expect(library.savedOrder.isEmpty)

        // Once the conflict is resolved, reads succeed again — even with an empty journal-less tx dir.
        try fileManager.removeItem(at: ambiguousAside)
        let emptyTx = earlierRun.appending(path: DictionaryLibrary.transactionDirectoryPrefix + "empty", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: emptyTx, withIntermediateDirectories: true)
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
    }

    @Test func aFailedRollbackPreservesTheOriginalAcrossRetryUntilRecoverySucceeds() async throws {
        let fileManager = FileManager.default
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        let firstID = DictionaryID("pack_1")
        let installedFirst = library.folder(for: firstID)

        // Stage a replacement that will move pack_1 in, then fail on pack_2.
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus, LibraryFixture.english])],
            preferredID: DictionaryID("pack"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        try #require(staged.dictionaries.count == 2)
        // Lock a file inside the replacement folder so moving the folder succeeds, while
        // deleting it during rollback fails — leaving both the replacement and the original backup.
        let lockedFile = staged.dictionaries[0].folder.appending(path: "manifest.json")
        let movedLockedFile = installedFirst.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path)
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: movedLockedFile.path)
        }
        try fileManager.removeItem(at: staged.dictionaries[1].folder)

        #expect(throws: (any Error).self) { try library.commit(staged) }
        #expect(fileManager.fileExists(atPath: installedFirst.path), "Uncommitted replacement stayed because rollback couldn't delete it")
        let txDirectories = try fileManager.contentsOfDirectory(at: library.replacedDirectory, includingPropertiesForKeys: nil)
        let txDirectory = try #require(txDirectories.first)
        let asideFirst = txDirectory.appending(path: firstID.rawValue, directoryHint: .isDirectory)
        #expect(fileManager.fileExists(atPath: asideFirst.path), "Original backup was preserved")

        // While the replacement is still unremovable, retrying commit must abort without deleting the backup.
        let blockedRetry = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus, LibraryFixture.english])],
            preferredID: DictionaryID("pack"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        #expect(throws: (any Error).self) { try library.commit(blockedRetry) }
        #expect(fileManager.fileExists(atPath: asideFirst.path), "Retry must not destroy the preserved original")

        // Once the replacement can be removed, the next commit restores the original first before proceeding.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: movedLockedFile.path)
        let failingRetry = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus, LibraryFixture.english])],
            preferredID: DictionaryID("pack"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        try #require(failingRetry.dictionaries.count == 2)
        try fileManager.removeItem(at: failingRetry.dictionaries[0].folder)
        #expect(throws: (any Error).self) { try library.commit(failingRetry) }
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"], "Original English was restored and kept")
        try expectEmptyOrAbsent(library.replacedDirectory)
    }

    @Test func committedBackupCleanupFailureDoesNotBlockSubsequentWrites() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)

        // Lock a file in the existing copy before replacing it: moving it aside and committing the
        // replacement succeed, while deleting the stale set-aside backup fails.
        let originalManifest = english.folder.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: originalManifest.path)
        var lockedBackupManifest: URL?
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: originalManifest.path)
            if let lockedBackupManifest {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedBackupManifest.path)
            }
        }

        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "english")
        let retainedTx = try #require(try fileManager.contentsOfDirectory(at: library.replacedDirectory, includingPropertiesForKeys: nil).first)
        lockedBackupManifest = retainedTx.appending(path: english.id.rawValue).appending(path: "manifest.json")
        #expect(fileManager.fileExists(atPath: retainedTx.appending(path: DictionaryLibrary.transactionFileName).path))

        // Unrelated mutations and even another replacement for the same ID must still succeed.
        try library.setOrder([thesaurus.id, english.id])
        try library.setEnabled(false, for: thesaurus.id)
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")
        #expect(library.dictionaries().map(\.name) == ["Thesaurus", "English"])

        // Once unlocked, the next mutation finishes deleting the committed backup and cleans up Replaced.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: try #require(lockedBackupManifest).path)
        try library.setEnabled(true, for: thesaurus.id)
        try expectEmptyOrAbsent(library.replacedDirectory)
    }

    @Test func commitReconcilesPendingPurgeBeforeReusingIDWithoutDeletingUnrelatedTrash() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        try library.setOrder([english.id, thesaurus.id])
        try library.setEnabled(false, for: english.id)
        try library.trash(english.id)

        // Simulate a crash after emptyTrash() deleted Trash/english before saving library.json,
        // while `thesaurus` is later trashed and still eligible for Undo.
        let preferencesURL = library.root.appending(path: "library.json")
        let savedPrefs = try Data(contentsOf: preferencesURL)
        try Data("{corrupt".utf8).write(to: preferencesURL)
        #expect(throws: (any Error).self) { try library.emptyTrash() }
        try savedPrefs.write(to: preferencesURL)
        try library.trash(thesaurus.id)

        // Reinstalling `english` must clear its stale disabled/rank settings without purging `thesaurus`.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")
        #expect(library.dictionaries().map(\.id) == [english.id])
        #expect(library.dictionaries().first?.isEnabled == true, "Stale disabled state from purged copy must be cleared")
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: thesaurus.id.rawValue).path))
        #expect(try library.restore(thesaurus.id), "Unrelated trashed dictionary stays available for Undo")
        #expect(library.savedOrder == [thesaurus.id, english.id])
    }

    @Test func removeAndTrashRequireExactCaseMatchBeforeTouchingFolders() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let wrongCase = DictionaryID("English")

        try library.remove(wrongCase)
        #expect(fileManager.fileExists(atPath: english.folder.path), "Mismatched case must not delete lowercase folder")
        #expect(library.dictionaries().map(\.id) == [english.id])

        try library.trash(wrongCase)
        #expect(fileManager.fileExists(atPath: english.folder.path), "Mismatched case must not trash lowercase folder")
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))
    }

    @Test func removeRecordsPendingCleanupWhenPreferenceSaveFailsAndPreservesSettingsOnDeletionFailure() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        try library.setOrder([english.id, thesaurus.id])
        try library.setEnabled(false, for: english.id)

        // Lock Installed/english so deletion fails: preferences must remain intact.
        let preferencesURL = library.root.appending(path: "library.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: english.folder.path)
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: english.folder.path)
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: preferencesURL.path)
        }

        #expect(throws: (any Error).self) { try library.remove(english.id) }
        #expect(fileManager.fileExists(atPath: english.folder.path))
        #expect(library.savedOrder == [english.id, thesaurus.id])
        #expect(library.dictionaries().first { $0.id == english.id }?.isEnabled == false)
        try expectEmptyOrAbsent(library.trashDirectory)

        // Unlock the folder and lock library.json so folder deletion succeeds while saving preferences fails.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: english.folder.path)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: preferencesURL.path)
        #expect(throws: (any Error).self) { try library.remove(english.id) }
        #expect(!fileManager.fileExists(atPath: english.folder.path))
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: DictionaryLibrary.pendingPurgeFileName).path))

        // Unlock library.json: reinstalling `english` must reconcile the pending cleanup and start enabled.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: preferencesURL.path)
        let reinstalled = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")
        #expect(reinstalled.first?.isEnabled == true, "Reinstall must not inherit stale disabled state after remove")
        #expect(library.dictionaries().map(\.id) == [thesaurus.id, english.id])
        #expect(library.dictionaries().last?.isEnabled == true)
        try expectEmptyOrAbsent(library.trashDirectory)

        // Retrying remove(id) directly once library.json is writable must also clear the pending purge marker.
        try library.setEnabled(false, for: thesaurus.id)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: preferencesURL.path)
        #expect(throws: (any Error).self) { try library.remove(thesaurus.id) }
        #expect(!fileManager.fileExists(atPath: library.folder(for: thesaurus.id).path))
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: DictionaryLibrary.pendingPurgeFileName).path))

        try fileManager.setAttributes([.immutable: false], ofItemAtPath: preferencesURL.path)
        try library.remove(thesaurus.id)
        #expect(library.savedOrder == [english.id])
        try expectEmptyOrAbsent(library.trashDirectory)
        let reinstalledThesaurus = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus")
        #expect(reinstalledThesaurus.first?.isEnabled == true)
    }

    @Test func trashPreservesPreviousTrashedCopyWhenMoveFails() async throws {
        let fileManager = FileManager.default
        let id = DictionaryID("dict")
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: id.rawValue)
        try library.trash(id)
        // Reinstall distinct content while the original copy stays in Trash.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: id.rawValue)

        // Make Installed searchable but not writable so moving the installed copy out fails.
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.installedDirectory.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.installedDirectory.path) }

        #expect(throws: (any Error).self) { try library.trash(id) }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.installedDirectory.path)

        let trashedFolder = library.trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
        #expect(fileManager.fileExists(atPath: trashedFolder.path), "Previous trashed copy must be restored on failure")
        let previousTrashed = try StarDictFormat.open(folder: trashedFolder)
        #expect(previousTrashed.metadata.name == "English")
        #expect(try fileManager.contentsOfDirectory(atPath: library.trashDirectory.path) == [id.rawValue])
        #expect(library.dictionaries().map(\.name) == ["Thesaurus"])
    }

    @Test func commitRejectsUppercaseAndMismatchedStagedManifestIDs() async throws {
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: DictionaryID("english"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let first = try #require(staged.dictionaries.first)

        var uppercaseManifest = first.manifest
        uppercaseManifest.id = DictionaryID("English")
        let uppercaseStaged = StagedInstall(
            workDirectory: staged.workDirectory,
            dictionaries: [StagedDictionary(folder: first.folder, manifest: uppercaseManifest)]
        )
        #expect(throws: DictKitError.unsafeArchivePath("English")) {
            try library.commit(uppercaseStaged)
        }
        #expect(library.dictionaries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staged.workDirectory.path))

        // Even with a valid lowercase ID, commit must reject a folder whose on-disk manifest disagrees.
        let stagedMismatch = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: DictionaryID("english"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let mismatchEntry = try #require(stagedMismatch.dictionaries.first)
        var alteredManifest = mismatchEntry.manifest
        alteredManifest.id = DictionaryID("other")
        let mismatchedStaged = StagedInstall(
            workDirectory: stagedMismatch.workDirectory,
            dictionaries: [StagedDictionary(folder: mismatchEntry.folder, manifest: alteredManifest)]
        )
        #expect(throws: (any Error).self) {
            try library.commit(mismatchedStaged)
        }
        #expect(library.dictionaries().isEmpty)
        #expect(library.savedOrder.isEmpty)
    }

    @Test func interruptedTrashReplacementRecoversPreviousCopyForRestore() async throws {
        let fileManager = FileManager.default
        let id = DictionaryID("dict")
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: id.rawValue)
        try library.trash(id)
        // Reinstall distinct content while the original copy stays in Trash, then simulate a kill
        // after trash(_:) moved Trash/<id> into Trash/.replacing/.tx-*/<id> before moving Installed/<id>.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: id.rawValue)
        let replacing = library.trashDirectory.appending(path: DictionaryLibrary.trashReplacingDirectoryName, directoryHint: .isDirectory)
        let replacingTx = replacing.appending(
            path: DictionaryLibrary.transactionDirectoryPrefix + "interrupted",
            directoryHint: .isDirectory
        )
        try fileManager.createDirectory(at: replacingTx, withIntermediateDirectories: true)
        try fileManager.moveItem(
            at: library.trashDirectory.appending(path: id.rawValue),
            to: replacingTx.appending(path: id.rawValue)
        )

        // Calling restore recovers the old copy back to Trash/<id> without overwriting Installed/<id>.
        #expect(try !library.restore(id), "Installed replacement must not be overwritten while present")
        #expect(library.dictionaries().map(\.name) == ["Thesaurus"])
        let recoveredTrashed = library.trashDirectory.appending(path: id.rawValue, directoryHint: .isDirectory)
        #expect(fileManager.fileExists(atPath: recoveredTrashed.path))
        #expect(try StarDictFormat.open(folder: recoveredTrashed).metadata.name == "English")
        #expect(!fileManager.fileExists(atPath: replacing.path))

        // Removing the installed copy then lets restore bring back the recovered English copy.
        try library.remove(id)
        #expect(try library.restore(id))
        #expect(library.dictionaries().map(\.name) == ["English"])
    }

    @Test func pendingRecoveryRetainsJournalWhenInstalledCannotBeInspected() async throws {
        let fileManager = FileManager.default
        let newID = DictionaryID("added")
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: newID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: staged.workDirectory) }
        try fileManager.createDirectory(at: library.installedDirectory, withIntermediateDirectories: true)
        try fileManager.moveItem(at: try #require(staged.dictionaries.first?.folder), to: library.folder(for: newID))

        let earlierReplaced = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierReplaced, withIntermediateDirectories: true)
        let journalURL = earlierReplaced.appending(path: DictionaryLibrary.transactionFileName)
        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [.init(id: newID, hadOriginal: false)],
            addedOrderIDs: [newID]
        )
        try JSONEncoder().encode(transaction).write(to: journalURL)

        // Make Installed unsearchable so `fileExists` would return false even though `added` exists.
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: library.installedDirectory.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.installedDirectory.path) }

        library.removeLeftoverStaging()
        #expect(fileManager.fileExists(atPath: journalURL.path), "Uninspectable Installed must keep journal pending")

        // Once Installed is readable again, recovery removes the uncommitted folder and deletes the journal.
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.installedDirectory.path)
        library.removeLeftoverStaging()
        #expect(!fileManager.fileExists(atPath: library.folder(for: newID).path))
        #expect(!fileManager.fileExists(atPath: earlierReplaced.path))
    }

    @Test func commitIsBlockedWhileAnOlderProcessPendingRollbackIsUnresolved() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let addedID = DictionaryID("added")

        // Simulate an older process whose multi-dictionary rollback removed `added` but couldn't
        // remove the uncommitted replacement for `english` yet.
        let earlierReplaced = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierReplaced, withIntermediateDirectories: true)
        let stagedReplacement = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: stagedReplacement.workDirectory) }
        let replacementFolder = try #require(stagedReplacement.dictionaries.first?.folder)
        try fileManager.moveItem(at: english.folder, to: earlierReplaced.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: replacementFolder, to: english.folder)
        let lockedFile = english.folder.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
        defer { try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path) }

        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [
                .init(id: english.id, hadOriginal: true),
                .init(id: addedID, hadOriginal: false),
            ],
            addedOrderIDs: [addedID]
        )
        try JSONEncoder().encode(transaction).write(
            to: earlierReplaced.appending(path: DictionaryLibrary.transactionFileName)
        )

        // Startup recovery leaves the journal behind because `english` is locked.
        library.removeLeftoverStaging()
        #expect(fileManager.fileExists(atPath: earlierReplaced.appending(path: DictionaryLibrary.transactionFileName).path))

        // Installing `added` must fail while the older pending journal is still unresolved.
        let blockedAdded = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: addedID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        #expect(throws: (any Error).self) { try library.commit(blockedAdded) }
        #expect(!fileManager.fileExists(atPath: library.folder(for: addedID).path))
        #expect(fileManager.fileExists(atPath: earlierReplaced.appending(path: DictionaryLibrary.transactionFileName).path))

        // Once the blocker clears, committing `added` resolves the old journal first, then succeeds.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path)
        let added = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: addedID.rawValue)
        #expect(added.map(\.id) == [addedID])
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
        #expect(!fileManager.fileExists(atPath: earlierReplaced.path))
    }

    @Test func commitCleansUpStagedWorkDirectoryWhenInstalledPathIsBlocked() async throws {
        let fileManager = FileManager.default
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: DictionaryID("english"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        try fileManager.createDirectory(at: library.root, withIntermediateDirectories: true)
        try Data("blocker".utf8).write(to: library.installedDirectory)

        #expect(throws: (any Error).self) { try library.commit(staged) }
        #expect(!fileManager.fileExists(atPath: staged.workDirectory.path))
    }

    @Test func mutationsAndRecoveryDoNotOverwriteCorruptPreferences() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        try library.setEnabled(false, for: english.id)
        let preferencesURL = library.root.appending(path: "library.json")
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: preferencesURL)

        // Readers must fall back instead of reporting a disabled dictionary as enabled.
        #expect(library.dictionaries().isEmpty)
        #expect(library.savedOrder.isEmpty)

        #expect(throws: (any Error).self) { try library.setOrder([english.id]) }
        #expect(throws: (any Error).self) { try library.setEnabled(false, for: english.id) }
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: DictionaryID("thesaurus"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        #expect(throws: (any Error).self) { try library.commit(staged) }
        let installedNames = try fileManager.contentsOfDirectory(at: library.installedDirectory, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent)
        #expect(installedNames == [english.id.rawValue], "Failed commit must not leave Thesaurus in Installed")
        #expect(try Data(contentsOf: preferencesURL) == corrupt, "Corrupt library.json must not be overwritten")

        // Pending recovery must also keep its journal until library.json can be read and cleaned.
        let newID = DictionaryID("added")
        let earlierReplaced = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierReplaced, withIntermediateDirectories: true)
        let journalURL = earlierReplaced.appending(path: DictionaryLibrary.transactionFileName)
        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [.init(id: newID, hadOriginal: false)],
            addedOrderIDs: [newID]
        )
        try JSONEncoder().encode(transaction).write(to: journalURL)

        library.removeLeftoverStaging()
        #expect(fileManager.fileExists(atPath: journalURL.path), "Journal stays when preferences cannot be read")
        #expect(try Data(contentsOf: preferencesURL) == corrupt, "Launch recovery must not overwrite corrupt library.json")

        // Once library.json is readable again, recovery finishes removing the uncommitted ID.
        try Data(#"{"order":["english","added"],"disabled":[]}"#.utf8).write(to: preferencesURL)
        library.removeLeftoverStaging()
        #expect(library.savedOrder == [english.id])
        #expect(!fileManager.fileExists(atPath: earlierReplaced.path))
    }

    @Test func emptyTrashPreservesPreferencesOnDeletionFailureAndRetriesPreferenceCleanup() async throws {
        let fileManager = FileManager.default
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        try #require(installed.count == 2)
        let englishID = installed[0].id
        let thesaurusID = installed[1].id
        try library.setOrder([thesaurusID, englishID])
        try library.setEnabled(false, for: englishID)
        try library.trash(englishID)

        // Lock the trashed dictionary directory itself so deletion fails without removing its files.
        let trashedFolder = library.trashDirectory.appending(path: englishID.rawValue, directoryHint: .isDirectory)
        let preferencesURL = library.root.appending(path: "library.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: trashedFolder.path)
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: trashedFolder.path)
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: preferencesURL.path)
        }

        #expect(throws: (any Error).self) { try library.emptyTrash() }
        #expect(library.savedOrder == [thesaurusID, englishID], "Failed deletion must keep saved order")

        // Once unlocked, restoring puts back a complete, openable dictionary in its old rank and disabled state.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: trashedFolder.path)
        #expect(try library.restore(englishID))
        #expect(library.dictionaries().map(\.id) == [thesaurusID, englishID])
        #expect(library.dictionaries().last?.isEnabled == false, "Failed deletion must keep disabled state")
        let reopened = try StarDictFormat.open(folder: library.folder(for: englishID))
        #expect(reopened.metadata.name == "English")

        // Now re-trash it and make preferences unreadable so deletion succeeds while preference cleanup fails.
        try library.trash(englishID)
        let savedPrefs = try Data(contentsOf: preferencesURL)
        try Data("{corrupt".utf8).write(to: preferencesURL)

        #expect(throws: (any Error).self) { try library.emptyTrash() }
        #expect(!fileManager.fileExists(atPath: trashedFolder.path))
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: DictionaryLibrary.pendingPurgeFileName).path))

        // Once preferences are readable again, a subsequent emptyTrash finishes forgetting the ID.
        try savedPrefs.write(to: preferencesURL)
        try library.emptyTrash()
        #expect(library.savedOrder == [thesaurusID])
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))

        // Reinstalling `pack` must start `pack_1` enabled now that the purge cleared its disabled flag.
        let reinstalled = try await fixture.install(
            try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]),
            id: "pack"
        )
        #expect(reinstalled.first(where: { $0.id == englishID })?.isEnabled == true)
        #expect(library.dictionaries().first(where: { $0.id == englishID })?.isEnabled == true)
    }

    @Test func restoreRefusesDictionaryPartiallyDeletedByFailedPurge() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let resDir = english.folder.appending(path: "res", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: resDir, withIntermediateDirectories: true)
        try Data("img".utf8).write(to: resDir.appending(path: "pic.png"))
        try Data("locked".utf8).write(to: resDir.appending(path: "locked.png"))
        try library.trash(english.id)

        // Lock a single resource file inside Trash/english so emptyTrash() moves Trash/english out
        // atomically before deleting, then fails mid-delete after removing other resource files.
        let trashedFolder = library.trashDirectory.appending(path: english.id.rawValue, directoryHint: .isDirectory)
        let lockedResource = trashedFolder.appending(path: "res/locked.png")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedResource.path)
        var movedLockedResource: URL?
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedResource.path)
            if let movedLockedResource {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: movedLockedResource.path)
            }
        }

        #expect(throws: (any Error).self) { try library.emptyTrash() }
        #expect(!fileManager.fileExists(atPath: trashedFolder.path), "emptyTrash must move Trash/<id> out before deleting files")
        #expect(try !library.restore(english.id), "Partially purged dictionary must never be restorable")
        #expect(!fileManager.fileExists(atPath: library.folder(for: english.id).path))
        #expect(library.dictionaries().isEmpty)
        #expect(library.savedOrder.isEmpty)

        let disposingDir = library.trashDirectory.appending(path: DictionaryLibrary.trashDisposingDirectoryName, directoryHint: .isDirectory)
        let disposedEntry = try #require(
            try fileManager.contentsOfDirectory(at: disposingDir, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(DictionaryLibrary.purgeDisposingPrefix) }
        )
        movedLockedResource = disposedEntry.appending(path: "res/locked.png")

        // Retrying emptyTrash() keeps reporting failure until the locked file can be deleted.
        #expect(throws: (any Error).self) { try library.emptyTrash() }
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: try #require(movedLockedResource).path)
        try library.emptyTrash()
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))

        // A directly damaged folder under Trash/<id> (missing its .ifo) is also refused by restore.
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        try library.trash(thesaurus.id)
        let damagedFolder = library.trashDirectory.appending(path: thesaurus.id.rawValue, directoryHint: .isDirectory)
        let formatFile = try #require(
            try fileManager.contentsOfDirectory(at: damagedFolder, includingPropertiesForKeys: nil)
                .first { $0.pathExtension.lowercased() == "ifo" }
        )
        try fileManager.removeItem(at: formatFile)
        #expect(try !library.restore(thesaurus.id), "Damaged trashed folder must not be reinstated")
        #expect(!fileManager.fileExists(atPath: library.folder(for: thesaurus.id).path))
        #expect(library.dictionaries().isEmpty)
    }

    @Test func restoreAndMutationsAreBlockedWhilePendingRollbackIsUnresolved() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let added = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "added").first)
        try library.trash(added.id)

        // Leave an unresolved pending journal whose rollback couldn't remove `english`'s replacement.
        let earlierReplaced = library.root.appending(path: "Replaced/earlier-run", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: earlierReplaced, withIntermediateDirectories: true)
        let stagedReplacement = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: stagedReplacement.workDirectory) }
        try fileManager.moveItem(at: english.folder, to: earlierReplaced.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: try #require(stagedReplacement.dictionaries.first?.folder), to: english.folder)
        let lockedFile = english.folder.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
        defer { try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path) }

        let transaction = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [
                .init(id: english.id, hadOriginal: true),
                .init(id: added.id, hadOriginal: false),
            ],
            addedOrderIDs: []
        )
        try JSONEncoder().encode(transaction).write(
            to: earlierReplaced.appending(path: DictionaryLibrary.transactionFileName)
        )

        #expect(throws: (any Error).self) { _ = try library.restore(added.id) }
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: added.id.rawValue).path))
        #expect(!fileManager.fileExists(atPath: library.folder(for: added.id).path))
        #expect(throws: (any Error).self) { try library.setOrder([english.id]) }

        // Once the blocker clears, restore resolves the pending journal first, then restores `added`.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path)
        #expect(try library.restore(added.id))
        #expect(library.dictionaries().map(\.name) == ["English", "Thesaurus"])
        #expect(library.savedOrder == [english.id, added.id])
        #expect(!fileManager.fileExists(atPath: earlierReplaced.path))
    }

    @Test func emptyTrashAbortsWhenPendingPurgeMarkerIsCorrupt() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        try library.trash(english.id)
        try Data("{corrupt".utf8).write(to: library.trashDirectory.appending(path: DictionaryLibrary.pendingPurgeFileName))

        #expect(throws: (any Error).self) { try library.emptyTrash() }
        #expect(fileManager.fileExists(atPath: library.trashDirectory.appending(path: english.id.rawValue).path), "Corrupt marker must stop deletion")
    }

    @Test func emptyTrashPreservesSettingsWhenReinstalledManifestIsUnreadable() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        try #require(installed.count == 2)
        let englishID = installed[0].id
        let thesaurusID = installed[1].id
        try library.setOrder([thesaurusID, englishID])
        try library.setEnabled(false, for: englishID)
        try library.trash(englishID)

        // Reinstall `pack` (so `pack_1` exists in both Installed and Trash) and corrupt its installed manifest temporarily.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        let manifestURL = library.folder(for: englishID).appending(path: "manifest.json")
        let validManifest = try Data(contentsOf: manifestURL)
        try Data("{unreadable".utf8).write(to: manifestURL)

        try library.emptyTrash()
        #expect(!FileManager.default.fileExists(atPath: library.trashDirectory.appending(path: englishID.rawValue).path))
        try validManifest.write(to: manifestURL)
        #expect(library.savedOrder == [thesaurusID, englishID], "Reinstalled folder must keep its order even when manifest was unreadable")
        #expect(library.dictionaries().last?.isEnabled == false, "Reinstalled folder must keep its disabled state")
    }

    @Test func anOriginalLeftAsideByAFailedRollbackIsPutBackFirst() async throws {
        let fileManager = FileManager.default
        let english = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")[0]
        let resDir = english.folder.appending(path: "res", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: resDir, withIntermediateDirectories: true)
        try Data("img".utf8).write(to: resDir.appending(path: "pic.png"))
        // A rollback in this process couldn't move it back.
        try fileManager.createDirectory(at: library.replacedDirectory, withIntermediateDirectories: true)
        let backupFolder = library.replacedDirectory.appending(path: english.id.rawValue)
        try fileManager.moveItem(at: english.folder, to: backupFolder)

        // Readers must still see the journal-less backup and its resources before a write runs recovery.
        #expect(library.dictionaries().map(\.name) == ["English"])
        #expect(library.resourceURL(for: english.id, path: "pic.png")?.lastPathComponent == "pic.png")

        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        try fileManager.removeItem(at: staged.dictionaries[0].folder)
        #expect(throws: (any Error).self) { try library.commit(staged) }
        #expect(!fileManager.fileExists(atPath: backupFolder.path), "Recovery must move the backup back into Installed")
        #expect(try StarDictFormat.open(folder: english.folder).metadata.name == "English")
        #expect(library.dictionaries().map(\.name) == ["English"], "Back in place, and still there when the new install fails")
    }

    @Test func unsafeIDsAreRefused() async throws {
        #expect(!DictionaryID(".hidden").isFolderSafe)
        #expect(!DictionaryID("..").isFolderSafe)
        #expect(!DictionaryID("a/b").isFolderSafe)
        #expect(DictionaryID("wikt-en_1.2").isFolderSafe)
        #expect(DictionaryID(String(repeating: "a", count: DictionaryID.maxFolderLength)).isFolderSafe)
        #expect(!DictionaryID(String(repeating: "a", count: DictionaryID.maxFolderLength + 1)).isFolderSafe)
        #expect(DictionaryID(String(repeating: "a", count: DictionaryID.maxInstallableLength)).isInstallable)
        #expect(!DictionaryID(String(repeating: "a", count: DictionaryID.maxInstallableLength + 1)).isInstallable)

        let archive = try fixture.makeArchive([LibraryFixture.thesaurus])
        await #expect(throws: DictKitError.unsafeArchivePath("../escaped")) {
            _ = try await fixture.install(archive, id: "../escaped")
        }
        #expect(!FileManager.default.fileExists(atPath: library.root.deletingLastPathComponent().appending(path: "escaped").path))

        // `_` is kept for the members of multi-dictionary archives, IDs are lowercase, and lengths fit in a folder name.
        let tooLongID = String(repeating: "a", count: DictionaryID.maxInstallableLength + 1)
        for id in ["pack_1", "English", tooLongID] {
            await #expect(throws: DictKitError.unsafeArchivePath(id)) {
                _ = try await fixture.install(archive, id: id)
            }
        }
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test func duplicateOrderEntriesDoNotCrash() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let id = installed[0].id
        try library.setOrder([id, id])
        #expect(library.savedOrder == [id])
        #expect(library.dictionaries().map(\.id) == [id])

        // A library.json written some other way.
        try Data(#"{"order": ["\#(id)", "\#(id)"], "disabled": []}"#.utf8).write(to: library.root.appending(path: "library.json"))
        #expect(library.dictionaries().map(\.id) == [id])
    }

    @Test func clearingLeftoversKeepsThisProcessesInstalls() async throws {
        let fileManager = FileManager.default
        let archive = try fixture.makeArchive([LibraryFixture.english])
        let installer = DictionaryInstaller(library: library)
        let active = try await installer.stage(.init(sources: [archive]))

        var abandoned: StagedInstall? = try await installer.stage(.init(sources: [archive]))
        let abandonedWork = try #require(abandoned).workDirectory
        abandoned = nil

        let leftover = library.stagingDirectory.deletingLastPathComponent().appending(path: "killed-process")
        try fileManager.createDirectory(at: leftover, withIntermediateDirectories: true)

        withExtendedLifetime(active) {
            library.removeLeftoverStaging()
            #expect(fileManager.fileExists(atPath: active.workDirectory.path), "Active leased install in this process must stay")
            #expect(!fileManager.fileExists(atPath: abandonedWork.path), "Abandoned install in this process must be reclaimed")
            #expect(!fileManager.fileExists(atPath: leftover.path), "Leftover from killed process must be removed")
            #expect(throws: Never.self) {
                _ = try library.commit(active)
            }
        }
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledInstallsStopAndCleanUp() async throws {
        let archive = try fixture.makeArchive([LibraryFixture.english])
        let installer = DictionaryInstaller(library: library)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await installer.stage(.init(sources: [archive]))
        }
        await #expect(throws: DictKitError.cancelled) { _ = try await task.value }
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledInstallAfterWritingFilesReclaimsStagingWorkDirectory() async throws {
        let archive = try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus])
        let installer = DictionaryInstaller(library: library)
        let stagingDirectory = library.stagingDirectory
        let sawStagedWork = OSAllocatedUnfairLock(initialState: false)
        let task = Task {
            try await installer.stage(.init(sources: [archive])) { phase in
                if case .indexing = phase {
                    let workDirs = (try? FileManager.default.contentsOfDirectory(
                        at: stagingDirectory,
                        includingPropertiesForKeys: nil
                    )) ?? []
                    let hasStagedFile = workDirs.contains { work in
                        let stagedDir = work.appending(path: "dictionary-0", directoryHint: .isDirectory)
                        let files = (try? FileManager.default.contentsOfDirectory(at: stagedDir, includingPropertiesForKeys: nil)) ?? []
                        return !files.isEmpty
                    }
                    if hasStagedFile {
                        sawStagedWork.withLock { $0 = true }
                    }
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: DictKitError.cancelled) { _ = try await task.value }
        #expect(sawStagedWork.withLock { $0 }, "Cancellation must occur after staging has written files")
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test(.timeLimit(.minutes(1))) func extractionStopsWhenCancelled() async throws {
        let archive = try fixture.makeArchive([LibraryFixture.english])
        let output = fixture.directory.appending("extracted")
        let loose = fixture.directory.appending("loose")
        let scratch = fixture.directory.appending("scratch")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try ArchiveExtractor.extract(archive, into: output, looseFiles: loose, scratch: scratch)
        }
        await #expect(throws: DictKitError.cancelled) { try await task.value }
    }

    @Test func looseFilesPickedSeparatelyInstallAsOneDictionary() async throws {
        let folder = fixture.directory.appending("loose-source")
        var writer = StarDictWriter(name: "Loose", text: [("one", "1"), ("two", "2")])
        writer.dictzipChunkLength = 64
        writer.gzipIndex = true
        try writer.write(to: folder, baseName: "loose")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 3)

        let staged = try await DictionaryInstaller(library: library).stage(.init(sources: files))
        let installed = try library.commit(staged)
        #expect(installed.map(\.name) == ["Loose"])
        #expect(installed.first?.manifest.entryCount == 2)
    }

    @Test func archivesWithoutDictionariesFail() async throws {
        let archive = fixture.directory.appending("empty.tar")
        try StarDictWriter.tar([(path: "readme.txt", data: Data("hi".utf8))]).write(to: archive)
        await #expect(throws: DictKitError.noDictionariesFound) {
            _ = try await DictionaryInstaller(library: library).stage(.init(sources: [archive]))
        }
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test func resourceURLsStayInsideTheDictionary() throws {
        let id = DictionaryID("dict")
        let resources = library.folder(for: id).appending(path: "res")
        try FileManager.default.createDirectory(at: resources.appending(path: "img"), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: resources.appending(path: "img/a.png"))

        #expect(library.resourceURL(for: id, path: "img/a.png")?.lastPathComponent == "a.png")
        // As the `ndres://dict/img/a.png` scheme handler passes it.
        #expect(library.resourceURL(for: id, path: "/img/a.png")?.lastPathComponent == "a.png")
        #expect(library.resourceURL(for: id, path: "../manifest.json") == nil)
        #expect(library.resourceURL(for: id, path: "/\u{0301}/../manifest.json") == nil)
        #expect(library.resourceURL(for: id, path: "..\u{002F}\u{0301}/manifest.json") == nil)
        if let combiningDot = library.resourceURL(for: id, path: "/\u{0301}../manifest.json") {
            let resPrefix = library.folder(for: id).resolvingSymlinksInPath().appending(path: "res").path + "/"
            #expect(combiningDot.resolvingSymlinksInPath().path.utf8.starts(with: resPrefix.utf8))
        }
        #expect(library.resourceURL(for: DictionaryID(".."), path: "a.png") == nil)
    }

    @Test func ignoresManifestsWhoseIDDoesNotMatchFolderName() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english")[0]
        var tampered = installed.manifest
        tampered.id = DictionaryID("other")
        try JSONEncoder.manifest.encode(tampered).write(to: installed.folder.appending(path: "manifest.json"))
        #expect(library.dictionaries().isEmpty)
    }

    @Test func resourceURLsDoNotFollowLinksOutOfTheDictionary() throws {
        let fileManager = FileManager.default
        let id = DictionaryID("dict")
        let resources = library.folder(for: id).appending(path: "res")
        let outside = fixture.directory.appending("outside")
        for folder in [resources.appending(path: "img"), outside] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("png".utf8).write(to: resources.appending(path: "img/a.png"))
        try Data("secret".utf8).write(to: outside.appending(path: "secret"))
        // As an imported folder could bring it.
        try fileManager.createSymbolicLink(at: resources.appending(path: "escape"), withDestinationURL: outside)

        #expect(library.resourceURL(for: id, path: "img/a.png") != nil)
        #expect(library.resourceURL(for: id, path: "escape/secret") == nil)

        // `res` itself a link.
        try fileManager.removeItem(at: resources)
        try fileManager.createSymbolicLink(at: resources, withDestinationURL: outside)
        #expect(library.resourceURL(for: id, path: "secret") == nil)
    }

    @Test func stageEnforcesSharedByteAndEntryBudgetAcrossMultipleArchives() async throws {
        let fileManager = FileManager.default
        let payload = Data(repeating: 65, count: 4096)

        func writeDictionaryFolder(name: String, contents: LibraryFixture.Contents) throws -> URL {
            let folder = fixture.directory.appending("budget-src-\(name)")
            var writer = StarDictWriter(name: contents.name, text: contents.entries)
            writer.synonyms = contents.synonyms
            try writer.write(to: folder, baseName: name)
            try payload.write(to: folder.appending(path: "padding.bin"))
            return folder
        }

        // Build two valid zip archives that each fit within a 6 KiB budget, but exceed it together.
        func makeZip(name: String, contents: LibraryFixture.Contents) throws -> URL {
            let folder = try writeDictionaryFolder(name: "zip-\(name)", contents: contents)
            let files = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let archiveURL = fixture.directory.appending("\(name).zip")
            let archive = try Archive(url: archiveURL, accessMode: .create)
            for file in files {
                let data = try Data(contentsOf: file)
                try archive.addEntry(
                    with: "\(name)/\(file.lastPathComponent)",
                    type: .file,
                    uncompressedSize: Int64(data.count),
                    compressionMethod: .deflate
                ) { pos, size in
                    data.subdata(in: Int(pos) ..< Int(pos) + size)
                }
            }
            return archiveURL
        }

        let zip1 = try makeZip(name: "one", contents: LibraryFixture.english)
        let zip2 = try makeZip(name: "two", contents: LibraryFixture.thesaurus)

        // Each zip alone fits inside both the 6 KiB byte budget and the 7-entry limit.
        for zip in [zip1, zip2] {
            for budget in [ExtractionBudget(bytes: 6 * 1024, entries: 100), ExtractionBudget(bytes: 1024 * 1024, entries: 7)] {
                let single = try await DictionaryInstaller(library: library).stage(
                    DictionaryInstaller.Request(sources: [zip], languages: DictionaryLanguages(from: "en", to: "en")),
                    budget: budget
                )
                try? fileManager.removeItem(at: single.workDirectory)
            }
        }

        await #expect(throws: DictKitError.archiveTooLarge) {
            _ = try await DictionaryInstaller(library: library).stage(
                DictionaryInstaller.Request(sources: [zip1, zip2], languages: DictionaryLanguages(from: "en", to: "en")),
                budget: ExtractionBudget(bytes: 6 * 1024, entries: 100)
            )
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // Entry budget is also shared across archives (zip1 has 5 files, zip2 has 4 -> 9 total > 7).
        await #expect(throws: DictKitError.archiveTooLarge) {
            _ = try await DictionaryInstaller(library: library).stage(
                DictionaryInstaller.Request(sources: [zip1, zip2], languages: DictionaryLanguages(from: "en", to: "en")),
                budget: ExtractionBudget(bytes: 1024 * 1024, entries: 7)
            )
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // A single .tar.gz whose decompressed tar fits within the budget succeeds (not double-counted),
        // while two such .tar.gz archives together exceed the shared budget.
        let tar1Bytes = try StarDictWriter.tarFolder(
            try writeDictionaryFolder(name: "tar-a", contents: LibraryFixture.english),
            prefix: "a"
        )
        let tar2Bytes = try StarDictWriter.tarFolder(
            try writeDictionaryFolder(name: "tar-b", contents: LibraryFixture.thesaurus),
            prefix: "b"
        )
        let tarGz1 = fixture.directory.appending("a.tar.gz")
        let tarGz2 = fixture.directory.appending("b.tar.gz")
        try StarDictWriter.gzip(tar1Bytes).write(to: tarGz1)
        try StarDictWriter.gzip(tar2Bytes).write(to: tarGz2)

        let tightTarBudget = UInt64(tar1Bytes.count + 512)
        let stagedTar = try await DictionaryInstaller(library: library).stage(
            DictionaryInstaller.Request(sources: [tarGz1], languages: DictionaryLanguages(from: "en", to: "en")),
            budget: ExtractionBudget(bytes: tightTarBudget, entries: 100)
        )
        try? fileManager.removeItem(at: stagedTar.workDirectory)

        await #expect(throws: DictKitError.archiveTooLarge) {
            _ = try await DictionaryInstaller(library: library).stage(
                DictionaryInstaller.Request(sources: [tarGz1, tarGz2], languages: DictionaryLanguages(from: "en", to: "en")),
                budget: ExtractionBudget(bytes: tightTarBudget, entries: 100)
            )
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // XZ decompression also shares the same remaining budget: succeeds when enough budget remains,
        // and fails once the first archive leaves too little allowance for the XZ stream.
        let tarXz2 = fixture.directory.appending("b.tar.xz")
        try ((tar2Bytes as NSData).compressed(using: .lzma) as Data).write(to: tarXz2)
        let generousTarBudget = UInt64(tar1Bytes.count + tar2Bytes.count + 1024)
        let stagedBoth = try await DictionaryInstaller(library: library).stage(
            DictionaryInstaller.Request(sources: [tarGz1, tarXz2], languages: DictionaryLanguages(from: "en", to: "en")),
            budget: ExtractionBudget(bytes: generousTarBudget, entries: 100)
        )
        #expect(stagedBoth.dictionaries.count == 2)
        try? fileManager.removeItem(at: stagedBoth.workDirectory)

        await #expect(throws: DictKitError.archiveTooLarge) {
            _ = try await DictionaryInstaller(library: library).stage(
                DictionaryInstaller.Request(sources: [tarGz1, tarXz2], languages: DictionaryLanguages(from: "en", to: "en")),
                budget: ExtractionBudget(bytes: tightTarBudget, entries: 100)
            )
        }
        try expectEmptyOrAbsent(library.stagingDirectory)
    }

    @Test func unreadableJournalLeavesBackupsUntouchedEvenWhenInstalledIsAbsent() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)

        // Lock a child file in the original copy so replacing it commits cleanly while deferring
        // backup deletion in Replaced/.
        let originalManifest = english.folder.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: originalManifest.path)
        var lockedBackupManifest: URL?
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: originalManifest.path)
            if let lockedBackupManifest {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedBackupManifest.path)
            }
        }

        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "english")
        let retainedTx = try #require(try fileManager.contentsOfDirectory(at: library.replacedDirectory, includingPropertiesForKeys: nil).first)
        let backupFolder = retainedTx.appending(path: english.id.rawValue, directoryHint: .isDirectory)
        lockedBackupManifest = backupFolder.appending(path: "manifest.json")
        let journalURL = retainedTx.appending(path: DictionaryLibrary.transactionFileName)
        let savedJournal = try Data(contentsOf: journalURL)

        // User trashes the committed replacement so Installed/english is now legitimately absent.
        try library.trash(english.id)
        #expect(!fileManager.fileExists(atPath: english.folder.path))

        // Corrupt the journal: recovery must NOT infer rollback from the empty Installed path.
        try Data("{corrupt".utf8).write(to: journalURL)
        #expect(throws: (any Error).self) { try library.setOrder([]) }
        #expect(!fileManager.fileExists(atPath: english.folder.path), "Obsolete backup must not be restored on unreadable journal")
        #expect(fileManager.fileExists(atPath: backupFolder.path), "Backup must stay untouched until journal is readable")
        #expect(fileManager.fileExists(atPath: journalURL.path))

        // Once the journal is readable again and the backup is unlocked, committed cleanup removes it cleanly.
        try savedJournal.write(to: journalURL)
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: try #require(lockedBackupManifest).path)
        try library.setOrder([])
        #expect(!fileManager.fileExists(atPath: english.folder.path))
        try expectEmptyOrAbsent(library.replacedDirectory)
    }

    @Test func removeMovesOutOfInstalledBeforeDeletingSoPartialDeletionCannotLeaveBrokenDictionary() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)

        // Lock a child file inside Installed/english: moving the intact folder out of Installed
        // succeeds, while recursive deletion inside Trash/.disposing/ fails.
        let lockedManifest = english.folder.appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedManifest.path)
        var disposedManifest: URL?
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedManifest.path)
            if let disposedManifest {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: disposedManifest.path)
            }
        }

        #expect(throws: (any Error).self) { try library.remove(english.id) }
        #expect(!fileManager.fileExists(atPath: english.folder.path), "Removed folder must not remain in Installed")
        #expect(library.dictionaries().map(\.id) == [thesaurus.id], "Damaged folder must not be listed as installed")
        #expect(library.savedOrder == [thesaurus.id])

        let disposingForID = library.trashDirectory
            .appending(path: DictionaryLibrary.trashDisposingDirectoryName, directoryHint: .isDirectory)
            .appending(path: english.id.rawValue, directoryHint: .isDirectory)
        let disposedEntry = try #require(try fileManager.contentsOfDirectory(at: disposingForID, includingPropertiesForKeys: nil).first)
        disposedManifest = disposedEntry.appending(path: "manifest.json")
        #expect(fileManager.fileExists(atPath: try #require(disposedManifest).path))

        // Retrying remove(english.id) while the disposed files remain locked still surfaces the error,
        // while unrelated operations stay unblocked.
        #expect(throws: (any Error).self) { try library.remove(english.id) }
        try library.setEnabled(false, for: thesaurus.id)
        #expect(library.dictionaries().first?.isEnabled == false)

        // Once unlocked, retrying remove(english.id) finishes deleting Trash/.disposing/ completely.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: try #require(disposedManifest).path)
        try library.remove(english.id)
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))
    }

    @Test func obsoleteTrashBackupCleanupDefersWithoutBlockingOrResurrectingOldCopy() async throws {
        let fileManager = FileManager.default
        let id = DictionaryID("dict")
        let other = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "other").first)
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: id.rawValue)
        try library.trash(id)
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: id.rawValue)

        // Lock a child file inside the old Trash/dict copy so moving it to Trash/.disposing/
        // succeeds while deleting it fails.
        let oldTrashedManifest = library.trashDirectory.appending(path: id.rawValue).appending(path: "manifest.json")
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: oldTrashedManifest.path)
        var disposedManifest: URL?
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: oldTrashedManifest.path)
            if let disposedManifest {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: disposedManifest.path)
            }
        }

        // Replacing Trash/dict succeeds and defers deletion of the obsolete copy in Trash/.disposing/.
        try library.trash(id)
        let disposingDir = library.trashDirectory.appending(path: DictionaryLibrary.trashDisposingDirectoryName, directoryHint: .isDirectory)
        let disposedEntry = try #require(try fileManager.contentsOfDirectory(at: disposingDir, includingPropertiesForKeys: nil).first)
        disposedManifest = disposedEntry.appending(path: "manifest.json")

        // Unrelated restore and commit operations are not blocked by the undeletable obsolete backup.
        try library.trash(other.id)
        #expect(try library.restore(other.id))
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "extra")

        // Restoring `dict` brings back the newer copy (`Thesaurus`), and once `Trash/dict` is gone
        // subsequent recovery must never resurrect the obsolete `English` copy into `Trash/dict`.
        #expect(try library.restore(id))
        #expect(library.dictionaries().first { $0.id == id }?.name == "Thesaurus")
        try library.trash(other.id)
        #expect(try library.restore(other.id))
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.appending(path: id.rawValue).path))
        try library.emptyTrash()
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.appending(path: id.rawValue).path))

        // Unlocking lets the next cleanup remove Trash/.disposing/ and Trash/.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: try #require(disposedManifest).path)
        try library.emptyTrash()
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))
    }

    @Test func confirmedTrashReplacementMarkerPreventsResurrectionWhenBackupDirectoryCannotMove() async throws {
        let fileManager = FileManager.default
        let id = DictionaryID("dict")
        let other = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "other").first)
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: id.rawValue)
        try library.trash(id)
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: id.rawValue)

        // Simulate a kill after moving the new copy into Trash/dict while the old copy sits in
        // Trash/.replacing/.tx-test/dict and its directory itself is immutable (cannot move or delete).
        let replacingTx = library.trashDirectory
            .appending(path: DictionaryLibrary.trashReplacingDirectoryName, directoryHint: .isDirectory)
            .appending(path: DictionaryLibrary.transactionDirectoryPrefix + "test", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: replacingTx, withIntermediateDirectories: true)
        let lockedBackupDir = replacingTx.appending(path: id.rawValue, directoryHint: .isDirectory)
        try fileManager.moveItem(at: library.trashDirectory.appending(path: id.rawValue), to: lockedBackupDir)
        try fileManager.moveItem(at: library.folder(for: id), to: library.trashDirectory.appending(path: id.rawValue))
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: lockedBackupDir.path)
        defer { try? fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedBackupDir.path) }

        // Recovery records `.confirmed` and allows unrelated restore/commit AND restoring `dict` (`Thesaurus`).
        try library.trash(other.id)
        #expect(fileManager.fileExists(atPath: replacingTx.appending(path: DictionaryLibrary.trashConfirmedMarkerName).path))
        #expect(try library.restore(other.id))
        #expect(try library.restore(id))
        #expect(library.dictionaries().first { $0.id == id }?.name == "Thesaurus")

        // Even though Trash/dict is now absent, later recovery must never resurrect the old English copy.
        try library.trash(other.id)
        #expect(try library.restore(other.id))
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.appending(path: id.rawValue).path))
        try library.emptyTrash()
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.appending(path: id.rawValue).path))

        // Unlocking cleans up the confirmed transaction directory cleanly.
        try fileManager.setAttributes([.immutable: false], ofItemAtPath: lockedBackupDir.path)
        try library.emptyTrash()
        #expect(!fileManager.fileExists(atPath: library.trashDirectory.path))
    }

    @Test func dictionariesAndSavedOrderHideUncommittedPendingCommitBatches() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let untouched = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "untouched").first)
        let addedID = DictionaryID("added")

        // Simulate a mid-commit state: `english` replaced (original set aside) and `added` moved in,
        // `library.json` already updated with `added`, but `.transaction.json` is still `.pending`.
        let stagedReplacement = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let stagedAdded = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: addedID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer {
            try? fileManager.removeItem(at: stagedReplacement.workDirectory)
            try? fileManager.removeItem(at: stagedAdded.workDirectory)
        }

        let originalResource = english.folder.appending(path: "res/img/a.png")
        try fileManager.createDirectory(at: originalResource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original-png".utf8).write(to: originalResource)
        let stagedReplacementFolder = try #require(stagedReplacement.dictionaries.first?.folder)
        let replacementResource = stagedReplacementFolder.appending(path: "res/img/a.png")
        try fileManager.createDirectory(at: replacementResource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("replacement-png".utf8).write(to: replacementResource)

        try library.setOrder([english.id, untouched.id, addedID])
        let txDir = library.root
            .appending(path: "Replaced/other-process", directoryHint: .isDirectory)
            .appending(path: DictionaryLibrary.transactionDirectoryPrefix + "inflight", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: txDir, withIntermediateDirectories: true)
        try fileManager.moveItem(at: english.folder, to: txDir.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: stagedReplacementFolder, to: english.folder)
        try fileManager.moveItem(at: try #require(stagedAdded.dictionaries.first?.folder), to: library.folder(for: addedID))

        let journalURL = txDir.appending(path: DictionaryLibrary.transactionFileName)
        let pending = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [
                .init(id: english.id, hadOriginal: true),
                .init(id: addedID, hadOriginal: false),
            ],
            addedOrderIDs: [addedID]
        )
        try JSONEncoder().encode(pending).write(to: journalURL)

        // Readers must keep the original `English` visible (never exposing the staged replacement
        // `Thesaurus` or the uncommitted `added`), while untouched committed dictionaries stay visible.
        let pendingDictionaries = library.dictionaries()
        #expect(pendingDictionaries.map(\.id) == [english.id, untouched.id])
        #expect(pendingDictionaries.first { $0.id == english.id }?.name == "English")
        #expect(pendingDictionaries.first { $0.id == english.id }?.folder.resolvingSymlinksInPath()
            == txDir.appending(path: english.id.rawValue, directoryHint: .isDirectory).resolvingSymlinksInPath())
        #expect(library.savedOrder == [english.id, untouched.id])
        #expect(library.resourceURL(for: addedID, path: "img/a.png") == nil)
        #expect(library.resourceURL(for: DictionaryID("Added"), path: "img/a.png") == nil)
        #expect(library.resourceURL(for: DictionaryID("English"), path: "img/a.png") == nil)
        let pendingResourceURL = try #require(library.resourceURL(for: english.id, path: "img/a.png"))
        #expect(try Data(contentsOf: pendingResourceURL) == Data("original-png".utf8))

        // Flipping the journal to `.committed` makes the entire batch visible in one atomic step.
        let committed = DictionaryLibrary.CommitTransaction(
            state: .committed,
            members: pending.members,
            addedOrderIDs: pending.addedOrderIDs
        )
        try JSONEncoder().encode(committed).write(to: journalURL, options: .atomic)
        #expect(library.dictionaries().map(\.id) == [english.id, untouched.id, addedID])
        #expect(library.dictionaries().first { $0.id == english.id }?.name == "Thesaurus")
        #expect(library.savedOrder == [english.id, untouched.id, addedID])
        let committedResourceURL = try #require(library.resourceURL(for: english.id, path: "img/a.png"))
        #expect(try Data(contentsOf: committedResourceURL) == Data("replacement-png".utf8))
        #expect(library.resourceURL(for: DictionaryID("English"), path: "img/a.png") == nil)
    }

    @Test func displayNameOverrideStillInfersLanguagesFromSourceName() async throws {
        let archive = try fixture.makeArchive([
            ("Oromo-English (om-en)", [("mana", "house"), ("bishaan", "water")], []),
        ])
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [archive],
            preferredID: DictionaryID("custom"),
            displayName: "My Dictionary"
        ))
        let installed = try library.commit(staged)
        let dictionary = try #require(installed.first)
        #expect(dictionary.name == "My Dictionary")
        #expect(dictionary.manifest.languages == DictionaryLanguages(from: "om", to: "en"))
    }

    @Test(.timeLimit(.minutes(1)))
    func readersWaitForActiveCommitLockSoPartialBatchIsNeverObserved() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        // Verify LibraryFixture.makeArchive uses fresh build folders (Thesaurus after English has no stale synonyms).
        let stagedPair = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus, LibraryFixture.english])],
            preferredID: DictionaryID("batch"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: stagedPair.workDirectory) }
        try #require(stagedPair.dictionaries.count == 2)
        #expect(stagedPair.dictionaries[0].manifest.synonymCount == 0)

        let lockPath = library.root.appending(path: DictionaryLibrary.lockFileName).path

        // Part 1 (deterministic, zero-sleep): verify both `dictionaries()` and `savedOrder` hold
        // LOCK_SH on `.library.lock` while executing their protected filesystem reads and release it on return.
        func assertHoldsSharedLockDuringRead(_ read: @escaping @Sendable (DictionaryLibrary) -> Void) async throws {
            let (enteredStream, enteredCont) = AsyncStream<Void>.makeStream()
            let releaseGate = DispatchSemaphore(value: 0)
            var probeLibrary = library
            probeLibrary.onReadingPreferences = {
                enteredCont.yield()
                releaseGate.wait()
            }
            let immutableProbe = probeLibrary
            let readerTask = Task<Void, Never> {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async {
                        read(immutableProbe)
                        continuation.resume()
                    }
                }
            }
            var released = false
            defer { if !released { releaseGate.signal() } }
            var entered = enteredStream.makeAsyncIterator()
            _ = await entered.next()
            enteredCont.finish()

            let probeFD = open(lockPath, O_RDWR | O_CLOEXEC)
            try #require(probeFD >= 0)
            defer { close(probeFD) }
            // Non-blocking LOCK_EX must fail with EWOULDBLOCK because the reader holds LOCK_SH.
            let tryLockResult = flock(probeFD, LOCK_EX | LOCK_NB)
            let tryLockErrno = errno
            #expect(tryLockResult == -1 && tryLockErrno == EWOULDBLOCK, "Reader must hold LOCK_SH on .library.lock")
            if tryLockResult == 0 { _ = flock(probeFD, LOCK_UN) }

            // Separate non-blocking LOCK_SH must succeed while the reader is paused, proving the
            // reader holds a shared lock rather than an exclusive lock.
            let sharedProbeFD = open(lockPath, O_RDONLY | O_CLOEXEC)
            try #require(sharedProbeFD >= 0)
            defer { close(sharedProbeFD) }
            let sharedResult = flock(sharedProbeFD, LOCK_SH | LOCK_NB)
            #expect(sharedResult == 0, "Concurrent readers must share LOCK_SH on .library.lock")
            if sharedResult == 0 { _ = flock(sharedProbeFD, LOCK_UN) }

            releaseGate.signal()
            released = true
            await readerTask.value

            // Once the reader returns, LOCK_EX must succeed immediately.
            #expect(flock(probeFD, LOCK_EX | LOCK_NB) == 0, "Reader must release LOCK_SH on return")
            _ = flock(probeFD, LOCK_UN)
        }

        try await assertHoldsSharedLockDuringRead { _ = $0.dictionaries() }
        try await assertHoldsSharedLockDuringRead { _ = $0.savedOrder }

        // Part 2: hold LOCK_EX across a partial batch, synchronize readers at the lock boundary,
        // assert neither acquires the lock or returns before release, then verify full batch visibility.
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        try #require(flock(fd, LOCK_EX) == 0)
        var unlocked = false
        defer {
            if !unlocked { _ = flock(fd, LOCK_UN) }
            close(fd)
        }

        let first = stagedPair.dictionaries[0]
        let second = stagedPair.dictionaries[1]
        try fileManager.moveItem(at: first.folder, to: library.folder(for: first.manifest.id))
        let partialPrefs = DictionaryLibrary.Preferences(
            order: [english.id, first.manifest.id],
            disabled: []
        )
        try JSONEncoder().encode(partialPrefs).write(to: library.root.appending(path: "library.json"), options: .atomic)

        let (waitingStream, waitingCont) = AsyncStream<Void>.makeStream()
        let state = OSAllocatedUnfairLock(initialState: (lockReleased: false, acquiredCount: 0, acquiredBeforeRelease: false, returnedBeforeRelease: false))
        var readerLibrary = library
        readerLibrary.onBeforeReadLock = {
            waitingCont.yield()
        }
        readerLibrary.onReadingPreferences = {
            state.withLock { s in
                s.acquiredCount += 1
                if !s.lockReleased { s.acquiredBeforeRelease = true }
            }
        }

        let lockedReader = readerLibrary
        let dictionariesTask = Task<[DictionaryID], Never> {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let ids = lockedReader.dictionaries().map(\.id)
                    state.withLock { if !$0.lockReleased { $0.returnedBeforeRelease = true } }
                    continuation.resume(returning: ids)
                }
            }
        }
        let orderTask = Task<[DictionaryID], Never> {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let order = lockedReader.savedOrder
                    state.withLock { if !$0.lockReleased { $0.returnedBeforeRelease = true } }
                    continuation.resume(returning: order)
                }
            }
        }

        // Wait until both readers reach the lock boundary right before flock(LOCK_SH).
        var waiting = waitingStream.makeAsyncIterator()
        _ = await waiting.next()
        _ = await waiting.next()
        waitingCont.finish()

        // Complete the second member and final preferences before releasing LOCK_EX.
        try fileManager.moveItem(at: second.folder, to: library.folder(for: second.manifest.id))
        let finalPrefs = DictionaryLibrary.Preferences(
            order: [english.id, first.manifest.id, second.manifest.id],
            disabled: []
        )
        try JSONEncoder().encode(finalPrefs).write(to: library.root.appending(path: "library.json"), options: .atomic)

        let preRelease = state.withLock { s -> (Int, Bool, Bool) in
            let snapshot = (s.acquiredCount, s.acquiredBeforeRelease, s.returnedBeforeRelease)
            s.lockReleased = true
            return snapshot
        }
        #expect(preRelease.0 == 0 && !preRelease.1 && !preRelease.2, "Neither reader may acquire the lock or return while LOCK_EX is held")

        #expect(flock(fd, LOCK_UN) == 0)
        unlocked = true

        let observedIDs = await dictionariesTask.value
        let observedOrder = await orderTask.value
        let postRelease = state.withLock { $0 }
        #expect(postRelease.acquiredCount == 2)
        #expect(!postRelease.acquiredBeforeRelease && !postRelease.returnedBeforeRelease)
        #expect(observedIDs == [english.id, first.manifest.id, second.manifest.id])
        #expect(observedOrder == [english.id, first.manifest.id, second.manifest.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func directoryImportRejectsSymbolicLinksBeforeReadingPayload() async throws {
        let fileManager = FileManager.default
        let outside = fixture.directory.appending("outside-secret")
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        let secretFile = outside.appending(path: "secret.dict")
        try Data("CONFIDENTIAL".utf8).write(to: secretFile)

        // Case 1: StarDict directory whose `.dict` payload is a symbolic link to an external file.
        let symlinkedPayloadDir = fixture.directory.appending("symlink-payload")
        try StarDictWriter(name: "Symlinked", text: [("a", "CONFIDENTIAL")]).write(to: symlinkedPayloadDir, baseName: "evil")
        let dictFile = symlinkedPayloadDir.appending(path: "evil.dict")
        try fileManager.removeItem(at: dictFile)
        try fileManager.createSymbolicLink(at: dictFile, withDestinationURL: secretFile)

        await #expect(throws: DictKitError.unsafeArchivePath("evil.dict")) {
            _ = try await DictionaryInstaller(library: library).stage(.init(
                sources: [symlinkedPayloadDir],
                languages: DictionaryLanguages(from: "en", to: "en")
            ))
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // Case 2: StarDict directory containing a symlink inside `res/`.
        let symlinkedResDir = fixture.directory.appending("symlink-res")
        try StarDictWriter(name: "SymlinkRes", text: [("a", "ok")]).write(to: symlinkedResDir, baseName: "ok")
        let resDir = symlinkedResDir.appending(path: "res", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: resDir, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: resDir.appending(path: "escape.txt"), withDestinationURL: secretFile)

        await #expect(throws: DictKitError.unsafeArchivePath("escape.txt")) {
            _ = try await DictionaryInstaller(library: library).stage(.init(
                sources: [symlinkedResDir],
                languages: DictionaryLanguages(from: "en", to: "en")
            ))
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // Case 3: Loose symlink pointing to an external gzipped archive is rejected before format detection.
        let externalArchive = try fixture.makeArchive([LibraryFixture.english])
        let symlinkedArchive = fixture.directory.appending("link.tar.gz")
        try fileManager.createSymbolicLink(at: symlinkedArchive, withDestinationURL: externalArchive)

        await #expect(throws: DictKitError.unsafeArchivePath("link.tar.gz")) {
            _ = try await DictionaryInstaller(library: library).stage(.init(
                sources: [symlinkedArchive],
                languages: DictionaryLanguages(from: "en", to: "en")
            ))
        }
        try expectEmptyOrAbsent(library.stagingDirectory)

        // Case 4: Non-regular source file (named pipe) is rejected without opening/blocking.
        // A watchdog opens the write end if staging ever blocks on open(O_RDONLY) so a regression
        // reports a test failure rather than hanging until the suite time limit.
        let pipeURL = fixture.directory.appending("blocked.fifo")
        try #require(mkfifo(pipeURL.path, 0o600) == 0)
        let pipeState = OSAllocatedUnfairLock(initialState: (finished: false, blockedReader: false))
        let watchdog = DispatchWorkItem {
            guard !pipeState.withLock({ $0.finished }) else { return }
            // O_WRONLY | O_NONBLOCK only succeeds (instead of ENXIO) when a reader actually opened
            // the FIFO; record the regression before closing so EOF unblocks the reader afterward.
            let wfd = open(pipeURL.path, O_WRONLY | O_NONBLOCK)
            if wfd >= 0 {
                pipeState.withLock { $0.blockedReader = true }
                close(wfd)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(5), execute: watchdog)
        defer {
            pipeState.withLock { $0.finished = true }
            watchdog.cancel()
        }
        await #expect(throws: DictKitError.unsafeArchivePath("blocked.fifo")) {
            _ = try await DictionaryInstaller(library: library).stage(.init(
                sources: [pipeURL],
                languages: DictionaryLanguages(from: "en", to: "en")
            ))
        }
        let detectedBlockedReader = pipeState.withLock { state -> Bool in
            state.finished = true
            return state.blockedReader
        }
        watchdog.cancel()
        #expect(!detectedBlockedReader, "FIFO staging must reject metadata without blocking on open")
        try expectEmptyOrAbsent(library.stagingDirectory)

        // Loose gzipped file whose basename contains a literal backslash installs without splitting on `\`.
        let backslashFolder = fixture.directory.appending("backslash-src")
        var backslashWriter = StarDictWriter(name: "Backslash", text: [("a", "ok")])
        backslashWriter.gzipIndex = true
        try backslashWriter.write(to: backslashFolder, baseName: "my\\words")
        let backslashSources = try fileManager.contentsOfDirectory(at: backslashFolder, includingPropertiesForKeys: nil)
        let stagedBackslash = try await DictionaryInstaller(library: library).stage(.init(
            sources: backslashSources,
            preferredID: DictionaryID("backslash"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let installedBackslash = try library.commit(stagedBackslash)
        #expect(installedBackslash.map(\.name) == ["Backslash"])

        // Regular directory import without symlinks continues to succeed.
        let regularDir = fixture.directory.appending("regular-dir")
        try StarDictWriter(name: "Regular", text: [("a", "ok")]).write(to: regularDir, baseName: "reg")
        let staged = try await DictionaryInstaller(library: library).stage(.init(
            sources: [regularDir],
            preferredID: DictionaryID("regular"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let installed = try library.commit(staged)
        #expect(installed.map(\.name) == ["Regular"])
    }

    @Test func readersFallBackToEmptyWhenPendingJournalIsUnreadable() async throws {
        let fileManager = FileManager.default
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let addedID = DictionaryID("added")

        let stagedAdded = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: addedID,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: stagedAdded.workDirectory) }
        try library.setOrder([english.id, addedID])
        let addedFolder = library.folder(for: addedID)
        try fileManager.moveItem(at: try #require(stagedAdded.dictionaries.first?.folder), to: addedFolder)
        let addedRes = addedFolder.appending(path: "res", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: addedRes, withIntermediateDirectories: true)
        try Data("added-png".utf8).write(to: addedRes.appending(path: "a.png"))

        let txDir = library.root
            .appending(path: "Replaced/crashed-process", directoryHint: .isDirectory)
            .appending(path: DictionaryLibrary.transactionDirectoryPrefix + "corrupt", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: txDir, withIntermediateDirectories: true)
        let journalURL = txDir.appending(path: DictionaryLibrary.transactionFileName)
        try Data("{corrupt json".utf8).write(to: journalURL)

        // Indeterminate journal must not expose uncommitted staged members or saved order IDs.
        #expect(library.dictionaries().isEmpty)
        #expect(library.savedOrder.isEmpty)
        #expect(library.resourceURL(for: addedID, path: "a.png") == nil)

        // Once the journal is readable and committed, reads return the library normally.
        let committed = DictionaryLibrary.CommitTransaction(
            state: .committed,
            members: [.init(id: addedID, hadOriginal: false)],
            addedOrderIDs: [addedID]
        )
        try JSONEncoder().encode(committed).write(to: journalURL, options: .atomic)
        #expect(library.dictionaries().map(\.id) == [english.id, addedID])
        #expect(library.savedOrder == [english.id, addedID])
        let resolvedResource = try #require(library.resourceURL(for: addedID, path: "a.png"))
        #expect(try Data(contentsOf: resolvedResource) == Data("added-png".utf8))
    }

    @Test func removePreservesSavedSettingsWhileACopyRemainsInTrash() async throws {
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        try library.setOrder([english.id, thesaurus.id])
        try library.setEnabled(false, for: english.id)
        try library.trash(english.id)

        // Reinstall the same ID while the original disabled copy remains in Trash, then remove the reinstall.
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "english")
        try library.remove(english.id)

        // Saved order and disabled setting must stay intact so Undo restores the original as it was.
        #expect(library.savedOrder == [english.id, thesaurus.id])
        #expect(try library.restore(english.id))
        let restored = library.dictionaries()
        #expect(restored.map(\.id) == [english.id, thesaurus.id])
        #expect(restored.first?.name == "English")
        #expect(restored.first?.isEnabled == false)
    }

    @Test func pendingAddedOrderIDsDoNotPromoteUnrankedReplacementInDictionaries() async throws {
        let fileManager = FileManager.default
        let earlier = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "earlier").first)
        let english = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "english").first)
        let thesaurus = try #require(try await fixture.install(try fixture.makeArchive([LibraryFixture.thesaurus]), id: "thesaurus").first)
        // Set `earlier`'s ISO-8601 installedAt strictly before `english` so unranked `earlier`
        // deterministically sorts before unranked `english`.
        var earlierManifest = earlier.manifest
        earlierManifest.installedAt = english.manifest.installedAt.addingTimeInterval(-60)
        try JSONEncoder.manifest.encode(earlierManifest).write(to: earlier.folder.appending(path: "manifest.json"))
        // Before the interrupted replacement, only `thesaurus` is ranked; both `earlier` and `english`
        // are unranked, so `earlier` sorts before `english` by installation date.
        try library.setOrder([thesaurus.id])
        #expect(library.dictionaries().map(\.id) == [thesaurus.id, earlier.id, english.id])

        // Simulate a pending replacement of unranked `english` that appended `english` to `library.json`
        // (matching `commit`'s append behavior) and recorded it in `addedOrderIDs` before committing.
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.thesaurus])],
            preferredID: english.id,
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        defer { try? fileManager.removeItem(at: staged.workDirectory) }
        try library.setOrder([thesaurus.id, english.id])
        let txDir = library.root
            .appending(path: "Replaced/other-process", directoryHint: .isDirectory)
            .appending(path: DictionaryLibrary.transactionDirectoryPrefix + "rank", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: txDir, withIntermediateDirectories: true)
        try fileManager.moveItem(at: english.folder, to: txDir.appending(path: english.id.rawValue))
        try fileManager.moveItem(at: try #require(staged.dictionaries.first?.folder), to: english.folder)
        let pending = DictionaryLibrary.CommitTransaction(
            state: .pending,
            members: [.init(id: english.id, hadOriginal: true)],
            addedOrderIDs: [english.id]
        )
        try JSONEncoder().encode(pending).write(to: txDir.appending(path: DictionaryLibrary.transactionFileName))

        // `dictionaries()` must filter `addedOrderIDs` just like `savedOrder`, so unranked `earlier`
        // remains ahead of `english` instead of `english` jumping into rank 1.
        #expect(library.savedOrder == [thesaurus.id])
        #expect(library.dictionaries().map(\.id) == [thesaurus.id, earlier.id, english.id])
        #expect(library.dictionaries().last?.name == "English")
    }

    @Test(.timeLimit(.minutes(1))) func removeLeftoverStagingSkipsLeasedWorkFromOtherLiveProcess() async throws {
        let fileManager = FileManager.default
        let stagingRoot = library.root.appending(path: "Staging", directoryHint: .isDirectory)
        let liveWork = stagingRoot.appending(path: "live-other/work-1", directoryHint: .isDirectory)
        let deadWork = stagingRoot.appending(path: "dead-other/work-2", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: liveWork, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: deadWork, withIntermediateDirectories: true)

        let liveLock = liveWork.appending(path: DictionaryLibrary.stagingLockFileName)
        let deadLock = deadWork.appending(path: DictionaryLibrary.stagingLockFileName)
        try Data().write(to: deadLock)
        let liveFD = open(liveLock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(liveFD >= 0)
        try #require(flock(liveFD, LOCK_EX) == 0)
        var released = false
        defer {
            if !released { _ = flock(liveFD, LOCK_UN) }
            close(liveFD)
        }

        library.removeLeftoverStaging()
        #expect(fileManager.fileExists(atPath: liveWork.path), "Active staging folder owned by another process must stay")
        #expect(!fileManager.fileExists(atPath: deadWork.deletingLastPathComponent().path), "Unlocked staging folder must be removed")

        // Once the lease is released, cleanup removes the previously active folder too.
        _ = flock(liveFD, LOCK_UN)
        released = true
        library.removeLeftoverStaging()
        #expect(!fileManager.fileExists(atPath: liveWork.deletingLastPathComponent().path))

        // Verify a real StagedInstall holds an exclusive lease on its work directory until commit.
        let staged = try await DictionaryInstaller(library: library).stage(DictionaryInstaller.Request(
            sources: [try fixture.makeArchive([LibraryFixture.english])],
            preferredID: DictionaryID("leased"),
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        let stageLockURL = staged.workDirectory.appending(path: DictionaryLibrary.stagingLockFileName)
        let probeFD = open(stageLockURL.path, O_RDWR | O_CLOEXEC)
        try #require(probeFD >= 0)
        defer { close(probeFD) }
        let probeResult = flock(probeFD, LOCK_EX | LOCK_NB)
        let probeErrno = errno
        #expect(probeResult == -1 && probeErrno == EWOULDBLOCK, "StagedInstall must hold its staging lease until commit")
        if probeResult == 0 { _ = flock(probeFD, LOCK_UN) }

        withExtendedLifetime(staged) {
            // Confirm `commit` explicitly released the staging lease even while `staged` is still alive.
            #expect(throws: Never.self) {
                _ = try library.commit(staged)
            }
            #expect(!fileManager.fileExists(atPath: staged.workDirectory.path))
            let afterCommitLock = flock(probeFD, LOCK_EX | LOCK_NB)
            #expect(afterCommitLock == 0, "commit must release the staging lease explicitly")
            if afterCommitLock == 0 { _ = flock(probeFD, LOCK_UN) }
        }
    }
}

struct DictionaryLanguagesTests {
    @Test(arguments: [
        ("Oromo-English Wiktionary dictionary (om-en)", "om", "en"),
        ("Sanskrit-German FreeDict Dictionary (sa-de)", "sa", "de"),
        ("dansk-Svenska FreeDict+WikDict dictionary (da-sv)", "da", "sv"),
    ])
    func languageCodesFromName(name: String, from: String, to: String) {
        #expect(LanguageGuesser.codes(in: name) == DictionaryLanguages(from: from, to: to))
    }

    @Test(arguments: [
        ("Chinese (zh-tw)", "zh"),
        ("Chinese (zh-cn)", "zh"),
        ("English (en-us)", "en"),
        ("English (en-gb)", "en"),
        ("Spanish (es-mx)", "es"),
        ("Portuguese (pt-br)", "pt"),
        ("French (fr-ca)", "fr"),
        ("Dutch (nl-be)", "nl"),
        ("Twitter slang (zh-tw)", "zh"),
    ])
    func languageCodesTreatRegionsAsRegions(name: String, language: String) {
        #expect(LanguageGuesser.codes(in: name) == DictionaryLanguages(from: language))
    }

    @Test func languageCodesKeepPairsThatLookLikeLocales() {
        #expect(LanguageGuesser.codes(in: "English-German (en-de)") == DictionaryLanguages(from: "en", to: "de"))
        #expect(LanguageGuesser.codes(in: "Catalan-Spanish (ca-es)") == DictionaryLanguages(from: "ca", to: "es"))
        // Spelled out, so a language even where it could be a region.
        #expect(LanguageGuesser.codes(in: "English-Vietnamese (en-vi)") == DictionaryLanguages(from: "en", to: "vi"))
        #expect(LanguageGuesser.codes(in: "Français-Català (fr-ca)") == DictionaryLanguages(from: "fr", to: "ca"))
    }

    @Test func languageCodesIgnoreNonLanguages() {
        #expect(LanguageGuesser.codes(in: "Dictionary (abc-xyz)") == nil)
        #expect(LanguageGuesser.codes(in: "star_vietduc") == nil)
        #expect(LanguageGuesser.codes(in: "Dictionary (old-new) (en-de)") == DictionaryLanguages(from: "en", to: "de"))
        #expect(LanguageGuesser.codes(in: "Dictionary (old-new) (fr-ca)") == DictionaryLanguages(from: "fr"))
        #expect(LanguageGuesser.codes(in: "Dictionary (en-xyz) (en-us)") == DictionaryLanguages(from: "en"))
    }

    @Test func baseLanguageDropsScriptAndRegion() {
        #expect(DictionaryLanguages.base("zh-Hans") == "zh")
        #expect(DictionaryLanguages.base("pt_BR") == "pt")
        #expect(DictionaryLanguages.base("EN") == "en")
        #expect(DictionaryLanguages.base("nb-NO") == "no", "iOS says nb, dictionaries say no")
        #expect(DictionaryLanguages.base("").isEmpty)
    }
}
