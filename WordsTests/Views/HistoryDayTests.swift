import Foundation
@testable import Words
import Testing

struct HistoryDayTests {
    @Test func groupsByDayKeepingNewestFirst() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
        }
        let entries = [
            HistoryEntry(word: "harbor", lastLookedUp: date(12, 18)),
            HistoryEntry(word: "dune", lastLookedUp: date(12, 9)),
            HistoryEntry(word: "fjord", lastLookedUp: date(10, 23)),
        ]

        let days = HistoryDay.group(entries, calendar: calendar)
        #expect(days.map(\.day) == [date(12, 0), date(10, 0)])
        #expect(days.map { $0.entries.map(\.word) } == [["harbor", "dune"], ["fjord"]])
        #expect(HistoryDay.group([], calendar: calendar).isEmpty)
    }
}
