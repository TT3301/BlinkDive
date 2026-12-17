import BlinkDiveMobileCore
import SwiftUI

struct BrowserControlView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var browserController: BrowserController
    @State private var urlDraft: String = ""
    @State private var sensitiveApproval: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                addressBar
                    .disabled(appState.isExecutingBrowser || appState.isListeningForBrowser)
                Divider()

                ZStack(alignment: .bottom) {
                    if browserController.currentURLString.isEmpty {
                        ContentUnavailableView("Where to?", systemImage: "safari",
                                               description: Text("Type a web address or search above."))
                    } else {
                        BrowserWebView(controller: browserController)
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .allowsHitTesting(!appState.isExecutingBrowser && browserController.loadError == nil)
                        if let error = browserController.loadError {
                            ContentUnavailableView {
                                Label("Page didn’t load", systemImage: "safari")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("Try Again") { browserController.reload() }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.large)
                            }
                            .background(Color(.systemBackground))
                        }
                    }
                    if let plan = appState.pendingBrowserPlan {
                        ScrollView { planReviewCard(plan, reviewID: appState.browserReviewID) }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(maxHeight: 340, alignment: .bottom)
                            .padding(12)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: appState.pendingBrowserPlan != nil)

                if let clarification = appState.browserClarification, !appState.isPlanningBrowser, !appState.voiceTaskActive {
                    HStack {
                        ScrollView { Text(clarification.answer).frame(maxWidth: .infinity, alignment: .leading) }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(maxHeight: 100)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Cancel") {
                            appState.cancelPendingBrowserPlan()
                            appState.dismissBrowserQuestion()
                        }
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal)
                }
                if let error = appState.browserErrorMessage {
                    statusStrip(text: error, isError: true)
                } else if let status = appState.browserStatusMessage {
                    statusStrip(text: status, isError: false)
                }

                if appState.pendingBrowserPlan == nil && !browserController.currentURLString.isEmpty {
                    if appState.voiceTaskActive {
                        HStack {
                            if appState.voiceEngine.liveTranscript.isEmpty {
                                Text("Voice task")
                            } else {
                                Text(appState.voiceEngine.liveTranscript).lineLimit(2)
                            }
                            Spacer()
                            if appState.isListeningForBrowser && !appState.voiceEngine.liveTranscript.isEmpty {
                                Button("Finish speaking") { appState.toggleOrInterruptVoice() }
                                    .frame(minHeight: 44)
                            }
                            Button("Stop") { appState.stopAllVoiceAndActions() }
                                .frame(minHeight: 44)
                        }
                        .padding(.horizontal)
                    } else {
                        goalComposer.disabled(browserController.loadError != nil)
                    }
                }
            }
            .padding(.bottom, TideDock.reservedHeight)
            .navigationTitle("Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill()
                }
            }
            .onAppear {
                urlDraft = browserController.currentURLString
            }
            .onChange(of: browserController.currentURLString) { _, newValue in
                urlDraft = newValue
            }
            .onChange(of: appState.browserReviewID) { _, _ in
                sensitiveApproval = nil
            }
            .onChange(of: appState.selectedTab) { _, tab in
                if tab != .browser { sensitiveApproval = nil }
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button {
                browserController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Back")
            .disabled(!browserController.canGoBack)

            TextField("Enter URL or search", text: $urlDraft)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onSubmit {
                    browserController.load(urlString: urlDraft)
                }

            Button {
                browserController.reload()
            } label: {
                if browserController.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .frame(width: 44, height: 44)
            .disabled(browserController.isLoading || browserController.currentURLString.isEmpty)
            .accessibilityLabel("Reload")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func planReviewCard(_ plan: BrowserActionPlan, reviewID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    plan.requiresExtraApproval ? "Check before running" : "Review",
                    systemImage: plan.requiresExtraApproval ? "exclamationmark.shield.fill" : "checkmark.shield.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(plan.requiresExtraApproval ? .red : .blue)
                Spacer()
                Text("\(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(appState.localized(plan.summary))
                .font(.footnote)
                .foregroundStyle(.secondary)

            if appState.isExecutingBrowser {
                ProgressView(value: Double(appState.browserStep), total: Double(max(1, plan.steps.count))) {
                    Text("Running approved steps…")
                } currentValueLabel: {
                    Text("\(appState.browserStep)/\(plan.steps.count)").monospacedDigit()
                }
                .accessibilityIdentifier("browser.progress")
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.blue, in: Circle())
                        Text(appState.localized(step.humanDescription))
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                }
            }

            if let expected = plan.expectedText {
                LabeledContent("Verify", value: expected).font(.footnote)
            }
            if plan.requiresExtraApproval, let risk = plan.riskReason {
                Toggle(isOn: Binding(
                    get: { sensitiveApproval == reviewID },
                    set: { sensitiveApproval = $0 ? reviewID : nil }
                )) {
                    Text(risk)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
                .tint(.red)
                .disabled(appState.isExecutingBrowser)
            }

            HStack(spacing: 10) {
                Button(appState.isExecutingBrowser ? "Stop" : "Cancel", role: .cancel) {
                    if reviewID == appState.browserReviewID { appState.cancelPendingBrowserPlan() }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("browser.stop")

                Button {
                    appState.confirmPendingBrowserPlan(reviewID, extraApproval: sensitiveApproval)
                } label: {
                    if appState.isExecutingBrowser {
                        ProgressView().tint(.white)
                    } else {
                        Text("Run")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(plan.requiresExtraApproval ? .red : .blue)
                .disabled(appState.isExecutingBrowser || (plan.requiresExtraApproval && sensitiveApproval != reviewID))
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("browser.run")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(plan.requiresExtraApproval ? Color.red.opacity(0.45) : Color.blue.opacity(0.25), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }

    private func statusStrip(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            ViewThatFits(in: .vertical) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(.callout)
            .textSelection(.enabled)
            .frame(maxHeight: 160, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                appState.browserErrorMessage = nil
                appState.browserStatusMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isError ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
    }

    private var goalComposer: some View {
        HStack(spacing: 8) {
            TextField(LocalizedStringKey(appState.browserClarification == nil ? "Try “Scroll down”" : "Your answer"),
                      text: $appState.browserGoalText)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .submitLabel(.go)
                .onSubmit { appState.planBrowserGoal() }
                .disabled(appState.isPlanningBrowser || browserController.isLoading)

            if appState.isPlanningBrowser {
                ProgressView()
                Button("Cancel") { appState.cancelPendingBrowserPlan() }
                    .frame(minHeight: 44)
            } else {
                Button {
                    appState.toggleOrInterruptVoice()
                } label: {
                    Image(systemName: "mic.fill").frame(width: 44, height: 44)
                }
                .disabled(browserController.isLoading)
                .accessibilityLabel("Speak a browser request")

                Button {
                    appState.planBrowserGoal()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.blue, in: Circle())
                }
                .disabled(browserController.isLoading || appState.browserGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Plan browser actions")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }
}
