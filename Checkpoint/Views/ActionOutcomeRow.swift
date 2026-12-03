import JTKit
import SwiftUI

/// The last action's outcome, in the inspector that started it, in the
/// status bar's words. Not announced here: the status bar already says it
/// to VoiceOver once.
struct ActionOutcomeRow: View {
    let outcome: LookupModel.StatusMessage

    var body: some View {
        if outcome.failed {
            WarningLabel(outcome.text)
                .textSelection(.enabled)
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

#Preview {
    Form {
        Section { ActionOutcomeRow(outcome: .init(text: "Send Blank Push: sent to ZZDEMOM01QW in Jamf Pro.")) }
        Section { ActionOutcomeRow(outcome: .init(text: "Jamf Pro refused the request.", failed: true)) }
    }
    .formStyle(.grouped)
}
