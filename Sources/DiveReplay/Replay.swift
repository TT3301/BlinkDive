import Foundation
import DiveCore

@main
struct Replay {
    static func main() {
        let window = Window(pid: 42, id: 1, bounds: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let save = Label("Save", CGRect(x: 700, y: 550, width: 60, height: 32))
        let cancel = Label("Cancel", CGRect(x: 800, y: 550, width: 60, height: 32))
        var control = Control()
        let first = control.interrupt()
        let second = control.interrupt()
        precondition(!control.stage(.click(save), in: window, ticket: first, now: 1))
        precondition(control.stage(.click(cancel), in: window, ticket: second, now: 2))
        precondition(control.take(ticket: second, in: window, labels: [save, cancel], now: 3) == .click(cancel))
        print("Replay: Save → Cancel. Late result dropped. Only Cancel authorized. No OS events sent.")

        let labels = (0..<249).map { Label("Item \($0)", .zero) } + [save]
        let index = LabelIndex(labels)
        var times = [Double]()
        for i in 0..<5000 {
            let label = labels[i % labels.count]
            let start = ProcessInfo.processInfo.systemUptime
            let match = index.match(label.text, allowSubstring: false)
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1_000_000)
            precondition(match == .found(label))
        }
        times.sort()
        print(String(format: "Cached exact lookup only (250 labels, 5000 samples): p50 %.2f µs, p95 %.2f µs",
                     times[2500], times[4750]))
        print(LiveReplay.report())
    }
}
