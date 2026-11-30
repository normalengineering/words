import Foundation
@testable import Words
import Testing

struct DeepLinkTests {
    @Test func parsesLookupLinks() {
        #expect(DeepLink(url: URL(string: "words://lookup?word=ice%20cream")!) == .lookUp("ice cream"))
        #expect(DeepLink(url: URL(string: "words://define?q=run")!) == .lookUp("run"))
        #expect(DeepLink(url: URL(string: "words://search?q=ru")!) == .search("ru"))
    }

    @Test func rejectsOtherLinks() {
        #expect(DeepLink(url: URL(string: "words://lookup")!) == nil)
        #expect(DeepLink(url: URL(string: "https://example.org/lookup?word=x")!) == nil)
        #expect(DeepLink(url: URL(string: "words://settings")!) == nil)
    }

    @Test func roundTrips() {
        for link in [DeepLink.lookUp("naïve café"), .search("ab")] {
            #expect(DeepLink(url: link.url) == link)
        }
    }
}
