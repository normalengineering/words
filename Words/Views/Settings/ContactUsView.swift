import SwiftUI

struct ContactUsView: View {
    var body: some View {
        List {
            Section {
                Text("Since we collect no data, contacting us is the only way to share suggestions, give feedback or report a bug. We appreciate your feedback!")
                    .font(.callout)
            }

            Section("Email") {
                Link(destination: AppLinks.contact) {
                    Label(AppLinks.contactEmail, systemImage: "envelope.fill")
                }
                .accessibilityIdentifier("contact.emailLink")
            }
        }
        .navigationTitle("Contact Us")
        .navigationBarTitleDisplayMode(.inline)
    }
}
