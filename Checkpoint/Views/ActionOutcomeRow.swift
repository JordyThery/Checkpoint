import JTKit
import SwiftUI

/// A status that needs attention, with its own symbol
/// (`StatusMessage.indicator`): a red cross for an action that failed, which
/// VoiceOver reads as "Failed", or the warning triangle, for example for a
/// command that may have been sent; that text says "Not Confirmed" itself.
struct ProblemLabel: View {
    private let isFailure: Bool
    private let text: String

    init(_ status: LookupModel.StatusMessage, text: String) {
        isFailure = status.indicator == .failure
        self.text = text
    }

    var body: some View {
        if isFailure {
            Label { Text(text) } icon: { StatusIndicator.failure.icon }
        } else {
            WarningLabel(text)
        }
    }
}

/// The last action's outcome, in the inspector that started it, in the
/// status bar's words. Not announced here: the status bar already says it
/// to VoiceOver once.
struct ActionOutcomeRow: View {
    let outcome: LookupModel.StatusMessage

    var body: some View {
        if outcome.failed || outcome.unconfirmed {
            ProblemLabel(outcome, text: outcome.text)
                .textSelection(.enabled)
        } else if outcome.incomplete {
            // sent but not finished (a device hasn't answered), or stopped:
            // never the success checkmark
            Label {
                Text(outcome.text)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        } else {
            Label {
                Text(outcome.text)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Over an inspector while its action runs. For a command through Apple
/// Business it says what is going on and offers Stop, like the status bar.
struct WorkingOverlay: View {
    @Environment(LookupModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if let progress = model.appleCommandProgress {
                ProgressView().accessibilityHidden(true)
                Text(progress)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button("Stop") { model.stopAppleCommand() }
                    .help(LookupModel.appleCommandStopHelp)
            } else {
                ProgressView().accessibilityLabel("In progress")
            }
        }
        .padding()
        .frame(maxWidth: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

#Preview {
    Form {
        Section { ActionOutcomeRow(outcome: .init(text: "Send Blank Push: sent to ZZDEMOM01QW in Jamf Pro.")) }
        Section { ActionOutcomeRow(outcome: .init(text: "Jamf Pro refused the request.", failed: true, origin: ["ZZDEMOM01QW"])) }
        Section { ActionOutcomeRow(outcome: .init(text: "Update Inventory Not Confirmed. It may have been sent.", unconfirmed: true)) }
        Section { ActionOutcomeRow(outcome: .init(text: "Wipe Device: 1 waiting for the device.", incomplete: true)) }
    }
    .formStyle(.grouped)
}

/// Check Again's label: a small spinner beside the title while the status
/// is read (decided by Jordy, 2026-12-12).
struct CheckAgainLabel: View {
    let isChecking: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isChecking {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text("Check Again")
        }
    }
}
