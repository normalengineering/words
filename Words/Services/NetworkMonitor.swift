import Network
import Observation

/// Whether the current connection is cellular/expensive or in Low Data Mode, so large downloads
/// can ask first, as the App Store does.
@MainActor
@Observable
final class NetworkMonitor {
    private(set) var isExpensive = false
    private(set) var isConstrained = false

    /// Follows network changes until the calling task is cancelled. Run it from a view's `task`.
    func monitor() async {
        for await path in NWPathMonitor() {
            isExpensive = path.isExpensive
            isConstrained = path.isConstrained
        }
    }

    /// Downloads this big ask before using cellular data.
    static let cellularPromptThreshold: Int64 = 200_000_000

    func shouldAsk(beforeDownloading size: Int64?) -> Bool {
        isConstrained || (isExpensive && (size ?? 0) > Self.cellularPromptThreshold)
    }
}
