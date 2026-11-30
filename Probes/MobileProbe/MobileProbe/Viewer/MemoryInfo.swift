import Foundation
import os

/// The app's memory as iOS accounts it for jetsam: `phys_footprint`, plus
/// how much more iOS will let the app use right now.
enum MemoryInfo {
    static var footprintMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    /// 0 in the simulator.
    static var availableMB: Int { Int(os_proc_available_memory() / 1_048_576) }
}
