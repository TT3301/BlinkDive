import SwiftUI
import DiveCore

/// Decorative scenes. They never open the microphone or send input.
struct SetupSky<Art: View>: View {
    var daylight = false
    @ViewBuilder let art: () -> Art

    var body: some View {
        ZStack {
            if daylight {
                LinearGradient(colors: [Color(red: 0.02, green: 0.08, blue: 0.26),
                                        Color(red: 0.1, green: 0.37, blue: 0.75),
                                        Color(red: 0.48, green: 0.84, blue: 0.98)],
                               startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(stops: [
                    .init(color: Color(red: 0.03, green: 0.05, blue: 0.20), location: 0),
                    .init(color: Color(red: 0.12, green: 0.16, blue: 0.38), location: 0.39),
                    .init(color: Color(red: 0.36, green: 0.31, blue: 0.58), location: 0.76),
                    .init(color: Color(red: 0.72, green: 0.50, blue: 0.61), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                EllipticalGradient(colors: [Color(red: 1, green: 0.77, blue: 0.58), .clear],
                                   center: UnitPoint(x: 0.8, y: 1.13),
                                   startRadiusFraction: 0, endRadiusFraction: 0.65)
            }
            art().accessibilityHidden(true)
        }
        .clipped()
    }
}

struct SetupCommand<Mark: View>: View {
    let placeholder: String
    let command: String
    let listening: String
    let open: String
    let quit: String
    @ViewBuilder let mark: () -> Mark
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced)) { clock in
            let t = reduced ? 3.4 : max(0, clock.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: 12)
            let hide = smooth((t - 7.6) / 0.65)
            let menu = smooth((t - 8.1) / 0.38) * (1 - smooth((t - 11.3) / 0.45))
            ZStack {
                commandBar(t)
                    .scaleEffect(1 - hide * 0.94)
                    .opacity((1 - hide) * smooth(t / 0.35))
                    .offset(x: hide * 243, y: -10 - hide * 88)
                Image(systemName: "arrow.up")
                    .font(.system(size: 56, weight: .regular))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(9 * sin(4 * t)))
                    .offset(x: 229, y: 80 + 7 * sin(t * 6))
                    .opacity(smooth((t - 3.65) / 0.35) * (1 - smooth((t - 5.2) / 0.3)))
                menuBar
                    .scaleEffect(0.95 + menu * 0.05, anchor: .topTrailing)
                    .offset(y: -8 * (1 - menu))
                    .opacity(menu)
            }
        }
    }

    private func smooth(_ value: Double) -> Double {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }

    private func commandBar(_ t: Double) -> some View {
        let voice = t >= 5.35 && t < 7.35
        let typing = t > 0.85 && t < 3.8
        let count = Int(smooth((t - 0.85) / 1.95) * Double(command.count))
        return HStack(spacing: 0) {
            if voice {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        Capsule().frame(width: 4, height: 8 + 21 * abs(sin(t * 9 + Double(i))))
                    }
                }.padding(.trailing, 15)
            }
            Text(voice ? listening : typing ? String(command.prefix(count)) : placeholder)
                .foregroundStyle(typing || voice ? Color.black : .black.opacity(0.54))
                .font(.system(size: 25))
                .lineLimit(1).minimumScaleFactor(0.7)
            if typing && !reduced {
                Rectangle().frame(width: 2, height: 29).opacity(sin(9 * t) > -0.5 ? 1 : 0)
            }
            Spacer()
            Image(systemName: voice ? "stop.circle.fill" : "mic")
                .font(.system(size: voice ? 40 : 26))
                .frame(width: 48, height: 48)
                .scaleEffect(1 - 0.17 * exp(-pow((t - 5.35) * 11, 2)))
        }
        .foregroundStyle(Color.black.opacity(0.83))
        .padding(.leading, 28).padding(.trailing, 16)
        .frame(width: 540, height: 75)
        .background(.white.opacity(0.86), in: Capsule())
        .overlay(Capsule().strokeBorder(.cyan.opacity(t > 0.8 ? 0.85 : 0), lineWidth: 2.5))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 9)
    }

    private var menuBar: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 17) {
                Image(systemName: "apple.logo")
                Text("Finder").bold()
                Spacer()
                mark().padding(6).background(.blue, in: RoundedRectangle(cornerRadius: 6))
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Text("9:41")
            }
            .padding(.horizontal, 15)
            .frame(width: 650, height: 42)
            .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 12) {
                Text(open)
                Divider().overlay(.white.opacity(0.22))
                Text(quit)
            }
            .padding(16).frame(width: 215)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
            .padding(.trailing, 85)
        }
        .font(.system(size: 16))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
    }
}

struct SetupKeyboard: View {
    let shortcut: ShortcutBinding
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pressed = false
    private static let rows = [
        ["esc"] + (1...12).map { "F\($0)" } + ["◉"],
        ["\u{60}", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=", "⌫"],
        ["Tab", "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P", "[", "]", "\\"],
        ["⇪", "A", "S", "D", "F", "G", "H", "J", "K", "L", ";", "'", "Return"],
        ["⇧", "Z", "X", "C", "V", "B", "N", "M", ",", ".", "/", "shift"],
        ["fn", "⌃", "⌥", "⌘", "Space", "cmd", "opt", "←", "↑", "↓", "→"]
    ]

    var body: some View {
        VStack(spacing: 5) {
            ForEach(Self.rows.indices, id: \.self) { index in
                HStack(spacing: 5) {
                    ForEach(Self.rows[index], id: \.self) { name in
                        key(name, row: index)
                    }
                }
            }
        }
        .padding(10).frame(width: 582)
        .background(Color(white: 0.83), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.8)))
        .shadow(color: .black.opacity(0.26), radius: 25, y: 15)
        .task(id: reduced) {
            pressed = true
            guard !reduced else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(pressed ? 1150 : 540)) } catch { return }
                withAnimation(.easeInOut(duration: 0.18)) { pressed.toggle() }
            }
        }
    }

    private func key(_ name: String, row: Int) -> some View {
        let selected = name == shortcut.key || ["⌃", "⌥", "⇧", "⌘"].contains(name) && shortcut.displaySymbols.contains(name)
        let active = selected && pressed
        let fixedWidth: CGFloat? = name == "Space" ? 178 : name == "shift" || name == "⇧" ? 71 : nil
        return Text(name)
            .font(.system(size: name.count > 1 ? 10 : 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(active ? Color.white : Color.black.opacity(0.72))
            .frame(maxWidth: .infinity)
            .frame(width: fixedWidth, height: row == 0 ? 23 : 32)
            .background(active ? Color.blue : selected ? Color(red: 0.76, green: 0.90, blue: 1) : Color(white: 0.985),
                        in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? Color.blue : .black.opacity(0.17), lineWidth: selected ? 2 : 1))
            .shadow(color: .black.opacity(0.2), radius: 0.6, y: active ? 0 : 1.4)
            .offset(y: active ? 1.5 : 0)
    }
}

struct SetupLanding<Mark: View>: View {
    @ViewBuilder let mark: () -> Mark
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced)) { clock in
            let t = reduced ? 3.0 : max(0, clock.date.timeIntervalSince(start))
            let opening = min(1, max(0, (t - 0.38) / 0.58))
            let spread = 1 - pow(1 - opening, 3)
            let sway = reduced ? 0 : sin(t * 2.15)
            ZStack {
                Canvas { context, _ in Self.draw(&context) }
                    .frame(width: 260, height: 180)
                    .scaleEffect(x: 0.04 + 0.96 * spread, y: 0.45 + 0.55 * spread, anchor: .bottom)
                    .opacity(spread)
                    .offset(y: -22)
                mark()
                    .frame(width: 74, height: 74)
                    .background(Color(red: 0.03, green: 0.08, blue: 0.16), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.78), lineWidth: 2))
                    .shadow(color: .cyan.opacity(0.72), radius: 14)
                    .offset(y: 90)
            }
            .rotationEffect(.degrees(6 * sway), anchor: .top)
            .offset(x: 12 * sway, y: 18 - 310 * exp(-4.8 * t) + (reduced ? 0 : 7 * cos(t * 2.8)))
        }
    }

    private static func draw(_ context: inout GraphicsContext) {
        func seam(_ i: Int) -> CGPoint {
            let u = Double(i) / 7
            return CGPoint(x: 8 + 244 * u, y: 94 - 30 * sin(.pi * u))
        }
        let crown = CGPoint(x: 130, y: 4)
        for i in 0...7 {
            var cord = Path()
            cord.move(to: seam(i))
            cord.addLine(to: CGPoint(x: 106 + Double(i) * 7, y: 180))
            context.stroke(cord, with: .color(.white.opacity(0.72)), lineWidth: 1.4)
        }
        for i in 0..<7 {
            let a = seam(i), b = seam(i + 1)
            var panel = Path()
            panel.move(to: a)
            panel.addQuadCurve(to: crown, control: CGPoint(x: a.x + (a.x - 130) * 0.08, y: 5))
            panel.addQuadCurve(to: b, control: CGPoint(x: b.x + (b.x - 130) * 0.08, y: 5))
            panel.addQuadCurve(to: a, control: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 16))
            let colors: [Color] = i.isMultiple(of: 2) ? [.orange, .red] : [.white, .yellow]
            context.fill(panel, with: .linearGradient(Gradient(colors: colors), startPoint: crown, endPoint: a))
        }
    }
}
