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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if let word = entry.word {
                content(for: word)
                    .widgetURL(DeepLink.lookUp(word.text).url)
            } else {
                noDictionaries
            }
        }
        .dynamicTypeSize(...maxDynamicTypeSize)
        .containerBackground(.background, for: .widget)
    }

    /// Fixed-size widgets can't scroll, so cap Dynamic Type where text would otherwise clip.
    private var maxDynamicTypeSize: DynamicTypeSize {
        family == .systemLarge ? .accessibility2 : .accessibility1
    }

    @ViewBuilder
    private func content(for word: WordOfTheDayEntry.Word) -> some View {
        switch family {
        case .accessoryInline:
            Label(word.text, systemImage: "character.book.closed")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                headword(word.text, font: .headline)
                    .widgetAccentable()
                Text(word.summary)
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
                header
                details(for: word)
                Spacer(minLength: 0)
                if family == .systemLarge {
                    Text("From \(word.dictionaryName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var header: some View {
        if family == .systemSmall {
            caption
        } else {
            HStack {
                caption
                Spacer(minLength: 8)
                shuffleButton
            }
        }
    }

    /// Like the card in Search: the word in serif, then its pronunciation and a short definition.
    private func details(for word: WordOfTheDayEntry.Word) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            headword(
                word.text,
                font: family == .systemSmall ? .title2.bold() : .title.bold(),
                design: .serif
            )
            if let pronunciation = word.pronunciation,
               family == .systemLarge || !dynamicTypeSize.isAccessibilitySize {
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

    /// Keeps the full word on one line across small widgets, Lock Screen and larger text sizes;
    /// `fixedSize(vertical:)` stops the summary below from squeezing the word down vertically.
    private func headword(_ text: String, font: Font, design: Font.Design? = nil) -> some View {
        Text(text)
            .font(font)
            .fontDesign(design)
            .lineLimit(1)
            .allowsTightening(true)
            .minimumScaleFactor(0.3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var caption: some View {
        Text("Word of the Day")
            .font((family == .systemSmall ? Font.caption2 : .caption).weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.tint)
            .lineLimit(1)
            .allowsTightening(true)
            .minimumScaleFactor(0.5)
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
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.5)
                    .fixedSize(horizontal: false, vertical: true)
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
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.5)
                    .fixedSize(horizontal: false, vertical: true)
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
