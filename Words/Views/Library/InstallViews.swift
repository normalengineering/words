import SwiftUI

/// A download or import in progress, in the Library list.
struct InstallRow: View {
    @Environment(LibraryService.self) private var library
    let install: LibraryService.Install

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(install.title)
                InstallStatusLabel(phase: install.phase, waitsForWiFi: install.waitsForWiFi)
            }
            Spacer()
            switch install.phase {
            case .downloading, .installing:
                Button {
                    library.cancel(install.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .tapArea(outset: 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            case .failed:
                if let entry = install.catalogEntry {
                    GetButton(entry: entry) { Text("Retry") }
                        .capsuleButtonStyle()
                        .controlSize(.small)
                }
                Button("Dismiss") { library.dismissInstall(install.id) }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
            }
        }
    }
}

struct InstallStatusLabel: View {
    let phase: LibraryService.Phase
    var waitsForWiFi = false

    var body: some View {
        switch phase {
        case let .downloading(fraction), let .installing(fraction):
            progress(fraction, title: title(fraction))
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func title(_ fraction: Double?) -> Text {
        let percent = fraction?.formatted(.percent.precision(.fractionLength(0)))
        return switch (phase, percent) {
        case (.downloading, nil) where waitsForWiFi: Text("Waiting for Wi‑Fi")
        case let (.downloading, percent?): Text("Downloading \(percent)")
        case (.downloading, nil): Text("Downloading…")
        case let (_, percent?): Text("Building index \(percent)")
        case (_, nil): Text("Building index…")
        }
    }

    private func progress(_ fraction: Double?, title: Text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView(value: 0).opacity(0.4)
            }
            title
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// Shown above the tab bar while dictionaries install (iOS 26.1+). Takes only active installs:
/// failed ones wait in the Library list, with Retry.
struct InstallAccessoryView: View {
    @Environment(NavigationCoordinator.self) private var navigation
    let installs: [LibraryService.Install]

    var body: some View {
        Button {
            navigation.selectedTab = .library
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                Group {
                    if installs.count == 1 {
                        Text(installs[0].title)
                    } else {
                        Text("Installing \(installs.count) Dictionaries")
                    }
                }
                .lineLimit(1)
                Spacer()
                if let fraction = installs.first.flatMap(\.fraction) {
                    ProgressView(value: fraction)
                        .frame(width: 60)
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal)
        }
        .buttonStyle(.plain)
    }
}

extension LibraryService.Install {
    /// Downloading or installing, not failed.
    var isActive: Bool {
        if case .failed = phase { false } else { true }
    }

    var fraction: Double? {
        switch phase {
        case let .downloading(fraction), let .installing(fraction): fraction
        case .failed: nil
        }
    }
}
