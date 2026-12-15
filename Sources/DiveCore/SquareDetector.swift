import Foundation

/// Detect solid, axis-aligned squares directly in padded BGRA frames.
public enum SquareDetector: String, Sendable {
    case blue, red, green

    public init?(query: String) {
        let words = query.lowercased().split(separator: " ")
        guard words.count == 2, words.last == "square" else { return nil }
        self.init(rawValue: String(words[0]))
    }

    public var name: String { "\(rawValue) square" }

    public func detect(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int,
                       stride: Int, windowSize: CGSize) -> [Label] {
        guard width > 0, height > 0, stride > 0, width <= stride / 4,
              height <= bytes.count / stride, let base = bytes.baseAddress else { return [] }
        let scaleX = windowSize.width / CGFloat(width)
        let scaleY = windowSize.height / CGFloat(height)
        let dominant = self == .blue ? 0 : (self == .green ? 1 : 2)
        let second = (dominant + 1) % 3
        let third = (dominant + 2) % 3
        // The border lets the fill inspect all four neighbours without leaving the mask.
        let pitch = width + 2
        var mask = [UInt8](repeating: 0, count: pitch * (height + 2))
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            let start = (y + 1) * pitch + 1
            for x in 0..<width {
                let offset = x * 4
                let peak = Int(row[offset + dominant])
                if peak >= 145 && peak >= Int(row[offset + second]) + 48 &&
                    peak >= Int(row[offset + third]) + 48 && row[offset + 3] >= 240 {
                    mask[start + x] = 1
                }
            }
        }

        var stack = [Int]()
        var results = [Label]()
        for seed in mask.indices where mask[seed] != 0 {
            var left = width
            var right = 0
            var bottom = 0
            let top = seed / pitch - 1
            var count = 0
            mask[seed] = 0
            stack.append(seed)
            while let pixel = stack.popLast() {
                let x = pixel % pitch - 1
                left = min(left, x)
                right = max(right, x)
                bottom = max(bottom, pixel / pitch - 1)
                count += 1
                for neighbor in [pixel - 1, pixel + 1, pixel - pitch, pixel + pitch] where mask[neighbor] != 0 {
                    mask[neighbor] = 0
                    stack.append(neighbor)
                }
            }
            let columns = right - left + 1
            let rows = bottom - top + 1
            let w = CGFloat(columns) * scaleX
            let h = CGFloat(rows) * scaleY
            guard min(w, h) >= 12, abs(w - h) <= max(2 * scaleY, 0.12 * w),
                  CGFloat(count) >= 0.85 * CGFloat(columns * rows) else { continue }
            let rect = CGRect(x: CGFloat(left) * scaleX, y: CGFloat(top) * scaleY,
                              width: w, height: h)
            results.append(Label(name, rect))
        }
        return results
    }
}
