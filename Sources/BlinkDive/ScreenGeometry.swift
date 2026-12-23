import AppKit
import CoreGraphics

/// CGWindow, Accessibility, and synthesized events use global Quartz points.
/// Never assume the main screen is the screen with the active window.
@MainActor
enum ScreenGeometry {
    static func quartzBounds(of screen: NSScreen) -> CGRect? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let bounds = CGDisplayBounds(number.uint32Value)
        return bounds.isNull || bounds.isEmpty ? nil : bounds
    }

    static var orderedScreens: [NSScreen] {
        guard let primary = NSScreen.screens.first else { return [] }
        return [primary] + NSScreen.screens.dropFirst().sorted {
            let a = quartzBounds(of: $0) ?? $0.frame, b = quartzBounds(of: $1) ?? $1.frame
            if a.minX != b.minX { return a.minX < b.minX }
            if a.minY != b.minY { return a.minY < b.minY }
            return $0.localizedName < $1.localizedName
        }
    }

    static func number(for window: CGRect) -> Int? {
        let matches = orderedScreens.enumerated().compactMap { index, screen -> (Int, CGFloat)? in
            guard let bounds = quartzBounds(of: screen) else { return nil }
            let overlap = bounds.intersection(window)
            guard !overlap.isNull, !overlap.isEmpty else { return nil }
            return (index + 1, overlap.width * overlap.height)
        }
        return matches.max { $0.1 < $1.1 }?.0
    }

    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { quartzBounds(of: $0)?.contains(point) == true }
    }

    static func cocoaRect(_ rect: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY,
                      width: rect.width, height: rect.height)
    }
}
