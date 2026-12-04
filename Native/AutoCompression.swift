import Foundation

struct VideoPlan {
    let codec: String
    let crf: Int
    let pixel: String
    let hdr: Bool
    let dolby: Bool
    let stream: [String: Any]
    var isHEVC: Bool { codec == "libx265" }
    func arguments(_ index: Int, noBFrames: Bool = false) -> [String] {
        let n = ":v:\(index)"
        if codec == "copy" { return ["-c\(n)", "copy"] }
        var args = ["-c\(n)", codec, "-crf\(n)", String(crf), "-preset\(n)", "slow", "-b\(n)", "0", "-pix_fmt\(n)", pixel, "-fps_mode\(n)", "passthrough", "-enc_time_base\(n)", "demux"]
        if isHEVC { args += ["-tag\(n)", "hvc1", "-profile\(n)", pixel.contains("10") ? "main10" : "main"] }
        if noBFrames { args += ["-bf\(n)", "0"] }
        let options = [("color_range", "color_range"), ("color_space", "colorspace"), ("color_transfer", "color_trc"), ("color_primaries", "color_primaries")]
        for (key, option) in options {
            let value = AutoCompression.text(stream, key)
            if !value.isEmpty && value != "unknown" && value != "N/A" && value != "gbr" { args += ["-\(option)\(n)", value] }
        }
        let range = AutoCompression.text(stream, "color_range")
        if range == "pc" || range == "tv" {
            args += ["-bsf\(n)", "\(isHEVC ? "hevc" : "h264")_metadata=video_full_range_flag=\(range == "pc" ? 1 : 0)"]
        }
        let field = AutoCompression.text(stream, "field_order")
        if isHEVC {
            var params = ["log-level=error", "pools=4", "frame-threads=2"]
            if hdr { params += ["repeat-headers=1"] }
            if AutoCompression.text(stream, "color_transfer") == "smpte2084" { params += ["hdr10=1", "hdr10-opt=1"] }
            if range == "pc" { params += ["range=full"] }
            let side = stream["side_data_list"] as? [[String: Any]] ?? []
            for data in side {
                let type = AutoCompression.text(data, "side_data_type").lowercased()
                if type.contains("mastering display") {
                    func scaled(_ name: String, _ scale: Double) -> String { String(Int((AutoCompression.number(data, name) * scale).rounded())) }
                    params.append("master-display=G(\(scaled("green_x", 50000)),\(scaled("green_y", 50000)))B(\(scaled("blue_x", 50000)),\(scaled("blue_y", 50000)))R(\(scaled("red_x", 50000)),\(scaled("red_y", 50000)))WP(\(scaled("white_point_x", 50000)),\(scaled("white_point_y", 50000)))L(\(scaled("max_luminance", 10000)),\(scaled("min_luminance", 10000)))")
                }
                if type.contains("content light") { params.append("max-cll=\(Int(AutoCompression.number(data, "max_content"))),\(Int(AutoCompression.number(data, "max_average")))") }
            }
            if ["tt", "bb", "tb", "bt"].contains(field) { params.append("interlace=\(["tt", "bt"].contains(field) ? "tff" : "bff")") }
            args += ["-x265-params\(n)", params.joined(separator: ":")]
            if dolby { args += ["-dolbyvision\(n)", "1"] }
        } else if ["tt", "bb", "tb", "bt"].contains(field) {
            args += ["-flags\(n)", "+ilme+ildct", "-x264-params\(n)", ["tt", "bt"].contains(field) ? "tff=1" : "bff=1"]
        }
        return args
    }
}

enum AutoCompression {
    static func text(_ data: [String: Any], _ key: String) -> String { data[key].map { String(describing: $0) } ?? "" }
    static func number(_ data: [String: Any], _ key: String) -> Double {
        let s = text(data, key), p = s.split(separator: "/")
        if p.count == 2, let n = Double(p[0]), let d = Double(p[1]), d != 0 { return n / d }
        return Double(s) ?? 0
    }
    static func plans(_ stream: [String: Any]) throws -> [VideoPlan] {
        let pixel = text(stream, "pix_fmt"), transfer = text(stream, "color_transfer")
        if pixel.hasPrefix("yuva") || pixel.hasPrefix("gbrap") || ["rgba", "bgra", "argb", "abgr", "ya8", "ya16le"].contains(pixel) || (stream["tags"] as? [String: Any])?["alpha_mode"] != nil {
            return [VideoPlan(codec: "copy", crf: 0, pixel: pixel, hdr: false, dolby: false, stream: stream)]
        }
        let side = stream["side_data_list"] as? [[String: Any]] ?? []
        if side.contains(where: { text($0, "side_data_type").lowercased().contains("smpte2094") }) {
            return [VideoPlan(codec: "copy", crf: 0, pixel: pixel, hdr: true, dolby: false, stream: stream)]
        }
        let dolby = side.contains { text($0, "side_data_type").lowercased().contains("dovi") }
        let hdr = dolby || ["smpte2084", "arib-std-b67"].contains(transfer) || side.contains { text($0, "side_data_type").lowercased().contains("mastering display") }
        let depth = Int(text(stream, "bits_per_raw_sample")) ?? (pixel.contains("10") || pixel.contains("12") || pixel.contains("16") && pixel != "nv16" ? 10 : 8)
        let high = depth > 8 || pixel.contains("10") || pixel.contains("12") || pixel.contains("16") && pixel != "nv16" || hdr
        if number(stream, "width").truncatingRemainder(dividingBy: 2) != 0 || number(stream, "height").truncatingRemainder(dividingBy: 2) != 0 { throw Failure(message: "Odd dimensions cannot be preserved in compatible H.264/HEVC. Original unchanged.") }
        let outputPixel = high ? "yuv420p10le" : text(stream, "color_range") == "pc" ? "yuvj420p" : "yuv420p"
        func make(_ codec: String, _ crf: Int) -> VideoPlan { VideoPlan(codec: codec, crf: crf, pixel: outputPixel, hdr: hdr, dolby: dolby, stream: stream) }
        // Reference quality: the user's accepted Ironclad preset, or a conservative Main10 encode.
        if high { return [make("libx265", 23), make("libx265", 26)] }
        return [make("libx264", 24), make("libx265", 27), make("libx265", 24)]
    }

    static func choose(_ source: URL, stream: [String: Any], index: Int, duration: Double,
                       folder: URL, run: (String, [String], Bool) throws -> Data,
                       progress: (Double) -> Void, cancelled: () -> Bool) throws -> VideoPlan {
        let candidates = try plans(stream)
        guard duration > 0.3, candidates[0].codec != "copy", !candidates[0].dolby, !["tt", "bb", "tb", "bt"].contains(text(stream, "field_order")) else { return candidates[0] }
        let length = min(1.0, duration)
        let positions = duration > 30 ? [duration * 0.10, duration * 0.50, min(duration - length, duration * 0.85)] : duration > 5 ? [duration * 0.15, min(duration - length, duration * 0.70)] : [0]
        var references: [URL] = []
        for (n, position) in positions.enumerated() {
            if cancelled() { throw Failure(message: "Cancelled.") }
            let clip = folder.appendingPathComponent("reference-\(index)-\(n).nut")
            _ = try run("ffmpeg", ["-v", "error", "-nostdin", "-n", "-noautorotate", "-ss", String(position), "-i", source.path, "-t", String(length), "-map", "0:v:\(index)", "-an", "-c:v", "ffv1", "-level", "3", "-pix_fmt", candidates[0].pixel, "-fps_mode", "passthrough", "-enc_time_base", "demux", "-f", "nut", clip.path], false)
            references.append(clip)
        }
        struct Trial { let plan: VideoPlan; let bytes: Int64; let scores: [Double]; let lows: [Double] }
        var trials: [Trial] = []
        for (c, plan) in candidates.enumerated() {
            var bytes: Int64 = 0, scores: [Double] = [], lows: [Double] = []
            do {
                for (n, reference) in references.enumerated() {
                    if cancelled() { throw Failure(message: "Cancelled.") }
                    progress((Double(c) + Double(n) / Double(references.count)) / Double(candidates.count))
                    let out = folder.appendingPathComponent("trial-\(index)-\(c)-\(n).mov")
                    _ = try run("ffmpeg", ["-v", "error", "-nostdin", "-n", "-i", reference.path, "-map", "0:v:0", "-an"] + plan.arguments(0) + ["-movflags", "+faststart", "-f", "mov", out.path], false)
                    let values = try run("ffmpeg", ["-v", "error", "-nostdin", "-i", reference.path, "-i", out.path, "-filter_complex", "[0:v]setpts=PTS-STARTPTS[a];[1:v]setpts=PTS-STARTPTS[b];[a][b]ssim,metadata=mode=print:key=lavfi.ssim.All:file=-", "-an", "-f", "null", "-"], true)
                    let numbers = String(decoding: values, as: UTF8.self).split(separator: "\n").compactMap { line -> Double? in
                        let prefix = "lavfi.ssim.All="; guard line.hasPrefix(prefix) else { return nil }; return Double(line.dropFirst(prefix.count))
                    }.sorted()
                    guard !numbers.isEmpty else { throw Failure(message: "Unable to measure sample quality.") }
                    bytes += fileBytes(out); scores.append(numbers.reduce(0, +) / Double(numbers.count)); lows.append(numbers[min(numbers.count - 1, numbers.count / 10)])
                    try? FileManager.default.removeItem(at: out)
                }
                trials.append(Trial(plan: plan, bytes: bytes, scores: scores, lows: lows))
            } catch {
                if cancelled() { throw error }
                // A missing alternative encoder must not break the accepted reference path.
                if c == 0 { throw error }
            }
        }
        guard let reference = trials.first else { return candidates[0] }
        let suitable = trials.filter { trial in zip(trial.scores, reference.scores).allSatisfy { $0 >= $1 - 0.0015 } && zip(trial.lows, reference.lows).allSatisfy { $0 >= $1 - 0.004 } }
        progress(1)
        return suitable.min(by: { $0.bytes < $1.bytes })?.plan ?? reference.plan
    }
}
