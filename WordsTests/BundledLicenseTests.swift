import Foundation
@testable import Words
import Testing

struct BundledLicenseTests {
    /// ZIPFoundation's MIT license requires its notice to ship with every copy of the app.
    @Test func zipFoundationLicenseShipsInTheApp() throws {
        let url = try #require(Bundle(for: AppServices.self).url(forResource: "ZIPFoundation-LICENSE", withExtension: "txt"))
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Permission is hereby granted"))
    }
}
