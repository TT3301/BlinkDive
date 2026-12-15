import SwiftUI

struct Welcome: View {
    let finish: () -> Void
    @State private var page = 0
    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.22))) private var drag: CGFloat = 0
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private let pages: [(LocalizedStringKey, LocalizedStringKey)] = [
        ("Give your thumbs\na break.", "Tap the mic and say “Find coffee in Maps.”"),
        ("You get the\nlast tap.", "Check what BlinkDive’s about to do on a page. Tap Run when it looks right."),
        ("Typed that\none before?", "Hold a message to save it. Next time, pick it from Skills.")
    ]

    var body: some View {
        let last = page == pages.count - 1
        GeometryReader { proxy in
            let compact = typeSize.isAccessibilitySize || proxy.size.height < 690 || typeSize > .large
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    HStack(spacing: 6) {
                        Image("Bird").renderingMode(.template)
                            .resizable().scaledToFit().frame(width: 26)
                            .accessibilityHidden(true)
                        Text("BlinkDive").font(.headline)
                    }
                    Spacer()
                    Button(action: finish) {
                        Text("Skip")
                            .padding(.horizontal, 17)
                            .frame(minHeight: 44)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .disabled(last)
                    .accessibilityHidden(last)
                    .opacity(last ? 0 : 1)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(pages[page].0)
                            .font(.system(size: titleSize, weight: .bold))
                            .tracking(-1.25)
                            .accessibilityAddTraits(.isHeader)
                        Text(pages[page].1)
                            .font(.body)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 12)
                    .offset(x: reduceMotion ? 0 : drag)
                    .id(page)
                    .transition(.opacity.combined(with: .offset(y: 8)))
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack {
                    HStack(spacing: 6) {
                        ForEach(pages.indices, id: \.self) { index in
                            Capsule().fill((compact ? Color.primary : Color.white).opacity(page == index ? 1 : 0.58))
                                .frame(width: page == index ? 26 : 8, height: 8)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Page \(page + 1) of \(pages.count)")
                    .accessibilityAdjustableAction { direction in
                        move(direction == .increment ? 1 : -1)
                    }
                    Spacer()
                    Button {
                        if last { finish() } else { move(1) }
                    } label: {
                        Text(last ? "Let’s go" : "Next")
                            .padding(.horizontal, 26)
                            .frame(minHeight: 52)
                            .background(.white, in: Capsule())
                            .foregroundStyle(.black)
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background {
                Shore(page: page, paused: reduceMotion)
                    .ignoresSafeArea()
                    .overlay {
                        if compact {
                            Color(.systemBackground).opacity(0.8).ignoresSafeArea()
                        }
                    }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($drag) { value, offset, _ in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            offset = min(28, max(-28, value.translation.width * 0.2))
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        guard abs(dx) > abs(value.translation.height) else { return }
                        if abs(dx) > 45 || abs(value.predictedEndTranslation.width) > 100 {
                            move(dx < 0 ? 1 : -1)
                        }
                    }
            )
        }
    }

    private func move(_ step: Int) {
        guard pages.indices.contains(page + step) else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { page += step }
    }
}

struct Shore: View {
    let page: Int
    let paused: Bool
    var hapticsEnabled = true
    @Environment(\.scenePhase) private var scene
    @State private var rising = false
    @State private var lastImpact = ContinuousClock.now
    private var moving: Bool { !paused && scene == .active }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let margin = max(0, (size.height * 0.82 - size.width) / 2)
            let shift = CGFloat(1 - page) * min(margin, size.width * 0.21)
            Image("Shore")
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .scaleEffect(moving && rising ? 1.045 : 1, anchor: .bottom)
                .offset(x: size.height > size.width ? shift : 0)
                .animation(paused ? nil : .easeInOut(duration: 0.68), value: page)
                .overlay {
                    LinearGradient(colors: [sky, .clear], startPoint: .top, endPoint: .center)
                        .animation(paused ? nil : .easeInOut(duration: 0.65), value: page)
                }
                .overlay {
                    if scheme == .dark {
                        LinearGradient(stops: [
                            .init(color: Color(red: 0.012, green: 0.035, blue: 0.10).opacity(0.94), location: 0),
                            .init(color: Color(red: 0.04, green: 0.09, blue: 0.21).opacity(0.77), location: 0.36),
                            .init(color: Color.indigo.opacity(0.19), location: 0.47),
                            .init(color: Color.black.opacity(0.7), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipped()
                .task(id: moving) {
                    guard moving else {
                        rising = false
                        return
                    }
                    while !Task.isCancelled {
                        withAnimation(.easeInOut(duration: 4.5)) { rising = true }
                        do { try await Task.sleep(for: .milliseconds(4500)) } catch { return }
                        withAnimation(.easeInOut(duration: 5.5)) { rising = false }
                        do { try await Task.sleep(for: .milliseconds(5500)) } catch { return }
                    }
                }
                .onChange(of: page) { _, _ in lastImpact = .now }
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.55), trigger: page) { _, _ in
                    moving && hapticsEnabled
                }
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.3), trigger: rising) { wasRising, _ in
                    wasRising && moving && hapticsEnabled && lastImpact.duration(to: .now) > .milliseconds(700)
                }
        }
        .accessibilityHidden(true)
    }

    private var sky: Color {
        switch page {
        case 0: return Color.white.opacity(0.22)
        case 1: return Color(red: 1, green: 0.79, blue: 0.56).opacity(0.65)
        default: return Color(red: 0.74, green: 0.68, blue: 0.92).opacity(0.64)
        }
    }
}
