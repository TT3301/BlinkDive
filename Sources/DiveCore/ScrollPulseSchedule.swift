import Foundation
/// A bounded monotonic scroll plan. No momentum or unbounded repeats.
public struct ScrollPulseSchedule: Sendable, Equatable {
    public let deltas:[Int]
    public let intervalMS:Int
    public init(lines:Int,up:Bool,paced:Bool=true) {
        let total=max(1,min(paced ? 10 : 60,lines))*40
        let maxPulse=paced ? 12 : (lines>12 ? 100 : 40)
        let sign=up ? 1 : -1
        var remaining=total
        var result=[Int]()
        while remaining>0 {
            let step=min(maxPulse,remaining)
            result.append(step*sign);remaining-=step
        }
        deltas=result
        intervalMS=paced ? 55 : 16
    }
}
