import DictKitUI
import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettings.showsKeyboardOnLaunch) private var showsKeyboardOnLaunch = false
    @AppStorage(AppSettings.keepsHistory) private var keepsHistory = true
    @AppStorage(AppSettings.showsWordOfTheDay) private var showsWordOfTheDay = true

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? "1"))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Search") {
                    Toggle("Word of the Day", isOn: $showsWordOfTheDay)
                        .accessibilityIdentifier("settings.wordOfTheDay")
                    Toggle("Show Keyboard on Launch", isOn: $showsKeyboardOnLaunch)
                    Toggle("Keep History", isOn: $keepsHistory)
                    ClearHistoryButton()
                }

                Section("About") {
                    Link(destination: AppLinks.sourceCode) {
                        Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Link(destination: AppLinks.contact) {
                        Label("Contact Us", systemImage: "envelope")
                    }
                    NavigationLink {
                        AcknowledgementsView()
                    } label: {
                        Label("Acknowledgements", systemImage: "doc.text")
                    }
                    LabeledContent("Version", value: version)
                }

                Section {} footer: {
                    Text("No accounts. No analytics. No tracking. Your dictionaries, history and saved words stay on this device. The only network requests are the dictionary list, the downloads you start and the pages you open, like Wiktionary.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    CloseButton()
                }
            }
        }
    }
}
