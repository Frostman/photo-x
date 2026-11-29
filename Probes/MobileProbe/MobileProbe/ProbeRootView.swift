import SwiftUI

/// M0 placeholder shell. Shows which device and size class the probe is
/// running in, so the simulator smoke test (and the first TestFlight
/// build) prove the app launches on every target device. The real
/// layout, benchmark runner and report arrive in M1–M3.
struct ProbeRootView: View {
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Model", value: DeviceInfo.modelIdentifier)
                    LabeledContent("OS", value: DeviceInfo.osVersion)
                    LabeledContent("RAM", value: DeviceInfo.physicalMemory)
                    LabeledContent("Size class", value: "\(describe(hSize)) × \(describe(vSize))")
                }
                .accessibilityIdentifier("probe.device")
                Section("Build") {
                    LabeledContent("Version", value: DeviceInfo.appVersion)
                }
            }
            .navigationTitle("PhotoX Probe")
        }
    }

    private func describe(_ s: UserInterfaceSizeClass?) -> String {
        switch s {
        case .compact: return "compact"
        case .regular: return "regular"
        default: return "unknown"
        }
    }
}

/// Device facts that are safe to put in a shared report: the hardware
/// model identifier (e.g. `iPhone18,2`), never the user-set device name.
enum DeviceInfo {
    static var modelIdentifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(sim) (simulator)"
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var physicalMemory: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory),
            countStyle: .memory)
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let describe = info?["GitDescribe"] as? String ?? "?"
        return "\(short) (\(build)) · \(describe)"
    }
}
