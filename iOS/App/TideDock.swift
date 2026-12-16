import SwiftUI

extension AppTab {
    var info: (LocalizedStringKey, String, String, Color) {
        switch self {
        case .talk: return ("Talk", "waveform.circle", "waveform.circle.fill", Color(red: 0.58, green: 0.44, blue: 1))
        case .browser: return ("Browser", "safari", "safari.fill", .cyan)
        case .skills: return ("Skills", "heart", "heart.fill", .pink)
        case .phone: return ("iPhone tasks", "iphone", "iphone.gen3.radiowaves.left.and.right", .orange)
        case .desktop: return ("Computer", "desktopcomputer", "desktopcomputer", .mint)
        }
    }
}

/// The effect lives in an overlay so its large radius never becomes a hit target.
struct TideDock: View {
    static let buttonHeight: CGFloat = 54
    static let verticalMargin: CGFloat = 5
    static var reservedHeight: CGFloat { buttonHeight + 2 * verticalMargin }

    @Binding var tab: AppTab
    @State private var pulse: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.layoutDirection) private var direction
    private let tabs: [AppTab] = [.talk, .browser, .skills, .phone, .desktop]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { item in
                let selected = item == tab
                let info = item.info
                Button {
                    if tab == item { startPulse() }
                    tab = item
                } label: {
                    Image(systemName: selected ? info.2 : info.1)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(selected ? info.3 : Color.primary.opacity(0.75))
                        .symbolEffect(.bounce, value: selected && !reduceMotion)
                        .shadow(color: selected ? info.3.opacity(0.40) : .clear, radius: 9)
                        .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(info.0)
                .accessibilityIdentifier("dock." + String(describing: item))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
        .overlay {
            if let pulse, scene == .active, !reduceMotion {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let index = CGFloat(tabs.firstIndex(of: tab) ?? 0)
                    let x = 9 + (width - 18) * (index + 0.5) / CGFloat(tabs.count)
                    TidePulse(start: pulse, tint: tab.info.3)
                        .frame(width: 380, height: 380)
                        .position(x: direction == .rightToLeft ? width - x : x, y: Self.buttonHeight / 2)
                        .id(pulse)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: 376)
        .padding(.horizontal, 20).padding(.vertical, Self.verticalMargin)
        .onChange(of: tab) { _, _ in startPulse() }
        .onChange(of: scene) { _, _ in pulse = nil }
        .task(id: pulse) {
            guard pulse != nil else { return }
            do { try await Task.sleep(for: .milliseconds(890)) } catch { return }
            pulse = nil
        }
        .sensoryFeedback(.selection, trigger: tab) { _, _ in !reduceMotion }
    }

    private func startPulse() {
        if !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled { pulse = Date() }
    }
}

private struct TidePulse: View {
    let start: Date
    let tint: Color
    private let glyphs = ["water.waves", "sparkle", "sailboat", "waveform", "heart", "moon", "star", "sun.max", "drop"]
    var body: some View {
        TimelineView(.animation) { tick in
            let time = CGFloat(max(0, tick.date.timeIntervalSince(start)))
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                if time < 0.245 {
                    let t = time / 0.245
                    let x = c.x - 23 * sin(.pi * t)
                    let y = c.y - 102 * (1 - t*t)
                    var drop = Path()
                    drop.move(to: CGPoint(x: x - 5, y: y - 14))
                    drop.addCurve(to: CGPoint(x: x + 6, y: y + 4),
                                  control1: CGPoint(x: x + 3, y: y - 10), control2: CGPoint(x: x + 7, y: y - 1))
                    drop.addCurve(to: CGPoint(x: x - 5, y: y - 14),
                                  control1: CGPoint(x: x - 4, y: y + 12), control2: CGPoint(x: x - 6, y: y + 2))
                    ctx.fill(drop, with: .color(tint))
                } else {
                    let t = min(1, (time - 0.245) / 0.64)
                    let radius = 164 * (1 - (1-t)*(1-t))
                    let symbols = glyphs.map { ctx.resolve(Image(systemName: $0)) }
                    for i in -7...7 {
                        for j in -7...7 {
                            let dx = CGFloat(i * 22), dy = CGFloat(j * 22)
                            let r = sqrt(dx*dx + dy*dy)
                            let f = max(0, 1 - abs(r - radius) / 49) * (1 - t)
                            guard r > 15, f > 0.02 else { continue }
                            let side = 6 + f * 7
                            let rect = CGRect(x: c.x + dx - side / 2, y: c.y + dy - side / 2, width: side, height: side)
                            var glyph = symbols[abs(i*7 + j*13) % symbols.count]
                            glyph.shading = .color(tint.opacity(f * 0.78))
                            ctx.draw(glyph, in: rect)
                        }
                    }
                }
            }
        }
    }
}

struct SavedRequests: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        NavigationStack {
            List {
                if app.skills.isEmpty {
                    ContentUnavailableView("Skills", systemImage: "heart",
                        description: Text("Hold a message in Talk, then tap Save as Skill."))
                }
                ForEach(app.skills, id: \.self) { text in
                    Button {
                        app.selectedTab = .talk
                        app.sendTypedMessage(text)
                    } label: {
                        Label(text, systemImage: "heart.fill").tint(.pink)
                    }
                }
                .onDelete { app.skills.remove(atOffsets: $0) }
            }
            .safeAreaPadding(.bottom, TideDock.reservedHeight)
            .navigationTitle("Skills")
            .toolbar { EditButton() }
        }
    }
}
