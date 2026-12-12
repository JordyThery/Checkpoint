import JTKit
import SwiftUI

/// The Activation Lock of every device a wipe goes to, in its confirmation.
/// Statuses fill in while the sheet is open; the sheet never waits for them,
/// and closing it stops the reads. Unknown is never shown as Disabled.
struct ActivationLockSection: View {
    let check: ActivationLockCheck

    @Environment(LookupModel.self) private var model
    /// Raised by Try Again, so the reads run once more.
    @State private var attempt = 0

    /// More rows than this scroll, so the sheet keeps its size.
    private static let visibleRows = 6

    var body: some View {
        Section {
            if let warning = check.warning {
                Label {
                    Text(warning)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .accessibilityElement(children: .combine)
            }
            if check.serials.count > Self.visibleRows {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(check.serials, id: \.self) { row($0) }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 150)
            } else {
                ForEach(check.serials, id: \.self) { row($0) }
            }
            if !check.failedReads.isEmpty && check.pending.isEmpty {
                Button("Try Again") {
                    check.retryFailed()
                    attempt += 1
                }
                .buttonStyle(.link)
                .accessibilityLabel("Read Activation Lock Again")
            }
        } header: {
            Text("Activation Lock")
        } footer: {
            Text("Read from Apple. Unknown means Apple wasn’t asked or didn’t say, so the device may still be locked.")
        }
        .task(id: attempt) {
            await check.read { try await model.activationLock(for: $0) }
        }
        // the warning can appear while VoiceOver is in a field below it
        .onAppear {
            // a status read earlier in the session can warn at once
            if let warning = check.warning { AccessibilityNotification.Announcement(warning).post() }
        }
        .onChange(of: check.warning) { old, new in
            if old == nil, let new {
                AccessibilityNotification.Announcement(new).post()
            }
        }
    }

    private func row(_ serial: String) -> some View {
        let state = check.state(of: serial)
        return LabeledContent {
            HStack(spacing: 6) {
                if state == .reading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                if state.isEnabled {
                    StatusBadge(state.label, style: .attention)
                } else {
                    Text(state.label)
                        .foregroundStyle(state == .disabled ? .primary : .secondary)
                }
            }
        } label: {
            Text(serial)
                .monospaced()
            if let detail = state.detail {
                Text(detail)
            }
        }
        // the detail is visible in the row, so no help text repeating it
        .accessibilityElement(children: .combine)
    }
}
