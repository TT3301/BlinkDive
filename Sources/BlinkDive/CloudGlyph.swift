import SwiftUI

/// Finished in-task cloud: one soft silhouette, readable at desktop size.
struct CloudGlyph: View {
    var body: some View {
        ZStack {
            CloudOutline()
                .fill(Color.white.opacity(0.22))
                .blur(radius: 10)
                .scaleEffect(1.18)
            CloudOutline()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white,
                            Color(red: 0.94, green: 0.94, blue: 0.95),
                            Color(red: 0.86, green: 0.86, blue: 0.88)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            CloudOutline()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.9), Color.white.opacity(0)],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: 0.55)
                    )
                )
                .padding(3)
            CloudOutline()
                .stroke(Color.black.opacity(0.16), lineWidth: 1.0)
        }
        .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
        .shadow(color: Color.black.opacity(0.10), radius: 2, y: 1)
    }
}

struct CloudOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + w * x, y: rect.minY + h * y)
        }
        var path = Path()
        path.move(to: p(0.18, 0.72))
        path.addCurve(to: p(0.12, 0.48), control1: p(0.04, 0.72), control2: p(0.02, 0.52))
        path.addCurve(to: p(0.30, 0.32), control1: p(0.14, 0.34), control2: p(0.22, 0.28))
        path.addCurve(to: p(0.52, 0.18), control1: p(0.34, 0.08), control2: p(0.46, 0.06))
        path.addCurve(to: p(0.74, 0.32), control1: p(0.64, 0.14), control2: p(0.74, 0.20))
        path.addCurve(to: p(0.90, 0.52), control1: p(0.90, 0.32), control2: p(0.98, 0.42))
        path.addCurve(to: p(0.80, 0.76), control1: p(0.98, 0.68), control2: p(0.92, 0.80))
        path.addCurve(to: p(0.18, 0.72), control1: p(0.62, 0.90), control2: p(0.32, 0.88))
        path.closeSubpath()
        return path
    }
}
