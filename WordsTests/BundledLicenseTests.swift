import Foundation
@testable import Words
import Testing

struct BundledLicenseTests {
    /// ZIPFoundation's MIT license requires its notice to ship with every copy of the app.
    @Test func zipFoundationLicenseShipsInTheApp() throws {
        let url = try #require(Bundle(for: AppServices.self).url(forResource: "ZIPFoundation-LICENSE", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        // The copyright line, the condition and the closing words, so a cut-off file fails.
        #expect(text.contains("Copyright (c) 2017-2026 Thomas Zoechling"))
        #expect(text.contains("The above copyright notice and this permission notice shall be included in all"))
        #expect(text.hasSuffix("OTHER DEALINGS IN THE\nSOFTWARE.\n"))
    }
}
