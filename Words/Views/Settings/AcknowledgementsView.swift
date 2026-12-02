import SwiftUI

/// Third-party code in the app, with the license notices those licenses require it to include.
struct AcknowledgementsView: View {
    /// Each one's license is bundled as "<name>-LICENSE.txt".
    private let packages = ["ZIPFoundation"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(packages, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: name)
                            .font(.headline)
                        Text(verbatim: Self.license(for: name))
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func license(for name: String) -> String {
        guard let url = Bundle.main.url(forResource: "\(name)-LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }
}
