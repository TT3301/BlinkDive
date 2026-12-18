import DiveCore
import Foundation

/// Optional per-stage durations. Keep commands and window content out of the trace.
struct Timings {
    private static let enabled = CommandLine.arguments.contains("--timings")
        && !CommandLine.arguments.contains("--mcp")
    private let start = ProcessInfo.processInfo.systemUptime

    static func event(_ name: String, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard enabled else { return }
        print("BlinkDive,event,\(name),\(uptime)")
        fflush(stdout)
    }

    static func metric(_ name: String, _ milliseconds: Double) {
        guard enabled else { return }
        print("BlinkDive,metric,\(name),\(milliseconds)")
    }

    static let network: @Sendable (Planner.NetworkTiming) -> Void = { timing in
        guard enabled else { return }
        let connection = timing.reused ? "reused" : "new"
        let firstByte = timing.firstByte.map { String($0 * 1000) } ?? "unknown"
        print("BlinkDive,planner_http,\(connection),\(firstByte),\(timing.total * 1000)")
    }

    static func recordUsage(_ usage: Planner.Usage) {
        guard enabled else { return }
        let counts = [usage.prompt, usage.completion, usage.cached]
        let fields = counts.map { $0.map(String.init) ?? "unknown" }
        print("BlinkDive,planner_usage," + fields.joined(separator: ","))
    }

    func record(_ stage: String) {
        guard Self.enabled else { return }
        let milliseconds = (ProcessInfo.processInfo.systemUptime - start) * 1000
        print("BlinkDive,\(stage),\(milliseconds)")
    }
}
