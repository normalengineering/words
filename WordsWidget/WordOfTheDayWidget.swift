import AppIntents
import SwiftUI
import WidgetKit

/// Today's word on the Home Screen, the Lock Screen and in StandBy: the same word as the card
/// in Search, a new one at midnight, and Shuffle on the larger sizes.
@main
struct WordOfTheDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WordOfTheDayState.widgetKind, provider: WordOfTheDayProvider()) { entry in
            WordOfTheDayWidgetView(entry: entry)
        }
        .configurationDisplayName("Word of the Day")
        .description("A new word every day from your top dictionary.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

struct WordOfTheDayWidgetView: View {
    let entry: WordOfTheDayEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let word = entry.word {
                content(for: word)
                    .widgetURL(DeepLink.lookUp(word.text).url)
            } else {
                noDictionaries
            }
        }
        .containerBackground(.background, for: .widget)
    }

    @ViewBuilder
    private func content(for word: WordOfTheDayEntry.Word) -> some View {
        switch family {
        case .accessoryInline:
            Label(word.text, systemImage: "character.book.closed")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(word.text)
                    .font(.headline)
                    .widgetAccentable()
                Text(word.summary)
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    caption
                    Spacer(minLength: 8)
                    if family != .systemSmall {
                        shuffleButton
                    }
                }
                details(for: word)
                Spacer(minLength: 0)
                if family == .systemLarge {
                    Text("From \(word.dictionaryName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// Like the card in Search: the word in serif, then its pronunciation and a short definition.
    private func details(for word: WordOfTheDayEntry.Word) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(word.text)
                .font(family == .systemSmall ? .title2.bold() : .title.bold())
                .fontDesign(.serif)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let pronunciation = word.pronunciation {
                Text(pronunciation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // Read out letter by letter, so VoiceOver skips it, like on the card.
                    .accessibilityHidden(true)
            }
            Text(word.summary)
                .font(family == .systemSmall ? .footnote : .subheadline)
                .padding(.top, 2)
        }
        .accessibilityElement(children: .combine)
        // Dimmed while Shuffle picks the next word.
        .invalidatableContent()
    }

    private var caption: some View {
        Text("Word of the Day")
            .font((family == .systemSmall ? Font.caption2 : .caption).weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.tint)
            .widgetAccentable()
    }

    private var shuffleButton: some View {
        Button(intent: ShuffleWordOfTheDayIntent()) {
            Label("Shuffle", systemImage: "shuffle")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.small)
    }

    @ViewBuilder
    private var noDictionaries: some View {
        switch family {
        case .accessoryInline:
            Text("No Dictionaries")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text("Word of the Day")
                    .font(.headline)
                Text("Add or turn on a dictionary.")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                caption
                Spacer(minLength: 0)
                Text("No Dictionaries")
                    .font(.headline)
                Text("Add or turn on a dictionary to get a new word every day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

#Preview(as: .systemMedium) {
    WordOfTheDayWidget()
} timeline: {
    WordOfTheDayEntry(date: .now, word: .sample)
    WordOfTheDayEntry(date: .now, word: nil)
}
