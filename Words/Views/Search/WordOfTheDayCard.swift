import DictKit
import DictKitUI
import SwiftData
import SwiftUI

/// The Search landing page's Word of the Day: the date, the word, its pronunciation and a short
/// definition, with Pronounce, Save and Share on the card and Shuffle in its More menu. Tap it
/// for the full entry.
///
/// A content card on a plain background, not Liquid Glass: glass is for controls and navigation
/// floating above content.
struct WordOfTheDayCard: View {
    let word: WordOfTheDay
    let onShuffle: () -> Void

    @Environment(\.modelContext) private var modelContext
    @AppStorage(AppSettings.showsWordOfTheDay) private var showsWordOfTheDay = true
    @AppStorage(AppSettings.wordOfTheDayHiddenDay) private var hiddenDay = ""
    @Query private var saved: [SavedWord]
    private let pronouncer = Pronouncer.shared

    /// "2026-11-12" for today, in the user's calendar.
    static var todayKey: String { dayKey(for: .now) }

    static func dayKey(for date: Date) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private var isSaved: Bool { saved.contains { $0.word == word.word } }
    private var canPronounce: Bool { pronouncer.canPronounce(language: word.languages.from) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            NavigationLink(value: LookupTarget(word: word.word)) { details }
                .buttonStyle(.plain)
                .contextMenu {
                    if canPronounce { pronounceButton }
                    saveButton
                    shareLink
                    shuffleButton
                    Divider()
                    hideButtons
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Word of the Day: \(word.word). \(word.summary)")
                .accessibilityHint("Opens the full entry")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("wordOfTheDay")
            actions
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Word of the Day")
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.tint)
                Spacer(minLength: 8)
                Text(.now, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(word.word)
                .font(.largeTitle.bold())
                .fontDesign(.serif)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.top, 4)
            if let pronunciation = word.pronunciation {
                Text(pronunciation)
                    .foregroundStyle(.secondary)
            }
            Text(word.summary)
                .lineLimit(4)
                .padding(.top, 4)
            Text("From \(word.dictionaryName)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if canPronounce { pronounceButton }
            saveButton
                .accessibilityIdentifier("wordOfTheDay.save")
            shareLink
            Spacer(minLength: 0)
            Menu {
                shuffleButton
                Divider()
                hideButtons
            } label: {
                Label("More", systemImage: Symbols.more)
            }
            .accessibilityIdentifier("wordOfTheDay.more")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    private var pronounceButton: some View {
        Button {
            pronouncer.pronounce(word.word, language: word.languages.from)
        } label: {
            Label("Pronounce", systemImage: "speaker.wave.2")
        }
    }

    private var saveButton: some View {
        Button {
            SavedWord.toggle(word.word, definition: word.definition, in: modelContext)
        } label: {
            Label(isSaved ? "Remove from Saved" : "Save", systemImage: isSaved ? "star.fill" : "star")
        }
    }

    private var shareLink: some View {
        ShareLink(item: "\(word.word)\n\n\(word.summary)") {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }

    private var shuffleButton: some View {
        Button(action: onShuffle) {
            Label("Shuffle", systemImage: "shuffle")
        }
        .accessibilityIdentifier("wordOfTheDay.shuffle")
    }

    @ViewBuilder
    private var hideButtons: some View {
        Button {
            hiddenDay = Self.todayKey
        } label: {
            Label("Hide for Today", systemImage: "eye.slash")
        }
        Button {
            showsWordOfTheDay = false
        } label: {
            Label("Turn Off Word of the Day", systemImage: "xmark.circle")
        }
    }
}
