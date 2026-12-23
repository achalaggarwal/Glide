import CoreGraphics
import Foundation
import GlideCore

/// Sample from a synthetic device report through Quartz event construction.
/// A private event sink replaces system delivery. No hardware is opened.
enum Benchmark {
    static func run() {
        let config = Configuration()
        var reports = RemoteReport()
        var buttons = ButtonEngine()
        var touches = TouchEngine()
        var eventCount = 0
        let output = MacOutput(cursor: { CGPoint(x: 500, y: 500) }, post: { _ in eventCount += 1 })
        print("Synthetic input through Quartz event creation. Excludes Bluetooth, run-loop scheduling and system delivery.")
        measure("⌘Space button edge") { i in
            let bytes: [UInt8] = [0xFA, i.isMultiple(of: 2) ? 0x10 : 0]
            bytes.withUnsafeBufferPointer { data in
                reports.accept(data, id: 0xFA) { key, down in
                    let time = Double(i) / 100
                    let effects = down ? buttons.down(key, config.assignment(key), at: time) : buttons.up(key, at: time)
                    for effect in effects {
                        switch effect {
                        case .begin(let key): output.begin(key)
                        case .end(let key): output.end(key)
                        case .repeatPress(let key): output.repeatPress(key)
                        }
                    }
                }
            }
        }
        measure("Pointer frame") { i in
            let phase = i % 100
            if let effect = touches.sample(x: Double(phase) * 0.007, y: 0.5, count: phase == 99 ? 0 : 1,
                                           at: Double(i) / 100, options: config.pad),
               case .move(let x, let y) = effect { output.move(dx: x, dy: y) }
        }
        print("\(eventCount) events generated, 0 posted")
    }

    private static func measure(_ name: String, _ run: (Int) -> Void) {
        var samples: [UInt64] = []
        samples.reserveCapacity(20_000)
        for index in 0..<21_000 {
            let start = DispatchTime.now().uptimeNanoseconds
            run(index)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if index >= 1_000 { samples.append(elapsed) }
        }
        samples.sort()
        print(String(format: "%@ (%d samples) median %.2f µs, p95 %.2f µs",
                     name, samples.count, Double(samples[10_000]) / 1_000, Double(samples[19_000]) / 1_000))
    }
}
