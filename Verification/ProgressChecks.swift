import Foundation
@main enum ProgressChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CMPRS-progress-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, times, frameCount, expected) in [
            ("held-mux-clock", ["N/A", "0", "0", "0"], 100.0, [0.1, 0.3, 0.6, 0.9]),
            ("leading-audio-clock", ["100000000", "100000000", "100000000", "100000000"], 100.0, [0.1, 0.3, 0.6, 0.9]),
            ("time-fallback", ["10000000", "30000000", "60000000", "90000000"], 0.0, [0.1, 0.3, 0.6, 0.9])
        ] {
            let script = folder.appendingPathComponent(name + ".sh")
            var text = "#!/bin/sh\n"
            for (index, frame) in [10, 30, 60, 90].enumerated() {
                // Split a key across writes to exercise incremental pipe parsing too.
                text += "printf 'fra'; printf 'me=\(frame)\\nout_time_us=\(times[index])\\ntotal_size=\(frame * 1024)\\nprogress=continue\\n'; sleep 0.3\n"
            }
            try text.write(to: script, atomically: true, encoding: .utf8)
            var liveValues: [Double] = [], child: Process?
            _ = try MemoryProcess.run(binary: URL(fileURLWithPath: "/bin/sh"), arguments: [script.path], cancelled: { false }, idleLimit: 5, isProbe: false, duration: 100, frameCount: frameCount, childChanged: { child = $0 }, event: { _, value in
                if child?.isRunning == true { liveValues.append(value) }
            })
            for value in expected { precondition(liveValues.contains { abs($0 - value) < 0.00001 }, "\(name): missing live \(value), got \(liveValues)") }
            precondition(zip(liveValues, liveValues.dropFirst()).allSatisfy { $0 <= $1 }, "Progress went backwards")
            print("PASS \(name): 10%, 30%, 60%, 90% emitted before child exit")
        }
    }
}
