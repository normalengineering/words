@testable import Words
import Testing

struct AcknowledgementsTests {
    @Test func bundlesEachDependencyLicense() {
        #expect(AcknowledgementsView.license(for: "ZIPFoundation").contains("Permission is hereby granted"))
    }
}
