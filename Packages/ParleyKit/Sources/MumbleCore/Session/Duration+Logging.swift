import Foundation

extension Duration {
    private var totalSeconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }

    /// "12.3 s", for logs.
    var logDescription: String { String(format: "%.1f s", totalSeconds) }

    /// "42 ms", for logs.
    var logMilliseconds: String { String(format: "%.0f ms", totalSeconds * 1000) }
}
