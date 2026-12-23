#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/DisplayCheck.swift" <<'SWIFT'
import AppKit
import CoreGraphics

@main
enum DisplayCheck {
    @MainActor static func main() {
        let screens = NSScreen.screens
        precondition(!screens.isEmpty, "Requires an active macOS display")
        for screen in screens {
            guard let bounds = ScreenGeometry.quartzBounds(of: screen) else { fatalError("Missing display bounds") }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            precondition(ScreenGeometry.screen(containing: center) != nil)
            guard let converted = ScreenGeometry.cocoaRect(bounds) else { fatalError("Coordinate transform failed") }
            precondition(abs(converted.minX - screen.frame.minX) < 2)
            precondition(abs(converted.minY - screen.frame.minY) < 2)
            precondition(abs(converted.width - screen.frame.width) < 2)
            precondition(abs(converted.height - screen.frame.height) < 2)
        }
        precondition(ScreenGeometry.screen(containing: CGPoint(x: 1e9, y: 1e9)) == nil)
        let primary = screens[0].frame.maxY
        for rect in [CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                     CGRect(x: 0, y: -1080, width: 1920, height: 1080),
                     CGRect(x: 0, y: 1080, width: 1920, height: 1080)] {
            let converted = ScreenGeometry.cocoaRect(rect)!
            precondition(converted.minX == rect.minX)
            precondition(converted.minY == primary - rect.maxY)
            precondition(converted.size == rect.size)
        }
        print("PASS: \(screens.count) live display(s), left/above/below synthetic coordinates, and offscreen rejection")
    }
}
SWIFT
swiftc Sources/BlinkDive/ScreenGeometry.swift "$tmp/DisplayCheck.swift" -o "$tmp/test-displays"
"$tmp/test-displays"
