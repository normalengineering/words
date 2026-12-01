import SwiftUI

/// The Search tab's field: always visible (no pull-down), taller than the system search bar,
/// with larger text, in a plain filled capsule.
struct ProminentSearchField: View {
    @Binding var text: String
    let prompt: Text
    var isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(text: $text, prompt: prompt) {
                    Text("Search")
                }
                .font(.title3)
                .focused(isFocused)
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityAddTraits(.isSearchField)
                .accessibilityIdentifier("search.field")
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .tapArea(outset: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Text")
                }
            }
            .padding(.horizontal, 16)
            // A minimum, so the field grows with larger text sizes instead of clipping.
            .frame(minHeight: 50)
            .contentShape(.capsule)
            .onTapGesture { isFocused.wrappedValue = true }
            .background(Color(.secondarySystemFill), in: .capsule)

            if isFocused.wrappedValue {
                Button("Cancel") {
                    text = ""
                    isFocused.wrappedValue = false
                }
                .slideTransition(from: .trailing)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .animation(.snappy, value: isFocused.wrappedValue)
    }
}
