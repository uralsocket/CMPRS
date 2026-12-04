import Foundation
import Darwin

// Adaptive encoding uses Ironclad x264 CRF24/slow as its 8-bit quality reference.
// Compatible 4:2:0 output; 10-bit sources remain 10-bit HEVC.
struct JobResult: Codable {
    let input: String
    let status: String
    let output: String?
    let message: String
    let originalBytes: Int64
    let outputBytes: Int64
}

struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { localizedEngineMessage(message) }
}

final class Compressor: @unchecked Sendable {
    let bin: URL
    let outputDirectory: URL?
    private(set) var selectedProfiles: [String] = []
    var allow8Bit = false // Legacy request field; adaptive mode never reduces 10-bit to 8-bit.
    private var analyzing = false
    private var analysisProgress = 0.0
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    var event: (String, Double) -> Void = { _, _ in }
    // An idle limit, not a limit on the duration of an encoding job.
    let probeIdleLimit: TimeInterval
    let encodeIdleLimit: TimeInterval

    init(bin: URL? = nil, probeIdleLimit: TimeInterval = 60, encodeIdleLimit: TimeInterval = 300, outputDirectory: URL? = nil) {
        self.outputDirectory = outputDirectory
        self.bin = bin ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin")
        self.probeIdleLimit = probeIdleLimit
        self.encodeIdleLimit = encodeIdleLimit
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let process = child
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    private func run(_ tool: String, _ args: [String], duration: Double = 0, frameCount: Double = 0, capture: Bool = false) throws -> Data {
        try MemoryProcess.run(binary: bin.appendingPathComponent(tool), arguments: args,
            cancelled: { self.isCancelled }, idleLimit: tool == "ffprobe" ? probeIdleLimit : encodeIdleLimit,
            isProbe: tool == "ffprobe" || capture, duration: duration, frameCount: frameCount,
            childChanged: { process in self.lock.lock(); self.child = process; self.lock.unlock() },
            event: { text, fraction in
                self.event(self.analyzing ? "analyzing" : text, self.analyzing ? self.analysisProgress * 0.12 : tool == "ffmpeg" && !capture ? 0.12 + max(0, fraction) * 0.85 : fraction)
            })
    }

    private func probe(_ url: URL) throws -> [String: Any] {
        let data = try run("ffprobe", ["-v", "error", "-show_streams", "-show_format", "-show_chapters", "-of", "json", url.path])
        guard var info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "Не удалось прочитать параметры файла")
        }
        var all = info["streams"] as? [[String: Any]] ?? []
        var videoIndex = 0
        for index in all.indices where text(all[index], "codec_type") == "video" {
            defer { videoIndex += 1 }
            guard ["smpte2084", "arib-std-b67"].contains(text(all[index], "color_transfer")) else { continue }
            let frames = try run("ffprobe", ["-v", "error", "-read_intervals", "%+#16", "-select_streams", "v:\(videoIndex)", "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", url.path])
            let document = try JSONSerialization.jsonObject(with: frames) as? [String: Any] ?? [:]
            let first = (document["frames"] as? [[String: Any]] ?? []).first ?? [:]
            let hdr = (first["side_data_list"] as? [[String: Any]] ?? []).filter { data in
                let type = text(data, "side_data_type").lowercased()
                return type.contains("mastering display") || type.contains("content light") || type.contains("smpte2094")
            }
            var side = all[index]["side_data_list"] as? [[String: Any]] ?? []
            for value in hdr where !side.contains(where: { text($0, "side_data_type") == text(value, "side_data_type") }) { side.append(value) }
            all[index]["side_data_list"] = side
        }
        info["streams"] = all
        return info
    }

    private func streams(_ info: [String: Any], _ type: String) -> [[String: Any]] {
        (info["streams"] as? [[String: Any]] ?? []).filter { $0["codec_type"] as? String == type }
    }

    private func text(_ stream: [String: Any], _ key: String) -> String {
        guard let v = stream[key] else { return "" }
        return String(describing: v)
    }

    private func bytes(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    private func isCover(_ s: [String: Any]) -> Bool {
        (s["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1
    }

    private func validate(_ source: [String: Any], _ dest: [String: Any], plans: [VideoPlan]) throws {
        let sv = streams(source, "video").filter { !isCover($0) }
        let dv = streams(dest, "video").filter { !isCover($0) }
        guard sv.count == dv.count else { throw Failure(message: "Проверка: изменилось количество видеодорожек") }
        for (index, pair) in zip(sv, dv).enumerated() {
            let (a, b) = pair
            for key in ["width", "height", "sample_aspect_ratio", "color_space", "color_transfer", "color_primaries", "color_range"] {
                let original = text(a, key)
                if !original.isEmpty && original != "unknown" && original != "N/A" && original != text(b, key) {
                    throw Failure(message: "Проверка: параметр \(key) изменился с \(original) на \(text(b, key))")
                }
            }
            func fieldDisplayOrder(_ value: String) -> String {
                if ["tt", "bt"].contains(value) { return "top" }
                if ["bb", "tb"].contains(value) { return "bottom" }
                return value
            }
            let field = text(a, "field_order")
            if !field.isEmpty && field != "unknown" && fieldDisplayOrder(field) != fieldDisplayOrder(text(b, "field_order")) {
                throw Failure(message: "Проверка: изменился порядок отображения полей")
            }
            let originalFrames = Int(text(a, "nb_frames"))
            let outputFrames = Int(text(b, "nb_frames"))
            if let x = originalFrames, let y = outputFrames, x != y {
                throw Failure(message: "Проверка: изменилось число кадров (\(x) → \(y))")
            }
            if let x = Double(text(a, "duration")), let y = Double(text(b, "duration")), abs(x-y) > 0.002 {
                throw Failure(message: "Проверка: изменилась длительность видеодорожки (\(x) → \(y))")
            }
            let sourcePixel = plans[index].pixel
            if text(b, "pix_fmt") != sourcePixel && !(sourcePixel == "rgb24" && text(b, "pix_fmt") == "gbrp") {
                throw Failure(message: "Проверка: изменился пиксельный формат (\(sourcePixel) → \(text(b, "pix_fmt")))")
            }
            func rotation(_ s: [String: Any]) -> Double {
                let side = s["side_data_list"] as? [[String: Any]] ?? []
                return side.compactMap { $0["rotation"] as? NSNumber }.first?.doubleValue ?? 0
            }
            if abs(rotation(a) - rotation(b)) > 0.01 { throw Failure(message: "Проверка: изменилась ориентация видео") }
            if plans[index].dolby {
                let side = b["side_data_list"] as? [[String: Any]] ?? []
                guard side.contains(where: { text($0, "side_data_type").lowercased().contains("dovi") }) else { throw Failure(message: "Dolby Vision metadata was not preserved. Original unchanged.") }
            }
            let sourceSide = a["side_data_list"] as? [[String: Any]] ?? []
            let destSide = b["side_data_list"] as? [[String: Any]] ?? []
            for data in sourceSide where ["Mastering display metadata", "Content light level metadata"].contains(text(data, "side_data_type")) {
                guard let same = destSide.first(where: { text($0, "side_data_type") == text(data, "side_data_type") }) else { throw Failure(message: "HDR metadata was not preserved. Original unchanged.") }
                for key in data.keys where key != "side_data_type" { if text(data, key) != text(same, key) { throw Failure(message: "HDR metadata was not preserved. Original unchanged.") } }
            }
        }
        let sa = streams(source, "audio"), da = streams(dest, "audio")
        if sa.count != da.count { throw Failure(message: "Проверка: изменилось количество аудиодорожек") }
        for (a, b) in zip(sa, da) {
            for key in ["sample_rate", "channels"] where text(a, key) != text(b, key) {
                throw Failure(message: "Проверка: изменился параметр аудио \(key)")
            }
        }
        if streams(source, "subtitle").count != streams(dest, "subtitle").count {
            throw Failure(message: "Проверка: изменилось количество дорожек субтитров")
        }
    }

    func compress(_ input: String) -> JobResult {
        let url = URL(fileURLWithPath: input).standardizedFileURL
        let originalSize = bytes(url)
        let folder = outputDirectory ?? url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".CMPRS-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            if isCancelled { throw Failure(message: "Отменено") }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                throw Failure(message: "Это не обычный файл")
            }
            event("Проверка исходника…", -1)
            let source = try probe(url)
            let video = streams(source, "video")
            guard video.contains(where: { !isCover($0) }) else { throw Failure(message: "В файле нет видео") }
            let format = source["format"] as? [String: Any] ?? [:]
            let duration = Double(text(format, "duration")) ?? 0
            let mainVideo = video.first { !isCover($0) } ?? [:]
            let frameCount = Double(text(mainVideo, "nb_frames")) ?? 0
            let sampleFolder = FileManager.default.temporaryDirectory.appendingPathComponent("CMPRS-analysis-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: sampleFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: sampleFolder) }
            let actualVideos = video.filter { !isCover($0) }
            var selected: [VideoPlan] = []
            analyzing = true
            defer { analyzing = false }
            for (index, v) in video.enumerated() where !isCover(v) {
                analysisProgress = Double(selected.count) / Double(actualVideos.count)
                event("analyzing", analysisProgress * 0.12)
                let plan = try AutoCompression.choose(url, stream: v, index: index, duration: duration, folder: sampleFolder,
                    run: { tool, args, capture in try self.run(tool, args, capture: capture) },
                    progress: { value in self.analysisProgress = (Double(selected.count) + value) / Double(actualVideos.count) },
                    cancelled: { self.isCancelled })
                selected.append(plan)
                selectedProfiles.append("\(plan.codec) CRF \(plan.crf) \(plan.pixel)")
            }
            analyzing = false
            func arguments(_ noBFrames: Bool) -> [String] {
                var args = ["-hide_banner", "-nostdin", "-n", "-loglevel", "error", "-xerror", "-noautorotate", "-i", url.path,
                    "-map", "0", "-map_metadata", "0", "-map_chapters", "0", "-copy_unknown", "-c", "copy"]
                var actual = 0
                for (i, v) in video.enumerated() where !isCover(v) { args += selected[actual].arguments(i, noBFrames: noBFrames); actual += 1 }
                return args
            }
            var args = arguments(false)
            for (i, a) in streams(source, "audio").enumerated() where text(a, "codec_name") != "aac" {
                let channels = max(1, Int(text(a, "channels")) ?? 2)
                args += ["-c:a:\(i)", "aac", "-b:a:\(i)", "\(min(512, channels * 96))k"]
            }
            if streams(source, "subtitle").contains(where: { text($0, "codec_name") != "mov_text" }) {
                throw Failure(message: "Исходные субтитры нельзя без изменений поместить в MOV. Файл пропущен.")
            }
            args += ["-movflags", "+faststart+use_metadata_tags", "-progress", "pipe:1", "-nostats", "-f", "mov", temporary.path]
            let prefixCount = arguments(false).count
            let commonTail = Array(args.dropFirst(prefixCount))
            event("Подготовка кадров…", -1)
            do { _ = try run("ffmpeg", args, duration: duration, frameCount: frameCount) }
            catch {
                guard !isCancelled, selected.contains(where: { $0.dolby }) else { throw error }
                try? FileManager.default.removeItem(at: temporary)
                selected = selected.map { plan in plan.dolby ? VideoPlan(codec: "copy", crf: 0, pixel: text(plan.stream, "pix_fmt"), hdr: plan.hdr, dolby: true, stream: plan.stream) : plan }
                args = arguments(false) + commonTail
                _ = try run("ffmpeg", args, duration: duration, frameCount: frameCount)
            }
            event("Проверка результата…", 0.98)
            var destination = try probe(temporary)
            do { try validate(source, destination, plans: selected) }
            catch {
                let detail = (error as? Failure)?.message ?? ""
                if selected.contains(where: { $0.dolby && $0.codec != "copy" }) && detail.contains("metadata") {
                    try FileManager.default.removeItem(at: temporary)
                    selected = selected.map { plan in plan.dolby ? VideoPlan(codec: "copy", crf: 0, pixel: text(plan.stream, "pix_fmt"), hdr: plan.hdr, dolby: true, stream: plan.stream) : plan }
                    args = arguments(false) + commonTail
                    _ = try run("ffmpeg", args, duration: duration, frameCount: frameCount)
                    destination = try probe(temporary)
                    try validate(source, destination, plans: selected)
                } else {
                guard detail.contains("длительность") || detail.contains("число кадров") else { throw error }
                // Some VFR MOV sources need a non-reordering encoder to preserve their final frame.
                try FileManager.default.removeItem(at: temporary)
                var retry = args
                var extra: [String] = []
                for (i, v) in video.enumerated() where !isCover(v) { extra += ["-bf:v:\(i)", "0"] }
                retry.insert(contentsOf: extra, at: retry.firstIndex(of: "-movflags")!)
                event("Сжатие…", 0.12)
                _ = try run("ffmpeg", retry, duration: duration, frameCount: frameCount)
                destination = try probe(temporary)
                try validate(source, destination, plans: selected)
                }
            }
            let size = bytes(temporary)
            guard size > 0 else { throw Failure(message: "Результат пуст") }
            if size >= originalSize {
                return JobResult(input: url.path, status: "skipped", output: nil,
                    message: "Размер не уменьшился (\(originalSize) → \(size) байт). Дополнительный файл не сохранён.", originalBytes: originalSize, outputBytes: size)
            }
            if isCancelled { throw Failure(message: "Отменено") }
            let base = "CMPRS-" + url.deletingPathExtension().lastPathComponent
            var suffix = 1
            var final: URL
            while true {
                let name = base + (suffix == 1 ? "" : " (\(suffix))") + ".mov"
                final = folder.appendingPathComponent(name)
                // Atomic publication: no existing file can be overwritten, even by another batch.
                if renameatx_np(AT_FDCWD, temporary.path, AT_FDCWD, final.path, UInt32(RENAME_EXCL)) == 0 { break }
                if errno == EEXIST { suffix += 1; continue }
                throw Failure(message: "Не удалось сохранить MOV: \(String(cString: strerror(errno)))")
            }
            event("Готово", 1)
            let saving = Int((1 - Double(size) / Double(originalSize)) * 100)
            return JobResult(input: url.path, status: "ok", output: final.path,
                message: "−\(saving)% · \(final.lastPathComponent)", originalBytes: originalSize, outputBytes: size)
        } catch {
            return JobResult(input: url.path, status: isCancelled ? "cancelled" : "error", output: nil,
                message: error.localizedDescription, originalBytes: originalSize, outputBytes: 0)
        }
    }
}

func localizedEngineMessage(_ message: String) -> String {
    let russian = Bundle.main.preferredLocalizations.first == "ru"
    let replacements: [(String, String)] = russian ? [
        ("Odd dimensions cannot be preserved in compatible H.264/HEVC. Original unchanged.", "Нечётные размеры нельзя сохранить в совместимом H.264/HEVC. Оригинал сохранён."),
        ("Unable to measure sample quality.", "Не удалось оценить качество пробного сжатия."),
        ("HDR metadata was not preserved. Original unchanged.", "Не удалось сохранить метаданные HDR. Оригинал сохранён."),
        ("Dolby Vision metadata was not preserved. Original unchanged.", "Не удалось сохранить метаданные Dolby Vision. Оригинал сохранён."),
        ("Cancelled.", "Отменено"),
        ("Unable to read this video. Original unchanged.", "Не удалось прочитать видео. Оригинал сохранён."),
        ("Unable to compress this video (encoder code ", "Не удалось сжать видео (код "),
        ("). Original unchanged.", "). Оригинал сохранён."),
        ("Unsupported source pixel format: ", "Неподдерживаемый пиксельный формат: "),
        ("Reading the source timed out.", "Не удалось прочитать исходник: превышено время ожидания."),
        ("The encoder stopped making progress. Original unchanged.", "Кодировщик перестал продвигаться. Оригинал сохранён."),
        ("8-bit conversion is required for broad H.264 playback.", "Для совместимого H.264 нужен переход в 8 бит.")
    ] : [
        ("Не удалось прочитать параметры файла", "Unable to read source metadata"),
        ("HDR / Dolby Vision: Ironclad H.264 не сохраняет все HDR-метаданные. Файл пропущен без изменения.", "HDR / Dolby Vision metadata cannot be preserved in Ironclad H.264. Original unchanged."),
        ("Видео с прозрачностью: Ironclad H.264 не поддерживает alpha. Файл пропущен без изменения.", "H.264 does not support transparency. Original unchanged."),
        ("Проверка: изменилось количество видеодорожек", "Validation: video track count changed"),
        ("Проверка: изменился порядок отображения полей", "Validation: field display order changed"),
        ("Проверка: изменилась ориентация видео", "Validation: orientation changed"),
        ("Проверка: изменилось количество аудиодорожек", "Validation: audio track count changed"),
        ("Проверка: изменилось количество дорожек субтитров", "Validation: subtitle track count changed"),
        ("Это не обычный файл", "Not a regular file"),
        ("В файле нет видео", "No video track found"),
        ("Нечётные размеры нельзя сохранить с исходной субдискретизацией в H.264", "Odd dimensions cannot be preserved in compatible H.264"),
        ("Исходные субтитры нельзя без изменений поместить в MOV. Файл пропущен.", "Source subtitles cannot be preserved in MOV. Original unchanged."),
        ("Результат пуст", "The output is empty"),
        ("Отменено", "Cancelled."),
        ("Проверка: параметр ", "Validation: parameter "),
        (" изменился с ", " changed from "),
        (" на ", " to "),
        ("Проверка: изменилось число кадров", "Validation: frame count changed"),
        ("Проверка: изменилась длительность видеодорожки", "Validation: video duration changed"),
        ("Проверка: изменился пиксельный формат", "Validation: pixel format changed"),
        ("Проверка: изменился параметр аудио ", "Validation: audio parameter changed: "),
        ("Размер не уменьшился (", "File size did not decrease ("),
        (" байт). Дополнительный файл не сохранён.", " bytes). No additional file was saved."),
        ("Не удалось сохранить MOV: ", "Unable to save MOV: ")
    ]
    return replacements.reduce(message) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
}
