# AGENTS.md

Words is an offline dictionary for iPhone and iPad, in SwiftUI and SwiftData. It reads
StarDict dictionaries through `DictKit`, a Swift package in this repo. Its only
third-party dependency is ZIPFoundation, whose license ships in the app bundle.

## Targets
- `Words`: the app
- `LookUpExtension`: the share-sheet Look Up action
- `WordsWidget`: the Word of the Day widget
- `Shared/`: code compiled into the app and both extensions
- `DictKit/`: reading, indexing, searching and rendering dictionaries (`DictKit`), the
  views the app and Look Up share (`DictKitUI`), and the `dictkit` command-line tool

## Build and test
```sh
# DictKit runs on the Mac, so its tests take seconds. Put logic there when you can.
swift test --package-path DictKit

# App unit tests
xcodebuild test -project Words.xcodeproj -scheme Words -only-testing:WordsTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
```
- Unit tests use Swift Testing, UI tests use XCTest. CI runs DictKit and the app's unit
  tests on every PR. The UI tests run daily and on demand.
- UI tests launch with `-uitest` (Debug builds only). It seeds a test dictionary into a
  temporary library, fakes downloads and the catalog, and keeps History and Saved in
  memory. `-uitest-empty` starts with no dictionaries, and `-uitest-undo-seconds N` sets
  the Undo window. See `Words/TestSupport/UITestSupport.swift`.
- To run on a device, set your own team. The App Group (`group.org.normalengineering.words`
  in `Shared/SharedConstants.swift` and the three `.entitlements` files) must be one your
  team can use.

## Project file
Folders are synchronized groups, so new files join their folder's target with no
project change. `Shared/` belongs to all three targets. Each target's `Info.plist` is
excluded from its sources in `Words.xcodeproj/project.pbxproj`.
- Don't change `CURRENT_PROJECT_VERSION`. Version changes only touch `MARKETING_VERSION`.

## Code
- Swift 6 with main-actor default isolation. Mark types that extensions or background
  work use `nonisolated`.
- User-facing text lives in each target's `Localizable.xcstrings` (English only). Xcode
  generates them, so don't edit them by hand. After changing text, sync them and commit
  the result:
  ```sh
  xcodebuild -exportLocalizations -project Words.xcodeproj -scheme Words \
    -localizationPath /tmp/words-loc -exportLanguage en
  ```
- Don't name the app in user-facing text. Its Home Screen name is "Dictionary".
- Comments explain why, not what.
- In tests, put `.timeLimit` on tests that wait, and use the fixtures in
  `Words/TestSupport` and `WordsTests/TestSupport` rather than real downloads.
- Don't weaken or delete tests to make them pass. If a test needs to change, say why
  in the PR.
- The catalog is generated: change `scripts/build_catalog.py`, then regenerate
  `Words/Resources/catalog.json` with the command in the README.

## Commits and PRs
- Every PR needs an issue. Link it with `Closes #N`.
- Keep changes to what the issue asks for.
- Commits are authored by the human's account only. Never add an AI as author or
  co-author of a commit, including `Co-authored-by` trailers. Put
  `Co-authored-by: <agent> (<model>)` in the PR description instead.
- Fill in `.github/pull_request_template.md`.
- Changes to the areas under "Hard to reverse" in `.github/CONTRIBUTING.md` must be
  agreed in the issue first.
