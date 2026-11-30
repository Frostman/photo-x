import CoreGraphics
import CryptoKit
import Foundation
import Metal

/// The one-click benchmark ("Benchmark" next to "Open viewer"), meant for the
/// `sample/` shoot so every run measures the same files:
/// 1. Sample check: a fingerprint of the folder's photo and sidecar names and
///    sizes (the same calculation on the Mac's `sample/` gives the same value),
///    plus how far the folder is from the bundled golden data.
/// 2. Tests 3–7 (`BenchmarkRunner`), run by the caller.
/// 3. The viewer's own decode + upload path (`PreviewDecoder` /
///    `RAWCoreImageDecoder`, then `TextureUpload`) on fixed files: the first
///    files of each kind by name.
/// 4. RAW A/B: the first RAW files decoded and uploaded as 10-bit P3 (the
///    viewer) and as 8-bit sRGB (before Stage 1), alternating which goes
///    first.
/// 5. The upload comparison on the first HIF and the first JPG by name.
/// Read-only like everything else; no file names in the result.
struct QuickBenchmark: Codable, Sendable {
    struct SampleCheck: Codable, Sendable {
        /// HIF/JPG/ARW/XMP files in the folder.
        var files: Int
        /// First 12 hex digits of SHA-256 over the sorted lines
        /// "name<TAB>size<LF>" of those files.
        var fingerprint: String
        /// Golden images missing from the folder.
        var missingFromGolden: Int
        /// Images in the folder the golden data doesn't know.
        var notInGolden: Int
    }

    struct Pipeline: Codable, Sendable {
        /// "HIF", "JPG" or "RAW".
        var kind: String
        var files: Int
        /// Every distinct size, in the order first seen ("8640x5760 / 6000x4000").
        var pixels: String?
        /// How the texture was made (`TextureUpload.Layout.name`, or "redraw").
        var layout: String?
        /// File read + decode.
        var decodeMs: Stats
        /// Texture upload including mipmaps.
        var uploadMs: Stats
        /// Decode + upload of the first file (the one the earlier steps
        /// touched least).
        var firstMs: Double?
        var errors = 0
        /// Simulator only: scaled to the GPU's texture limit first.
        var downscaled = false
    }

    /// One RAW render in the A/B: decode (Core Image render) and upload.
    struct RAWRow: Codable, Sendable {
        var output: RAWCoreImageDecoder.Output
        var layout: String?
        var decodeMs: Stats
        var uploadMs: Stats
        var errors = 0
    }

    var sample: SampleCheck?
    var pipeline: [Pipeline] = []
    var rawComparison: [RAWRow] = []
    var uploadComparisons: [UploadComparison.Result] = []
    var thermalStart: String?
    var thermalEnd: String?
    var seconds = 0
    var cancelled = false
    /// The app left the foreground at some point: timings are unreliable.
    var interrupted = false

    static let pipelineCounts = ["HIF": 8, "JPG": 5, "RAW": 3]
    static let sampleExtensions: Set<String> = ["hif", "heif", "heic", "jpg", "jpeg", "arw", "xmp"]

    // MARK: - Steps

    /// Lists the folder (names and sizes only).
    static func sampleCheck(folder: URL, golden: Golden?) throws -> (SampleCheck, [URL]) {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { sampleExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var lines = ""
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            lines += "\(url.lastPathComponent)\t\(size)\n"
        }
        let digest = SHA256.hash(data: Data(lines.utf8)).map { String(format: "%02x", $0) }.joined()
        let images = Set(urls.map(\.lastPathComponent).filter { !$0.lowercased().hasSuffix(".xmp") })
        let known = Set(golden?.metadata.keys.map { $0 } ?? [])
        let check = SampleCheck(files: urls.count, fingerprint: String(digest.prefix(12)),
                                missingFromGolden: known.subtracting(images).count,
                                notInGolden: golden == nil ? images.count : images.subtracting(known).count)
        return (check, urls)
    }

    static func kind(of url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "hif", "heif", "heic": "HIF"
        case "jpg", "jpeg": "JPG"
        case "arw": "RAW"
        default: nil
        }
    }

    /// Step 3, on the first files of each kind (`urls` sorted by name).
    static func pipeline(_ urls: [URL], cancel: CancelFlag, progress: @escaping @Sendable (String) -> Void) async -> [Pipeline] {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return [] }
        var out: [Pipeline] = []
        for kind in ["HIF", "JPG", "RAW"] {
            let files = Array(urls.filter { Self.kind(of: $0) == kind }.prefix(pipelineCounts[kind] ?? 0))
            guard !files.isEmpty else { continue }
            var row = Pipeline(kind: kind, files: 0, decodeMs: Stats([]), uploadMs: Stats([]))
            var decodes: [Double] = [], uploads: [Double] = []
            var sizes: [String] = []
            for (i, url) in files.enumerated() {
                if cancel.isSet { break }
                progress("Benchmark: \(kind) decode + upload \(i + 1)/\(files.count)…")
                let t0 = CFAbsoluteTimeGetCurrent()
                let decoded: DecodedImage
                do {
                    decoded = kind == "RAW" ? try await RAWCoreImageDecoder().decode(url: url)
                                            : try await PreviewDecoder().decode(url: url)
                } catch {
                    row.errors += 1
                    continue
                }
                let t1 = CFAbsoluteTimeGetCurrent()
                let (image, scaled) = ViewerSession.fitForGPU(decoded.cgImage)
                let uploaded = try? TextureUpload.makeTexture(image, device: device, queue: queue)
                let t2 = CFAbsoluteTimeGetCurrent()
                guard uploaded != nil else {
                    row.errors += 1
                    continue
                }
                row.downscaled = row.downscaled || scaled
                let size = "\(decoded.cgImage.width)x\(decoded.cgImage.height)"
                if !sizes.contains(size) { sizes.append(size) }
                row.pixels = sizes.joined(separator: " / ")
                row.layout = TextureUpload.layout(for: image)?.name ?? "redraw"
                decodes.append((t1 - t0) * 1000)
                uploads.append((t2 - t1) * 1000)
                if i == 0 { row.firstMs = ((t2 - t0) * 100_000).rounded() / 100 }
            }
            row.files = decodes.count
            row.decodeMs = Stats(decodes)
            row.uploadMs = Stats(uploads)
            out.append(row)
        }
        return out
    }

    /// Step 4: each of the first RAW files rendered both ways, alternating
    /// which output goes first so neither always gets the warmer caches.
    static func rawComparison(_ urls: [URL], cancel: CancelFlag,
                              progress: @escaping @Sendable (String) -> Void) async -> [RAWRow] {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return [] }
        let files = Array(urls.filter { Self.kind(of: $0) == "RAW" }.prefix(pipelineCounts["RAW"] ?? 0))
        guard !files.isEmpty else { return [] }
        let outputs = RAWCoreImageDecoder.Output.allCases
        var decodes: [RAWCoreImageDecoder.Output: [Double]] = [:]
        var uploads: [RAWCoreImageDecoder.Output: [Double]] = [:]
        var layouts: [RAWCoreImageDecoder.Output: String] = [:], errors: [RAWCoreImageDecoder.Output: Int] = [:]
        for (i, url) in files.enumerated() {
            for output in i.isMultiple(of: 2) ? outputs : outputs.reversed() {
                if cancel.isSet { break }
                progress("Benchmark: RAW A/B \(i + 1)/\(files.count)…")
                let t0 = CFAbsoluteTimeGetCurrent()
                guard let decoded = try? await RAWCoreImageDecoder(output: output).decode(url: url) else {
                    errors[output, default: 0] += 1
                    continue
                }
                let t1 = CFAbsoluteTimeGetCurrent()
                let (image, _) = ViewerSession.fitForGPU(decoded.cgImage)
                guard (try? TextureUpload.makeTexture(image, device: device, queue: queue)) != nil else {
                    errors[output, default: 0] += 1
                    continue
                }
                let t2 = CFAbsoluteTimeGetCurrent()
                layouts[output] = TextureUpload.layout(for: image)?.name ?? "redraw"
                decodes[output, default: []].append((t1 - t0) * 1000)
                uploads[output, default: []].append((t2 - t1) * 1000)
            }
        }
        return outputs.map {
            RAWRow(output: $0, layout: layouts[$0], decodeMs: Stats(decodes[$0] ?? []),
                   uploadMs: Stats(uploads[$0] ?? []), errors: errors[$0] ?? 0)
        }
    }

    /// Step 5: the upload comparison on the first HIF and the first JPG.
    static func comparisons(_ urls: [URL], cancel: CancelFlag,
                            progress: @escaping @Sendable (String) -> Void) -> [UploadComparison.Result] {
        var out: [UploadComparison.Result] = []
        for kind in ["HIF", "JPG"] {
            guard !cancel.isSet, let url = urls.first(where: { Self.kind(of: $0) == kind }) else { continue }
            progress("Benchmark: \(kind) upload comparison (about 30 s)…")
            out.append(UploadComparison.run(url: url, maxSide: ViewerSession.maxTextureSide,
                                            cancelled: { cancel.isSet }))
        }
        return out
    }

    // MARK: - Report

    var summaryLines: [String] {
        var lines: [String] = []
        let s = sample.map { "sample \($0.fingerprint) (\($0.files) files; vs golden: \($0.missingFromGolden) missing, \($0.notInGolden) unknown)" } ?? "sample not checked"
        lines.append("Benchmark · \(s) · \(seconds) s · thermal \(thermalStart ?? "?") → \(thermalEnd ?? "?")\(cancelled ? " · STOPPED early" : "")\(interrupted ? " · INTERRUPTED: app left the foreground, timings unreliable" : "")")
        for p in pipeline {
            lines.append("Bench \(p.kind) ×\(p.files) \(p.pixels ?? "?") [\(p.layout ?? "?")]: decode p50 \(p.decodeMs.p50) p95 \(p.decodeMs.p95) ms · upload p50 \(p.uploadMs.p50) p95 \(p.uploadMs.p95) ms · first \(p.firstMs.map { "\($0)" } ?? "?") ms\(p.errors > 0 ? " · \(p.errors) errors" : "")\(p.downscaled ? " · downscaled (simulator)" : "")")
        }
        if !rawComparison.isEmpty {
            let rows = rawComparison.map { r in
                let total = ((r.decodeMs.p50 + r.uploadMs.p50) * 100).rounded() / 100
                return "\(r.output.rawValue) [\(r.layout ?? "?")] \(r.decodeMs.p50)+\(r.uploadMs.p50)=\(total) ms (n=\(r.decodeMs.n))"
                    + (r.errors > 0 ? " · \(r.errors) errors" : "")
            }
            lines.append("Bench RAW A/B (decode+upload p50): " + rows.joined(separator: " · "))
        }
        for c in uploadComparisons { lines.append("Bench " + c.summaryLine) }
        return lines
    }
}

extension UploadComparison.Result {
    /// One report line: every path's decode + upload.
    var summaryLine: String {
        func r(_ x: UploadComparison.Row) -> String {
            if let e = x.error, x.totalMs == nil { return "\(x.name) failed (\(e))" }
            let d = x.decodeMs.map { "\(Int($0.rounded()))" } ?? "?", u = x.uploadMs.map { "\(Int($0.rounded()))" } ?? "?"
            let t = x.totalMs.map { "\(Int($0.rounded()))" } ?? "?", f = x.firstMs.map { "\(Int($0.rounded()))" } ?? "?"
            return "\(x.name) [\(x.layout ?? "?")] \(d)+\(u)=\(t) ms (first \(f)) +\(x.peakDeltaMB ?? 0) MB\(x.maxDiff.map { " Δ\($0)" } ?? "")"
        }
        return "Upload comparison \(format ?? "?") \(pixels ?? "?") (decode+upload, median of \(rounds))\(croppedForGPULimit ? " (cropped to GPU limit, simulator)" : ""): "
            + rows.map(r).joined(separator: " · ")
    }
}
