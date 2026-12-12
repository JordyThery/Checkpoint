import JTKit
import SwiftUI

/// Confirms a command, or removing records, when something has to be typed
/// first (JTKit's rules): the PIN twice for Lock and Wipe
/// Computer, and the number of devices for anything that can't be undone
/// on two or more devices. The connection is named, and why fewer devices
/// than selected receive it is said before anything is typed. Restart
/// Computer comes here too, for its choice to ask the Mac's user instead of
/// restarting at once (off until chosen), and every wipe, for the devices'
/// Activation Lock. Otherwise, when nothing has to be
/// typed, the inspectors use a dialog instead (`opensSheet`).
struct CommandConfirmationSheet: View {
    let confirmation: MDMCommand.Confirmation
    /// A wipe's devices and their Activation Lock (`ActivationLockSection`).
    var activationLock: ActivationLockCheck? = nil
    /// Called with the confirmation's approval (carrying the PIN, when one
    /// is asked) and whether Restart Computer asks the user, once
    /// everything matches.
    let onConfirm: (MDMCommand.Confirmation.Approval, _ notifyingUser: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var notifyUser = false
    @State private var pin = ""
    @State private var pinAgain = ""
    @State private var typedCount = ""
    @FocusState private var focused: Field?

    private enum Field { case pin, pinAgain, count }

    private var problem: String? {
        confirmation.problem(typedCount: typedCount, pin: pin, pinAgain: pinAgain)
    }

    private var offersNotifyUser: Bool { confirmation.command?.canNotifyUser == true }

    /// The consequence as the choice stands.
    private var message: String {
        guard offersNotifyUser, let command = confirmation.command, let product = confirmation.product else {
            return confirmation.message
        }
        return command.consequence(on: product, notifyingUser: notifyUser)
    }

    var body: some View {
        SheetFrame(title: confirmation.title,
                   systemImage: confirmation.isDestructive ? "exclamationmark.triangle" : "paperplane") {
            Form {
                Section {
                    if let connectionLine = confirmation.connectionLine {
                        Text(connectionLine)
                            .fontWeight(.semibold)
                    }
                    Text(message)
                    if let explanation = confirmation.explanation {
                        Text(explanation)
                            .foregroundStyle(.secondary)
                    }
                }
                if let activationLock {
                    ActivationLockSection(check: activationLock)
                }
                if offersNotifyUser {
                    Section {
                        Toggle("Ask the user to restart", isOn: $notifyUser)
                            // one setting in a grouped form: a mini switch keeps the row's height
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    } footer: {
                        Text("Needs macOS 11.4 or later. A Mac on an earlier version may restart immediately.")
                    }
                }
                if confirmation.asksPINTwice {
                    Section {
                        SecureField("PIN", text: $pin, prompt: Text("6 digits"))
                            .focused($focused, equals: .pin)
                        SecureField("Confirm PIN", text: $pinAgain, prompt: Text("6 digits"))
                            .focused($focused, equals: .pinAgain)
                    } footer: {
                        Text("Needed to unlock the Mac afterward. Every selected Mac gets the same PIN; you can look it up later with Show Device Lock PIN.")
                    }
                }
                if let count = confirmation.typedCount {
                    Section {
                        TextField("Number of devices", text: $typedCount, prompt: Text("Type \(count)"))
                            .focused($focused, equals: .count)
                    } footer: {
                        Text("Type \(count) to confirm that the command goes to \(count) devices.")
                    }
                }
            }
            .formStyle(.grouped)
        } footer: {
            // A refused confirmation has nothing to type, so its reason shows
            // at once; otherwise only once something has been typed.
            if let problem, confirmation.isRefused || !(pin.isEmpty && pinAgain.isEmpty && typedCount.isEmpty) {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            // Never the default button: Return mustn't send something that
            // can't be undone.
            Button(confirmation.actionTitle, role: confirmation.isDestructive ? .destructive : nil) {
                guard let approval = try? confirmation.approve(typedCount: typedCount, pin: pin, pinAgain: pinAgain) else { return }
                dismiss()
                onConfirm(approval, offersNotifyUser && notifyUser)
            }
            .disabled(problem != nil)
            // why it's dimmed, read with the button
            .accessibilityHint(problem ?? "")
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if confirmation.asksPINTwice {
                focused = .pin
            } else if confirmation.typedCount != nil {
                focused = .count
            }
        }
    }
}

#Preview("Wipe three Macs") {
    let macs = (1...3).map { MDMCommand.Target(serial: "ZZDEMOM0\($0)XX", recordID: "\($0)", kind: .computer) }
    CommandConfirmationSheet(
        confirmation: MDMCommand.Confirmation(.wipeComputer, plan: MDMCommand.wipeComputer.plan(for: macs, on: .jamfPro),
                                              on: .jamfPro, connectionName: "Lab Jamf",
                                              extra: [.noRecord: 2]),
        onConfirm: { _, _ in })
}

#Preview("Restart a Mac") {
    let mac = MDMCommand.Target(serial: "ZZDEMOM01XX", recordID: "1", kind: .computer, managementID: "M-1")
    CommandConfirmationSheet(
        confirmation: MDMCommand.Confirmation(.restartComputer, plan: MDMCommand.restartComputer.plan(for: [mac], on: .jamfPro),
                                              on: .jamfPro, connectionName: "Lab Jamf"),
        onConfirm: { _, _ in })
}
