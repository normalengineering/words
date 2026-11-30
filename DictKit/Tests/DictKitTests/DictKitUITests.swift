@testable import DictKit
@testable import DictKitUI
import Foundation
import Testing

struct DictKitUITests {
    @Test func linkActionClassifiesPageLoadsLookupsAndExternalLinks() throws {
        let blank = try #require(URL(string: "about:blank"))
        let anchor = try #require(URL(string: "about:blank#etymology"))
        let blankQuery = try #require(URL(string: "about:blank?x=1"))
        #expect(LinkAction(url: blank, isUserAction: false) == .load)
        #expect(LinkAction(url: blank, isUserAction: true) == .ignore)
        #expect(LinkAction(url: anchor, isUserAction: true) == .load)
        #expect(LinkAction(url: blankQuery, isUserAction: false) == .ignore)

        // Lookup links decode percent-encoded slashes, colons, and accents, and require a tap.
        #expect(LinkAction(url: try #require(URL(string: "bword://caf%C3%A9")), isUserAction: true) == .lookUp("café"))
        #expect(LinkAction(url: try #require(URL(string: "bword://%2Fterm")), isUserAction: true) == .lookUp("/term"))
        #expect(LinkAction(url: try #require(URL(string: "bword://a%3A80")), isUserAction: true) == .lookUp("a:80"))
        #expect(LinkAction(url: try #require(URL(string: "bword://run/")), isUserAction: true) == .lookUp("run"))
        #expect(LinkAction(url: try #require(URL(string: "BWORD://run")), isUserAction: true) == .lookUp("run"))
        #expect(LinkAction(url: try #require(URL(string: "bword://run")), isUserAction: false) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "bword:///")), isUserAction: true) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "bword://%20%20")), isUserAction: true) == .ignore)

        // External links require user taps and valid hosts/addresses; dangerous schemes are ignored.
        let site = try #require(URL(string: "https://example.org/entry"))
        let mail = try #require(URL(string: "mailto:hello@example.org"))
        #expect(LinkAction(url: site, isUserAction: true) == .open(site))
        #expect(LinkAction(url: site, isUserAction: false) == .ignore)
        #expect(LinkAction(url: mail, isUserAction: true) == .open(mail))
        #expect(LinkAction(url: mail, isUserAction: false) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "https://")), isUserAction: true) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "mailto:")), isUserAction: true) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "javascript:alert(1)")), isUserAction: true) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "file:///etc/passwd")), isUserAction: true) == .ignore)
        #expect(LinkAction(url: try #require(URL(string: "ndres://wikt/pic.png")), isUserAction: true) == .ignore)
    }

    @Test func resourceLoaderResolvesScopedResourcesAndEnforcesBounds() async throws {
        let fixture = try LibraryFixture()
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]), id: "en")
        let dictionary = try #require(installed.first)
        let resFolder = dictionary.folder.appending(path: "res", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resFolder, withIntermediateDirectories: true)

        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let pngFile = resFolder.appending(path: "pic 1.png")
        try payload.write(to: pngFile)
        let emptyFile = resFolder.appending(path: "empty.txt")
        try Data().write(to: emptyFile)
        let subdir = resFolder.appending(path: "subdir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)

        // Valid scoped resource URL resolves and loads cleanly.
        let validURL = try #require(URL(string: "ndres://\(dictionary.id.rawValue)/pic%201.png"))
        let resolved = try #require(ResourceLoader.resolve(url: validURL, in: fixture.library))
        #expect(await ResourceLoader.load(file: resolved) == payload)
        #expect(ResourceLoader.mimeType(for: resolved) == "image/png")

        // Empty regular file loads as empty Data; oversized, missing, cancelled, and directory loads fail.
        let emptyURL = try #require(URL(string: "ndres://\(dictionary.id.rawValue)/empty.txt"))
        let resolvedEmpty = try #require(ResourceLoader.resolve(url: emptyURL, in: fixture.library))
        #expect(await ResourceLoader.load(file: resolvedEmpty) == Data())
        #expect(await ResourceLoader.load(file: resolved, maxBytes: 4) == nil)
        #expect(await ResourceLoader.load(file: subdir) == nil)
        #expect(await ResourceLoader.load(file: resFolder.appending(path: "missing.png")) == nil)
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return await ResourceLoader.load(file: resolved)
        }
        cancelled.cancel()
        #expect(await cancelled.value == nil)

        // Multi-chunk reads honor exact maxBytes and reject files one byte over the cap.
        let largePayload = Data(repeating: 0xAB, count: 300 * 1024)
        let largeFile = resFolder.appending(path: "large.bin")
        try largePayload.write(to: largeFile)
        #expect(await ResourceLoader.load(file: largeFile, maxBytes: largePayload.count) == largePayload)
        #expect(await ResourceLoader.load(file: largeFile, maxBytes: largePayload.count - 1) == nil)

        // Wrong scheme, missing host, traversal, or another dictionary ID fail resolution.
        #expect(ResourceLoader.resolve(url: try #require(URL(string: "https://\(dictionary.id.rawValue)/pic%201.png")), in: fixture.library) == nil)
        #expect(ResourceLoader.resolve(url: try #require(URL(string: "ndres:///pic%201.png")), in: fixture.library) == nil)
        #expect(ResourceLoader.resolve(url: try #require(URL(string: "ndres://other/pic%201.png")), in: fixture.library) == nil)
        #expect(ResourceLoader.resolve(url: try #require(URL(string: "ndres://\(dictionary.id.rawValue)/..%2Fmanifest.json")), in: fixture.library) == nil)

        // MIME types match UTType and fall back cleanly for formats LaunchServices doesn't register.
        #expect(ResourceLoader.mimeType(for: URL(filePath: "/tmp/sound.ogg")) == "audio/ogg")
        #expect(ResourceLoader.mimeType(for: URL(filePath: "/tmp/voice.opus")) == "audio/ogg")
        #expect(ResourceLoader.mimeType(for: URL(filePath: "/tmp/speech.spx")) == "audio/ogg")
        #expect(ResourceLoader.mimeType(for: URL(filePath: "/tmp/icon.svg")) == "image/svg+xml")
        #expect(ResourceLoader.mimeType(for: URL(filePath: "/tmp/data.unknownext")) == "application/octet-stream")
    }

    @Test func resourceLoaderPageBudgetBoundsAggregateReads() {
        var budget = ResourceLoader.PageBudget(limit: 100)
        #expect(budget.maxReadBytes(perFileLimit: 60) == 60)
        let first = budget.consume(60)
        #expect(first)
        #expect(budget.remainingBytes == 40)
        #expect(budget.maxReadBytes(perFileLimit: 60) == 40)

        // Over-budget or negative charges are rejected without altering the remaining budget.
        let overBudget = budget.consume(41)
        let negative = budget.consume(-1)
        #expect(!overBudget)
        #expect(!negative)
        #expect(budget.remainingBytes == 40)

        // Exact exhaustion leaves zero bytes; empty files remain chargeable while non-empty fail.
        let exact = budget.consume(40)
        #expect(exact)
        #expect(budget.remainingBytes == 0)
        let zero = budget.consume(0)
        let afterExhaustion = budget.consume(1)
        #expect(zero)
        #expect(!afterExhaustion)

        let negativeInit = ResourceLoader.PageBudget(limit: -5)
        #expect(negativeInit.remainingBytes == 0)
        #expect(negativeInit.maxReadBytes(perFileLimit: -1) == 0)
    }
}
