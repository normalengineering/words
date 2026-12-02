import SwiftData
import SwiftUI

/// Every word looked up, newest first, grouped by day as in Safari's History.
struct HistoryList: View {
    let query: String

    @Environment(\.modelContext) private var modelContext
    @AppStorage(AppSettings.keepsHistory) private var keepsHistory = true
    @Query(sort: \HistoryEntry.lastLookedUp, order: .reverse) private var history: [HistoryEntry]

    private var filtered: [HistoryEntry] {
        guard !query.isEmpty else { return history }
        return history.filter { $0.word.localizedStandardContains(query) }
    }

    var body: some View {
        List {
            ForEach(HistoryDay.group(filtered)) { day in
                Section(day.title) {
                    ForEach(day.entries) { entry in
                        NavigationLink(value: LookupTarget(word: entry.word)) {
                            LabeledContent(entry.word) {
                                Text(entry.lastLookedUp, format: .dateTime.hour().minute())
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { modelContext.delete(day.entries[index]) }
                    }
                }
            }
        }
        .overlay {
            if history.isEmpty, !keepsHistory {
                ContentUnavailableView {
                    Label("History Is Off", systemImage: "clock")
                } description: {
                    Text("Turn on history to see the words you look up here.")
                } actions: {
                    Button("Turn On History") { keepsHistory = true }
                        .capsuleButtonStyle(prominent: true)
                }
            } else if history.isEmpty {
                ContentUnavailableView("No History", systemImage: "clock", description: Text("Words you look up appear here."))
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .toolbar {
            if !history.isEmpty { ClearHistoryButton(title: "Clear") }
        }
    }
}

/// One day's lookups, newest first.
struct HistoryDay: Identifiable {
    let day: Date
    fileprivate(set) var entries: [HistoryEntry]

    var id: Date { day }

    /// "Today", "Yesterday", "Monday, November 9", or the full date in an earlier year.
    var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return calendar.isDate(day, equalTo: .now, toGranularity: .year)
            ? day.formatted(.dateTime.weekday(.wide).month(.wide).day())
            : day.formatted(date: .long, time: .omitted)
    }

    /// Groups entries that are already newest first, keeping that order.
    static func group(_ entries: [HistoryEntry], calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.lastLookedUp)
            if days.last?.day == day {
                days[days.count - 1].entries.append(entry)
            } else {
                days.append(HistoryDay(day: day, entries: [entry]))
            }
        }
        return days
    }
}

/// Clears every history entry after confirming. The confirmation is attached to the button, so
/// it appears from it rather than from the middle of the screen.
struct ClearHistoryButton: View {
    var title: LocalizedStringKey = "Clear History"

    @Environment(\.modelContext) private var modelContext
    @State private var isConfirming = false
    @State private var errorMessage: String?

    var body: some View {
        Button(title, role: .destructive) {
            isConfirming = true
        }
        .confirmationDialog("Clear all history?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                clearHistory()
            }
        }
        .alert(
            "Couldn't Clear History",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("Retry", role: .destructive) {
                // Run after SwiftUI's alert dismissal sets the binding to false, so a second
                // failure isn't cleared by dismissal and presents a new alert.
                Task { @MainActor in clearHistory() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func clearHistory() {
        // Save other pending changes first (a word just saved or deleted), so a failed clear
        // rolls back only the history deletion.
        do {
            try modelContext.save()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        do {
            try modelContext.delete(model: HistoryEntry.self)
            try modelContext.save()
        } catch {
            // Undo the deletion so the list matches the store and ClearHistoryButton stays
            // mounted to show this alert.
            modelContext.rollback()
            errorMessage = error.localizedDescription
        }
    }
}
