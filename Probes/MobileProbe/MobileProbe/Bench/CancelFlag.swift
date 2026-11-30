import Foundation

/// Thread-safe "stop now" flag shared between the UI and a running
/// benchmark. The runner checks it between files and between read chunks,
/// so a Close or cancel takes effect within one file read.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
