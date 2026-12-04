import Foundation
import os
import UIKit

/// The shareable report: a short plain-text summary for humans, then
/// compact JSON. Built so anyone can paste it into a message: no device
/// name, folder or file names, or paths; volume and folder names are
/// hashed.
struct ProbeReport: Codable, Sendable {
    struct Device: Codable, Sendable {
        var model: String
        var os: String
        var ramGB: Double
        var appMemoryAvailableMB: Int
        var thermal: String
        var build: String
    }

    var kind = "photox-probe-report"
    var version = 1
    var device: Device
    var golden: String?
    var run: RunResult?
    var reopenChecks: [ReopenCheck]
    var driveEvents: [DriveEvent] = []
    var viewer: ViewerSummary?
    /// The one-click benchmark (`QuickBenchmark`), when it's the latest run.
    var benchmark: QuickBenchmark?
    /// Tests 12–14 (`M3Log`), when anything M3 has happened.
    var m3: M3Summary?
    /// The last XMP write test, and the last viewer session's XMP writes.
    var xmpTest: XMPTest.Result?
    var xmpViewer: XMPViewerWrites?
    /// The last "Diagnose folder" (listings, mount, volume facts).
    var folderDiagnostics: FolderDiagnostics?

    nonisolated static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    @MainActor
    static func device() -> Device {
        let thermal = thermalName(ProcessInfo.processInfo.thermalState)
        return Device(
            model: DeviceInfo.modelIdentifier,
            os: DeviceInfo.osVersion,
            ramGB: (Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 * 10).rounded() / 10,
            appMemoryAvailableMB: Int(os_proc_available_memory() / 1_048_576),
            thermal: thermal,
            build: DeviceInfo.appVersion)
    }

    var summary: String {
        var lines = ["PhotoX Probe report v\(version) · \(device.model) · iOS \(device.os) · \(device.build)"]
        lines.append("RAM \(device.ramGB) GB · app memory available \(device.appMemoryAvailableMB) MB · thermal \(device.thermal)")
        if let benchmark { lines += benchmark.summaryLines }
        if let m3 { lines += m3.lines }
        if let folderDiagnostics { lines += folderDiagnostics.lines }
        if let xmpTest { lines += xmpTest.lines }
        if let x = xmpViewer {
            lines.append("Viewer XMP writes: \(x.written) written (p50 \(x.writeMs.p50) ms, max \(x.writeMs.max) ms), \(x.unchanged) unchanged, \(x.failed) FAILED"
                         + (x.flushFallbacks > 0 ? " · F_FULLFSYNC unavailable \(x.flushFallbacks)×" : "")
                         + (x.folderSyncFailures > 0 ? " · folder flush FAILED \(x.folderSyncFailures)×" : "")
                         + (x.reasons.isEmpty ? "" : " · " + x.reasons.joined(separator: "; ")))
        }
        if let run {
            let v = run.volume
            lines.append("Folder \(run.folderHash) · \(v.fsType ?? "?")/\(v.fileSystem ?? "?") · removable \(flag(v.isRemovable)) · internal \(flag(v.isInternal)) · \(run.seconds) s · run #\(run.runNumber) this launch\(run.runNumber > 1 ? " (may be cache-warm)" : "")\(run.interrupted ? " · INTERRUPTED: app left the foreground, timings unreliable" : "")")
            if let l = run.listing {
                lines.append("T3 listing: \(l.files) files (\(l.arw) ARW, \(l.hif) HIF, \(l.jpg) JPG, \(l.xmp) XMP) → \(l.entries) entries\(l.rawOnly > 0 ? ", \(l.rawOnly) RAW-only skipped" : "") in \(l.ms.rounded2) ms")
            }
            if run.cancelled { lines.append("STOPPED before finishing: results below are partial") }
            if let m = run.listingMethods {
                lines.append("T3b listing methods (warm, best of 3): names \(m.namesOnlyMs) ms · URLs+keys \(m.urlsWithKeysMs) ms · enumerator \(m.enumeratorMs) ms · readdir \(m.posixReaddirMs) ms")
            }
            if let x = run.index {
                lines.append("T5/T7 index pass: \(x.perFileMs.n) files, \(x.filesPerSecond)/s · read+locate p50 \(x.readAndLocateMs.p50) p95 \(x.readAndLocateMs.p95) ms · parse p50 \(x.parseMs.p50) ms · thumb decode p50 \(x.thumbDecodeMs.p50) ms (\(x.thumbnailPixels ?? "?"))")
            }
            if let m = run.metadataHIFJPG {
                lines.append("T5 metadata (HIF/JPG): \(m.valuesChecked) values, \(m.mismatches) mismatches\(tags(m)) · no golden for \(m.filesWithoutGolden) files")
            }
            if let m = run.metadataARW {
                lines.append("T5 metadata (ARW): \(m.valuesChecked) values, \(m.mismatches) mismatches\(tags(m)) · no golden for \(m.filesWithoutGolden) files")
            }
            if let p = run.parallelReads {
                let order = ["1", "4", "8", "1-again"]
                let rates = order.compactMap { k in p.filesPerSecond[k].map { "×\(k) \(Int($0))/s" } }
                lines.append("T4b parallel 256 KB header reads (\(p.files) files): " + rates.joined(separator: " · "))
            }
            if let r = run.reads {
                if let p = r.partial256KB, let mb = r.partial256KBMBps {
                    lines.append("T4 partial 256 KB: p50 \(p.p50) ms (\(mb.p50) MB/s)")
                }
                if let f = r.fullARW, let mb = r.fullARWMBps {
                    lines.append("T4 full RAW: p50 \(f.p50) ms, \(mb.p50) MB/s (n=\(f.n))")
                }
                if let f = r.fullHIFJPG, let mb = r.fullHIFJPGMBps {
                    lines.append("T4 full HIF/JPG: p50 \(f.p50) ms, \(mb.p50) MB/s (n=\(f.n))")
                }
                for note in r.notes { lines.append("T4 note: \(note)") }
            }
            if let x = run.xmp {
                lines.append("T6 XMP: \(x.files) sidecars, read p50 \(x.readMs.p50) ms, \(x.compared) compared, \(x.mismatches) mismatches, \(x.missing) missing, \(x.emptyWhereGoldenHasValue) empty-but-expected")
            }
            if run.noCacheFailures > 0 { lines.append("F_NOCACHE failed on \(run.noCacheFailures) files: their reads may be cached") }
            if run.errorCount > 0 { lines.append("Errors: \(run.errorCount) (first \(run.errors.count) in JSON)") }
        }
        if let v = viewer {
            let ended = !v.endedUnexpectedly ? ""
                : (v.endedInBackground ? " · ENDED IN BACKGROUND (iOS closed the suspended app)"
                                       : " · ENDED UNEXPECTEDLY in foreground (likely memory)")
            let when = ISO8601DateFormatter().string(from: v.startedAt)
            lines.append("Viewer · \(when) · \(v.build) · folder \(v.folderHash) · \(v.entries) photos\(ended)\(v.downscaledForGPULimit ? " · DOWNSCALED for GPU texture limit (simulator)" : "")\(v.leftForegroundDuringTest ? " · app left foreground during a test" : "")")
            lines.append("T8 HIF/JPG \(v.hifPixels ?? "?") \(v.hifColorSpace ?? "?"): read+decode \(p(v.hifDecodeMs)) · upload \(p(v.hifUploadMs))")
            lines.append("T8 RAW \(v.rawPixels ?? "?") \(v.rawColorSpace ?? "?"): read+decode \(p(v.rawDecodeMs)) · upload \(p(v.rawUploadMs))")
            for (layout, t) in (v.formats ?? [:]).sorted(by: { $0.key < $1.key }) {
                lines.append("T8b \(layout): decode \(p(t.decodeMs)) · upload \(p(t.uploadMs))")
            }
            if let g = v.gridThumbMs {
                lines.append("Grid thumbnails \(v.gridThumbPixels ?? "?"): \(p(g)) · full-image fallbacks \(v.gridThumbFullDecodes ?? 0)")
            }
            if let c = v.uploadComparison { lines.append(c.summaryLine) }
            lines.append("T8 next photo: prefetched \(p(v.navHitMs)) · not prefetched \(p(v.navMissMs)) · RAW switch \(p(v.rawSwapMs)) · prefetch \(p(v.prefetchMs)) · auto-swaps \(v.autoSwaps)")
            lines.append("T9 memory while browsing (150 ms samples): peak \(v.footprintPeakMB ?? -1) MB, last \(v.footprintLastMB ?? -1) MB · min available \(v.availableMinMB ?? -1) MB · warnings \(v.memoryWarnings)")
            if let c = v.rawComparison {
                func d(_ x: ViewerStats.RawComparison.Decode?) -> String {
                    guard let x else { return "not run" }
                    if let e = x.error { return "failed (\(e))" }
                    let up = (x.uploadMs.map { " + upload \($0) ms" } ?? "") + (x.coldMs.map { " (cold \($0) ms)" } ?? "")
                    return "\(x.pixels.map { "\($0) " } ?? "")\(x.bitsPerComponent.map { "\($0)-bit " } ?? "")\(x.colorSpace ?? "?") in \(x.ms ?? 0) ms\(up), peak +\(x.peakDeltaMB ?? 0) MB"
                }
                lines.append("RAW decoders: ImageIO \(d(c.imageIO)) · Core Image \(d(c.coreImage)) · Core Image direct to GPU \(d(c.coreImageToTexture)) · Core Image lists A1 II: \(c.coreImageListsA1II ? "yes" : "no") (\(c.coreImageSonyModels) Sony ILCE models)")
            }
            if let m = v.memoryTest {
                lines.append("T9b memory limit (\(m.unit ?? "cgimage")s, cache \(v.cacheCapacity ?? 4), entitlement \(m.entitlementRequested ? "requested" : "not requested")): \(m.framesHeld) × \(m.frameMB) MB · footprint peak \(m.footprintPeakMB) MB · available at start \(m.availableAtStartMB) MB, at stop \(m.availableAtStopMB) MB · stopped by \(m.stoppedBy)")
            }
            if let t = v.thermalTest {
                lines.append("T10 thermal \(Int(t.seconds)) s, \(t.decodes) decodes (\(t.stoppedBy)): p50 per 30 s \(t.decodeMsPerWindow.map { "\(Int($0))" }.joined(separator: "/")) ms · \(t.thermalPerWindow.joined(separator: "/"))")
            }
            lines.append("T11 display gamut \(v.displayGamut ?? "?") · EDR headroom \(v.edrHeadroomPotential.map { String(format: "%.1f", $0) } ?? "?")")
            if v.errorCount > 0 { lines.append("Viewer errors: \(v.errorCount) (first \(v.errors.count) in JSON)") }
        }
        if !driveEvents.isEmpty {
            lines.append("T1 drive return: " + driveEvents.map { "\($0.folderHash) \($0.outcome) after \($0.afterSeconds) s" }.joined(separator: ", "))
        }
        if !reopenChecks.isEmpty {
            let recent = reopenChecks.suffix(10).map { "\($0.result)\($0.volumeChanged == true ? "*" : "")\($0.listMs.map { " \($0) ms" } ?? "")" }
            lines.append("T1 reopen checks (last \(recent.count), * = volume identity changed): \(recent.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    /// Summary + compact JSON, ready to paste.
    var pasteText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let json = (try? enc.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return summary + "\n\n```json\n" + json + "\n```\n"
    }

    /// "p50 X ms p95 Y ms (n=N)", or "– (n=0)" when nothing was measured.
    private func p(_ s: Stats) -> String {
        s.n == 0 ? "– (n=0)" : "p50 \(s.p50) ms p95 \(s.p95) ms (n=\(s.n))"
    }

    private func flag(_ b: Bool?) -> String { b.map { $0 ? "yes" : "no" } ?? "?" }

    private func tags(_ c: RunResult.Comparison) -> String {
        guard !c.mismatchesByTag.isEmpty else { return "" }
        return " (" + c.mismatchesByTag.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", ") + ")"
    }
}

/// How long a drive took to come back after a failed reopen (T1).
struct DriveEvent: Codable, Sendable {
    let folderHash: String
    /// "back", "gave-up" (5 min) or "stopped" (Close)
    let outcome: String
    let afterSeconds: Int
    let attempts: Int
}

private extension Double {
    var rounded2: Double { (self * 100).rounded() / 100 }
}

/// Saved reports live in the app's Documents (visible in Files → On My
/// iPhone/iPad → PhotoX Probe), never next to the photos.
enum ReportStore {
    static var directory: URL {
        let dir = URL.documentsDirectory.appending(path: "Reports", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    static func save(_ report: ProbeReport) -> URL? {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let url = directory.appending(path: "probe-\(f.string(from: .now)).txt")
        do {
            try report.pasteText.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
