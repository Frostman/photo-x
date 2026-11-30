import Metal

enum GPUWait {
    /// Registers the completion handler BEFORE committing, so the wait can't
    /// miss a buffer that finishes immediately, and reports whether the GPU
    /// actually completed the work (a background or out-of-memory failure
    /// must not count as a fast success).
    static func commitAndWait(_ cmd: MTLCommandBuffer) async -> Bool {
        await withCheckedContinuation { continuation in
            cmd.addCompletedHandler { buffer in
                continuation.resume(returning: buffer.status == .completed)
            }
            cmd.commit()
        }
    }
}
