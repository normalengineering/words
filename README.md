# Words

An offline dictionary for iPhone and iPad. Download Wiktionary and hundreds of other free dictionaries, or bring your own StarDict dictionaries. Open source and privacy-focused. No accounts, subscriptions, paywalls or tracking.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/screenshots/home-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset=".github/screenshots/home-light.webp">
    <img src=".github/screenshots/home-light.webp" width="18.5%" alt="Search home screen with Word of the Day card">
  </picture>&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/screenshots/search-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset=".github/screenshots/search-light.webp">
    <img src=".github/screenshots/search-light.webp" width="18.5%" alt="Instant search across English and Spanish dictionaries as you type">
  </picture>&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/screenshots/entry-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset=".github/screenshots/entry-light.webp">
    <img src=".github/screenshots/entry-light.webp" width="18.5%" alt="Definition of serendipity with pronunciation, numbered senses, synonyms, usage note and etymology">
  </picture>&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/screenshots/saved-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset=".github/screenshots/saved-light.webp">
    <img src=".github/screenshots/saved-light.webp" width="18.5%" alt="Saved words and history across English, Japanese, Spanish and French">
  </picture>&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/screenshots/library-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset=".github/screenshots/library-light.webp">
    <img src=".github/screenshots/library-light.webp" width="18.5%" alt="Dictionary library with Wiktionary, JMdict and StarDict import from Files">
  </picture>
</p>

## Features

### Many dictionaries, one search

Install as many dictionaries as you like and search them all at once. Results appear as you type, ignoring case and accents ("cafe" finds "café"), and include alternate spellings. Drag dictionaries into the order you want results in, switch them off, or remove one with a swipe (with Undo).

### Wiktionary and free dictionaries

Get Dictionaries lists about 1,100 free dictionaries in over 300 languages: Wiktionary (via reader.dict, WikDict and Vuizur's Wiktionary dictionaries), FreeDict and more. Suggestions match your device languages, and on first launch one tap downloads Wiktionary in your language. Downloads continue in the background, and big ones ask before using cellular data.

### Word of the Day

A word from your top dictionary each day, at the top of Search, with its pronunciation and a short definition. Tap it to read the entry, or save or share it right from the card. Shuffle for another word, hide it for the day, or turn it off in Settings. The widget shows the same word on the Home Screen, the Lock Screen and in StandBy, with Shuffle on the larger sizes.

### Saved and History

Tap the star on any word to keep it in Saved. History, in the same tab, lists every word you look up, by day. Your most recent lookups also appear under the search field when you tap it.

### Bring your own

Import StarDict dictionaries (`.ifo`, `.idx`, `.dict.dz`, `.syn`, `res/`) as files, folders, or `.zip`, `.tar.gz` and `.tar.xz` archives. You can also drop them into the app's folder in the Files app.

### Easy lookup

- **From any app:** select a word, tap Share, then Look Up.
- **Siri and Shortcuts:** Look Up Word and Get Definition actions, which you can also put on the Action button.
- **Links:** `words://lookup?word=serendipity` from reading apps and automations.
- **Inside definitions:** tap linked words, or select any word and tap Define.
- **Inflected forms:** "running" finds "run".

### Native

Built with standard iOS components: Dynamic Type, Dark Mode, VoiceOver and pronunciation with on-device voices. On iOS 26 and later it uses Liquid Glass. It runs on iOS 17 and later.

## Privacy

No accounts. No analytics. No tracking. Dictionaries, history and saved words stay on your device. The only network requests are the dictionary list, the downloads you start and the pages you open, like Wiktionary. Definitions render with JavaScript off and remote content blocked.

## Project layout

| Path | What it is |
| --- | --- |
| `DictKit/` | Swift package with no UI code: StarDict reader, dictzip, archive extraction (ZIPFoundation for zip), SQLite headword index, search engine, HTML rendering. `DictKitUI` holds the views the app and the Look Up extension share: the entry page, its web view and pronunciation. |
| `Words/` | The SwiftUI app. |
| `LookUpExtension/` | The share-sheet Look Up action. It reads the same library through the App Group. |
| `WordsWidget/` | The Word of the Day widget. It reads the same library and shuffle through the App Group. |
| `Shared/` | Code compiled into the app and its extensions. |
| `WordsTests/`, `WordsUITests/` | App unit tests, and UI tests that run against a seeded test dictionary (`-uitest`). |
| `scripts/build_catalog.py` | Builds `Words/Resources/catalog.json` from FreeDict, WikDict, reader.dict and Vuizur's Wiktionary dictionaries. |

Adding a dictionary format means adding one `DictionaryFormat` conformer in `DictKit/Sources/DictKit/Formats`. Indexing, search and rendering stay the same.

## Development

Requires Xcode 27.

```sh
# DictKit tests run on the Mac in seconds
cd DictKit && swift test

# Large-dictionary performance check
DICTKIT_PERF=1 swift test -c release --filter PerformanceTests

# Try real dictionaries from the command line
swift run dictkit install ~/Downloads/some-dictionary.tar.gz
swift run dictkit search hous
swift run dictkit define house

# App unit tests (drop -only-testing to include the UI tests)
cd ..
xcodebuild test -project Words.xcodeproj -scheme Words -only-testing:WordsTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# Refresh the dictionary list
GITHUB_TOKEN=$(gh auth token) python3 -I scripts/build_catalog.py --output Words/Resources/catalog.json
```

CI runs the DictKit and app unit tests on pull requests and on `main`. The UI tests run daily and on demand from the Actions tab.

The app also downloads the catalog from this repository's `main` branch, so new dictionaries appear without an app update.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](.github/CONTRIBUTING.md), and report security issues privately as described in [SECURITY.md](.github/SECURITY.md).

## License

MIT. Words uses [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) (MIT), whose license ships in the app bundle. Dictionaries are downloaded from their publishers and keep their own licenses, shown in each dictionary's details.
