import BlinkDiveMobileCore
import SwiftUI

struct BrowserControlView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var browserController: BrowserController
    @State private var urlDraft: String = "https://example.com"
    @State private var sensitiveConfirmed: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                addressBar
                Divider()

                ZStack(alignment: .bottom) {
                    BrowserWebView(controller: browserController)
                        .ignoresSafeArea(.keyboard, edges: .bottom)

                    if let plan = appState.pendingBrowserPlan {
                        planReviewCard(plan)
                            .padding(12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }

                if let error = appState.browserErrorMessage {
                    statusStrip(text: error, isError: true)
                } else if let status = appState.browserStatusMessage {
                    statusStrip(text: status, isError: false)
                }

                goalComposer
            }
            .navigationTitle("Browser Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Text("\(browserController.elements.count) controls")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                urlDraft = browserController.currentURLString
            }
            .onChange(of: browserController.currentURLString) { _, newValue in
                urlDraft = newValue
            }
            .onChange(of: appState.pendingBrowserPlan) { _, _ in
                sensitiveConfirmed = false
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button {
                browserController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 28, height: 28)
            }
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
            .frame(width: 28, height: 28)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func planReviewCard(_ plan: BrowserActionPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    plan.requiresExtraApproval ? "Sensitive Action Approval" : "Review Highlighted Steps",
                    systemImage: plan.requiresExtraApproval ? "exclamationmark.shield.fill" : "checkmark.shield.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(plan.requiresExtraApproval ? .red : .blue)
                Spacer()
                Text("\(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(plan.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.blue, in: Circle())
                        Text(step.humanDescription)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                }
            }

            if plan.requiresExtraApproval, let risk = plan.riskReason {
                Toggle(isOn: $sensitiveConfirmed) {
                    Text(risk)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
                .tint(.red)
            }

            HStack(spacing: 10) {
                Button("Cancel", role: .cancel) {
                    appState.cancelPendingBrowserPlan()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Button {
                    appState.confirmPendingBrowserPlan()
                } label: {
                    if appState.isExecutingBrowser {
                        ProgressView().tint(.white)
                    } else {
                        Text("Confirm & Run")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(plan.requiresExtraApproval ? .red : .blue)
                .disabled(appState.isExecutingBrowser || (plan.requiresExtraApproval && !sensitiveConfirmed))
                .frame(maxWidth: .infinity)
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
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                appState.browserErrorMessage = nil
                appState.browserStatusMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isError ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
    }

    private var goalComposer: some View {
        HStack(spacing: 8) {
            TextField("Describe an action on this page...", text: $appState.browserGoalText)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .submitLabel(.go)
                .onSubmit { appState.planBrowserGoal() }

            Button {
                appState.planBrowserGoal()
            } label: {
                if appState.isPlanningBrowser {
                    ProgressView()
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.blue, in: Circle())
                }
            }
            .disabled(appState.isPlanningBrowser || appState.browserGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Plan browser actions")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }
}
