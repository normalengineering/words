import DictKit
import Foundation
@testable import Words
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct LibraryServiceTests {
    @Test func requiredSpaceIsNilWhenTheSizeIsUnknownOrOverflows() async throws {
        try await withHarness { harness in
            let service = harness.service
            #expect(service.requiredSpace(for: .fixture(size: 20_000_000)) == 60_000_000)
            #expect(service.requiredSpace(for: .fixture(size: nil)) == nil)
            #expect(service.requiredSpace(for: .fixture(size: .max / 2)) == nil)
        }
    }

    @Test func importsLeftByAnEarlierRunAreDeleted() async throws {
        try await withHarness { harness in
            let inbox = harness.root.appending(path: "Inbox")
            let leftover = inbox.appending(path: "import-1/fixture.dict")
            try FileManager.default.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: leftover)

            _ = LibraryService(library: harness.library, downloader: FakeDownloader(), inbox: inbox, dropFolder: nil)
            #expect(!FileManager.default.fileExists(atPath: inbox.path))
        }
    }

    @Test func downloadingACatalogEntryInstallsIt() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture(from: "de", to: "en")

            harness.service.download(entry)
            #expect(harness.service.state(for: entry) == .inProgress(.downloading(nil)))
            #expect(harness.downloader.started.map(\.url) == [entry.url])

            harness.downloader.finish(entry.id, file: try harness.makeFixture())
            #expect(await waitUntil { harness.service.state(for: entry) == .installed })

            let installed = try #require(harness.service.dictionaries.first)
            #expect(installed.name == "English Wiktionary")
            #expect(installed.manifest.origin?.catalogID == entry.id)
            #expect(installed.manifest.languages == DictionaryLanguages(from: "de", to: "en"))
            #expect(await harness.service.engine.lookup("apple").results.count == 1)
        }
    }

    @Test func failedDownloadsCanBeRetried() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture()

            harness.service.download(entry)
            harness.downloader.fail(entry.id, error: URLError(.notConnectedToInternet))
            guard case .inProgress(.failed) = harness.service.state(for: entry) else {
                Issue.record("Expected a failed state")
                return
            }

            harness.service.download(entry)
            #expect(harness.downloader.started.count == 2)
            #expect(harness.service.installs.count == 1)
        }
    }

    @Test func cancellingRemovesTheDownload() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture()

            harness.service.download(entry)
            let firstContext = try #require(harness.downloader.started.last?.context)
            harness.service.cancel(entry.id)
            #expect(harness.downloader.cancelled == [entry.id])
            #expect(harness.service.state(for: entry) == .notInstalled)

            // A stale completion from the cancelled attempt must not install and must clean up its file.
            let staleFile = try harness.makeFixture()
            harness.downloader.finish(entry.id, file: staleFile, context: firstContext)
            #expect(!FileManager.default.fileExists(atPath: staleFile.path))
            #expect(harness.service.installs.isEmpty)
            #expect(harness.service.dictionaries.isEmpty)

            // Starting a retry and then receiving the earlier attempt's cancellation must keep the retry.
            harness.service.download(entry)
            harness.downloader.fail(entry.id, error: URLError(.cancelled), context: firstContext)
            #expect(harness.service.state(for: entry) == .inProgress(.downloading(nil)))
        }
    }

    @Test func checksumMismatchFailsTheInstall() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture(sha512: String(repeating: "0", count: 128))

            harness.service.download(entry)
            let archive = try harness.makeFixtureTar()
            harness.downloader.finish(entry.id, file: archive)

            #expect(await waitUntil {
                if case let .inProgress(.failed(message)) = harness.service.state(for: entry) {
                    return message == DictKitError.checksumMismatch.localizedDescription
                }
                return false
            })
            #expect(harness.service.dictionaries.isEmpty)
        }
    }

    @Test func importingLooseFilesGroupsThemIntoOneDictionary() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let fixture = try harness.makeFixture(named: "Loose")
            let files = try FileManager.default.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)

            await harness.service.importFiles(files)
            #expect(await waitUntil { harness.service.dictionaries.count == 1 && harness.service.installs.isEmpty })
            #expect(harness.service.dictionaries.first?.name == "Loose")
            for file in files {
                #expect(FileManager.default.fileExists(atPath: file.path), "Picked files are copied, not moved")
            }
        }
    }

    @Test func reorderingAndTurningOffChangeSearch() async throws {
        try await withHarness { harness in
            await harness.service.start()
            await harness.service.importFiles([try harness.makeFixture(named: "First")])
            try #require(await waitUntil { harness.service.dictionaries.count == 1 })
            await harness.service.importFiles([try harness.makeFixture(named: "Second")])
            try #require(await waitUntil { harness.service.dictionaries.count == 2 })

            harness.service.move(fromOffsets: [1], toOffset: 0)
            #expect(harness.service.dictionaries.map(\.name) == ["Second", "First"])
            #expect(harness.library.dictionaries().map(\.name) == ["Second", "First"])
            await harness.service.waitForEngineSync()
            #expect(await harness.service.engine.lookup("apple").results.map(\.dictionaryName) == ["Second", "First"])

            let second = try #require(harness.service.dictionaries.first)
            harness.service.setEnabled(false, for: second.id)
            #expect(await waitUntil { harness.service.enabledDictionaries.map(\.name) == ["First"] })
            #expect(await waitUntil { harness.library.dictionaries().first?.isEnabled == false })
            await harness.service.waitForEngineSync()
            #expect(await harness.service.engine.lookup("apple").results.map(\.dictionaryName) == ["First"])

            harness.service.remove(second.id)
            await harness.service.removalCleanup?.value
            #expect(harness.service.dictionaries.map(\.name) == ["First"])
        }
    }

    @Test func allOffMeansInstalledButNothingToSearch() async throws {
        try await withHarness { harness in
            await harness.service.start()
            #expect(harness.service.isEmpty)
            #expect(!harness.service.isAllOff, "An empty library is its own state")

            await harness.service.importFiles([try harness.makeFixture(named: "Only")])
            #expect(await waitUntil { harness.service.dictionaries.count == 1 })
            #expect(!harness.service.isAllOff)

            let only = try #require(harness.service.dictionaries.first)
            harness.service.setEnabled(false, for: only.id)
            #expect(harness.service.isAllOff)
            #expect(!harness.service.isEmpty)

            harness.service.setEnabled(true, for: only.id)
            #expect(!harness.service.isAllOff)
        }
    }

    /// iOS's SQLite traps if a database file is deleted while a connection still has it open.
    @Test func deletingAndReinstallingADictionaryInUseIsSafe() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture()

            for _ in 0 ..< 2 {
                harness.service.download(entry)
                harness.downloader.finish(entry.id, file: try harness.makeFixture())
                #expect(await waitUntil { harness.service.state(for: entry) == .installed })
                #expect(await harness.service.engine.lookup("apple").results.count == 1)

                // Reinstalling over a dictionary that's open replaces its files.
                harness.service.download(entry)
                harness.downloader.finish(entry.id, file: try harness.makeFixture())
                #expect(await waitUntil { harness.service.installs.isEmpty })
                #expect(await harness.service.engine.lookup("pear").results.count == 1)

                let id = try #require(harness.service.dictionaries.first?.id)
                harness.service.remove(id)
                await harness.service.removalCleanup?.value
                #expect(harness.service.dictionaries.isEmpty)
                #expect(await harness.service.engine.lookup("apple").results.isEmpty)
                #expect(!FileManager.default.fileExists(atPath: harness.library.folder(for: id).path))
                harness.service.emptyTrash()
                #expect(harness.service.recentlyRemoved.isEmpty)
            }
        }
    }

    @Test func removalCanBeUndone() async throws {
        try await withHarness { harness in
            await harness.service.start()
            await harness.service.importFiles([try harness.makeFixture(named: "Keep")])
            #expect(await waitUntil { harness.service.dictionaries.count == 1 })
            let id = try #require(harness.service.dictionaries.first?.id)

            harness.service.remove(id)
            await harness.service.removalCleanup?.value
            #expect(harness.service.recentlyRemoved.map(\.name) == ["Keep"])
            #expect(harness.service.dictionaries.isEmpty)

            await harness.service.undoRemoval()
            #expect(harness.service.recentlyRemoved.isEmpty)
            #expect(harness.service.dictionaries.map(\.name) == ["Keep"])
            #expect(await harness.service.engine.lookup("pear").results.count == 1)
        }
    }

    @Test func undoAfterReorderingPutsItBackInItsPlace() async throws {
        try await withHarness { harness in
            await harness.service.start()
            for name in ["A", "B", "C"] {
                await harness.service.importFiles([try harness.makeFixture(named: name)])
                try #require(await waitUntil { harness.service.dictionaries.map(\.name).last == name })
            }
            let a = try #require(harness.service.dictionaries.first?.id)

            harness.service.remove(a)
            await harness.service.removalCleanup?.value
            harness.service.move(fromOffsets: [1], toOffset: 0)
            #expect(harness.service.dictionaries.map(\.name) == ["C", "B"])

            await harness.service.undoRemoval()
            #expect(harness.service.dictionaries.map(\.name) == ["A", "C", "B"])
        }
    }

    @Test func removalBecomesPermanentWhenUndoExpires() async throws {
        try await withHarness(undoWindow: .milliseconds(100)) { harness in
            await harness.service.start()
            await harness.service.importFiles([try harness.makeFixture(named: "Gone")])
            #expect(await waitUntil { harness.service.dictionaries.count == 1 })
            let id = try #require(harness.service.dictionaries.first?.id)
            let trashedFolder = harness.library.root
                .appending(path: "Trash", directoryHint: .isDirectory)
                .appending(path: id.rawValue, directoryHint: .isDirectory)

            harness.service.remove(id)
            await harness.service.removalCleanup?.value
            #expect(await waitUntil { harness.service.recentlyRemoved.isEmpty })
            #expect(!FileManager.default.fileExists(atPath: trashedFolder.path))
            await harness.service.undoRemoval()
            #expect(harness.service.dictionaries.isEmpty)
            #expect(harness.library.dictionaries().isEmpty)
        }
    }

    @Test func emptyTrashDuringQueuedRemovalStillDeletesIt() async throws {
        try await withHarness { harness in
            await harness.service.start()
            await harness.service.importFiles([try harness.makeFixture(named: "Backgrounded")])
            #expect(await waitUntil { harness.service.dictionaries.count == 1 })
            let id = try #require(harness.service.dictionaries.first?.id)
            let trashedFolder = harness.library.root
                .appending(path: "Trash", directoryHint: .isDirectory)
                .appending(path: id.rawValue, directoryHint: .isDirectory)

            harness.service.remove(id)
            harness.service.emptyTrash()
            #expect(harness.service.recentlyRemoved.isEmpty)

            await harness.service.removalCleanup?.value
            await harness.service.reload()
            #expect(harness.service.dictionaries.isEmpty)
            #expect(harness.library.dictionaries().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: harness.library.folder(for: id).path))
            #expect(!FileManager.default.fileExists(atPath: trashedFolder.path))
        }
    }

    @Test func duplicateDownloadsOfOneDictionaryAreIgnored() async throws {
        try await withHarness { harness in
            await harness.service.start()
            let entry = CatalogEntry.fixture()

            harness.service.download(entry)
            harness.service.download(entry)
            #expect(harness.downloader.started.count == 1)

            harness.service.download(CatalogEntry.fixture(id: "other"), allowsCellular: false)
            #expect(harness.downloader.cellularAllowed["other"] == false)
            #expect(harness.service.installs.last?.waitsForWiFi == true)
        }
    }

    @Test func dropFolderBatchesSkipUnrelatedFiles() async throws {
        try await withHarness { harness in
            let folder = harness.dropFolder
            let dictionaryFolder = try harness.makeFixture()
            let moved = folder.appending(path: "Dictionary Folder")
            try FileManager.default.moveItem(at: dictionaryFolder, to: moved)
            let emptyFolder = folder.appending(path: "Photos", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
            for name in ["a.zip", "b.tar.xz", "notes.txt", "orphan.idx", "words.ifo", "words.idx", "words.dict.dz"] {
                try Data().write(to: folder.appending(path: name))
            }

            let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let batches = LibraryService.dropFolderBatches(items).map { $0.map(\.lastPathComponent) }
            #expect(batches == [
                ["Dictionary Folder"],
                ["a.zip"],
                ["b.tar.xz"],
                ["words.dict.dz", "words.idx", "words.ifo"],
            ])
        }
    }

    @Test func dropFolderInstallsDictionariesAndSetsAsideFailures() async throws {
        try await withHarness { harness in
            let folder = harness.dropFolder
            let dropped = try harness.makeFixture(named: "Dropped")
            // Not part of the dictionary, so it stays once the dictionary's files are gone.
            try Data("read me".utf8).write(to: dropped.appending(path: "README.txt"))
            try FileManager.default.moveItem(at: dropped, to: folder.appending(path: "Dropped"))
            try Data("not a zip".utf8).write(to: folder.appending(path: "broken.zip"))
            try Data("keep me".utf8).write(to: folder.appending(path: "notes.txt"))

            await harness.service.start()
            #expect(await waitUntil { harness.service.installs.allSatisfy { if case .failed = $0.phase { true } else { false } } })

            #expect(harness.service.dictionaries.map(\.name) == ["Dropped"])
            let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            #expect(remaining == ["Dropped", LibraryService.notImportedFolderName, "notes.txt"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Dropped").path) == ["README.txt"])
            let rejected = folder.appending(path: LibraryService.notImportedFolderName)
            #expect(try FileManager.default.contentsOfDirectory(atPath: rejected.path) == ["broken.zip"])

            // A failed drop record must not block subsequent scans for valid dictionaries,
            // and a duplicate rejected name must not overwrite an earlier rejected archive.
            try Data("still not a zip".utf8).write(to: folder.appending(path: "broken.zip"))
            try FileManager.default.moveItem(at: try harness.makeFixture(named: "SecondDropped"), to: folder.appending(path: "SecondDropped"))
            await harness.service.importDropFolder()
            #expect(await waitUntil { harness.service.dictionaries.map(\.name).contains("SecondDropped") })
            #expect(await waitUntil {
                let entries = (try? FileManager.default.contentsOfDirectory(atPath: rejected.path)) ?? []
                return entries.sorted() == ["broken 2.zip", "broken.zip"]
            })
        }
    }

    @Test func cancelledDropsAreSetAsideToo() async throws {
        try await withHarness { harness in
            let folder = harness.dropFolder
            try FileManager.default.moveItem(at: try harness.makeFixture(named: "Cancelled"), to: folder.appending(path: "Cancelled"))
            await harness.service.importDropFolder()
            harness.service.cancel(try #require(harness.service.installs.first?.id))

            let rejected = folder.appending(path: LibraryService.notImportedFolderName)
            #expect(await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: rejected.path)) == ["Cancelled"] })
            #expect(harness.service.dictionaries.isEmpty)

            // The next scan installs a new drop but not the cancelled one. It runs once the
            // cancelled install has finished.
            try FileManager.default.moveItem(at: try harness.makeFixture(named: "Fresh"), to: folder.appending(path: "Fresh"))
            var imported = false
            for _ in 0 ..< 50 where !imported {
                await harness.service.importDropFolder()
                imported = await waitUntil(timeout: .milliseconds(200)) { harness.service.dictionaries.map(\.name) == ["Fresh"] }
            }
            #expect(imported)
            #expect(try FileManager.default.contentsOfDirectory(atPath: rejected.path) == ["Cancelled"])
        }
    }

    @Test func looseFilesStayTogether() async throws {
        try await withHarness { harness in
            let folder = harness.dropFolder
            let rejected = folder.appending(path: LibraryService.notImportedFolderName)
            // Two failed drops of the same names: each set aside whole, under its own names.
            for _ in 0 ..< 2 {
                for name in ["words.ifo", "words.idx", "words.dict"] {
                    try Data("not a dictionary".utf8).write(to: folder.appending(path: name))
                }
                await harness.service.importDropFolder()
                try #require(await waitUntil { !FileManager.default.fileExists(atPath: folder.appending(path: "words.ifo").path) })
                try #require(await waitUntil { harness.service.installs.allSatisfy { if case .failed = $0.phase { true } else { false } } })
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: rejected.path).sorted() == ["words", "words 2"])
            for set in ["words", "words 2"] {
                let names = try FileManager.default.contentsOfDirectory(atPath: rejected.appending(path: set).path).sorted()
                #expect(names == ["words.dict", "words.idx", "words.ifo"])
            }

            // One edited during the install keeps the others with it.
            let fixture = try harness.makeFixture(named: "Loose")
            for name in ["fixture.ifo", "fixture.idx", "fixture.dict"] {
                try FileManager.default.moveItem(at: fixture.appending(path: name), to: folder.appending(path: name))
            }
            await harness.service.importDropFolder()
            let handle = try FileHandle(forWritingTo: folder.appending(path: "fixture.dict"))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("edited".utf8))
            try handle.close()
            #expect(await waitUntil { harness.service.dictionaries.map(\.name).contains("Loose") && harness.service.installs.allSatisfy { if case .failed = $0.phase { true } else { false } } })
            let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("fixture.") }.sorted()
            #expect(left == ["fixture.dict", "fixture.idx", "fixture.ifo"])
        }
    }

    @Test func dropsChangedDuringTheInstallAreLeftAlone() async throws {
        try await withHarness { harness in
            let dropped = harness.dropFolder.appending(path: "Growing")
            try FileManager.default.moveItem(at: try harness.makeFixture(named: "Growing"), to: dropped)
            await harness.service.importDropFolder()
            // Added after the scan, before the install runs.
            try Data("another dictionary".utf8).write(to: dropped.appending(path: "added.txt"))

            #expect(await waitUntil { harness.service.dictionaries.map(\.name) == ["Growing"] && harness.service.installs.isEmpty })
            #expect(FileManager.default.fileExists(atPath: dropped.appending(path: "added.txt").path))
        }
    }

    @Test func dropsWithAFileReplacedDuringTheInstallAreLeftAlone() async throws {
        try await withHarness { harness in
            let dropped = harness.dropFolder.appending(path: "Replaced")
            try FileManager.default.moveItem(at: try harness.makeFixture(named: "Replaced"), to: dropped)
            await harness.service.importDropFolder()
            // Replaced after the scan by a new file with the same size and date.
            let index = dropped.appending(path: "fixture.idx")
            let bytes = try Data(contentsOf: index)
            let modified = try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate]
            try FileManager.default.removeItem(at: index)
            try bytes.write(to: index)
            try FileManager.default.setAttributes([.modificationDate: try #require(modified)], ofItemAtPath: index.path)

            #expect(await waitUntil { harness.service.dictionaries.map(\.name) == ["Replaced"] && harness.service.installs.isEmpty })
            #expect(FileManager.default.fileExists(atPath: index.path))
        }
    }

    @Test func downloadsStillRunningAfterRelaunchAreShown() async throws {
        try await withHarness { harness in
            let entry = CatalogEntry.fixture()
            harness.downloader.active = [(entry.id, DownloadContext(entry: entry, attempt: UUID(), waitsForWiFi: false).encoded)]

            await harness.service.start()
            #expect(harness.service.installs.map(\.title) == [entry.name])
            #expect(harness.service.state(for: entry) == .inProgress(.downloading(nil)))
        }
    }

    @Test(.timeLimit(.minutes(1))) func replacedDownloadLeftRunningAfterRelaunchNeverInstalls() async throws {
        try await withHarness { harness in
            let entry = CatalogEntry.fixture()
            let replacement = DownloadContext(entry: entry, attempt: UUID(), waitsForWiFi: false).encoded
            let replaced = DownloadContext(entry: entry, attempt: UUID(), waitsForWiFi: false).encoded
            harness.downloader.active = [(entry.id, replacement), (entry.id, replaced)]
            await harness.service.start()

            harness.downloader.finish(entry.id, file: try harness.makeFixtureTar(), context: replacement)
            #expect(await waitUntil { harness.service.dictionaries.count == 1 && harness.service.installs.isEmpty })

            let late = try harness.makeFixtureTar()
            harness.downloader.finish(entry.id, file: late, context: replaced)
            #expect(harness.service.installs.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: late.path))
            #expect(harness.service.dictionaries.count == 1)
        }
    }

    @Test func engineRevisionAdvancesAfterEngineUpdates() async throws {
        try await withHarness { harness in
            #expect(harness.service.engineRevision == 0)
            await harness.service.start()
            let afterStart = harness.service.engineRevision
            #expect(afterStart > 0)

            await harness.service.importFiles([try harness.makeFixture(named: "RevisionTest")])
            #expect(await waitUntil { harness.service.dictionaries.count == 1 && harness.service.installs.isEmpty })
            await harness.service.waitForEngineSync()
            let afterImport = harness.service.engineRevision
            #expect(afterImport > afterStart)
            #expect(await harness.service.engine.wordOfTheDay() != nil)

            let id = try #require(harness.service.dictionaries.first?.id)
            harness.service.setEnabled(false, for: id)
            await harness.service.waitForEngineSync()
            #expect(harness.service.engineRevision > afterImport)
            let afterDisable = harness.service.engineRevision
            #expect(await harness.service.engine.wordOfTheDay() == nil)

            harness.service.setEnabled(true, for: id)
            await harness.service.waitForEngineSync()
            #expect(harness.service.engineRevision > afterDisable)
            let afterEnable = harness.service.engineRevision
            #expect(await harness.service.engine.wordOfTheDay() != nil)

            harness.service.remove(id)
            await harness.service.removalCleanup?.value
            #expect(harness.service.engineRevision > afterEnable)
            #expect(await harness.service.engine.wordOfTheDay() == nil)
        }
    }
}
