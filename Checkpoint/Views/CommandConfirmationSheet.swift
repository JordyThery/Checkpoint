import JTKit
import SwiftUI

/// Confirms a command, or removing records, when something has to be typed
/// first (JTKit's rules): the PIN twice for Lock and Wipe
/// Computer, and the number of devices for anything that can't be undone
/// on two or more devices. The connection is named, and why fewer devices
/// than selected receive it is said before anything is typed. Restart
/// Computer comes here too, for its choice to ask the Mac's user instead of
/// restarting at once (off until chosen), and every wipe, for the devices'
/// Activation Lock, and the commands that show text on the device (Enable
/// Lost Mode; Lock Computer through Apple Business): a message, a phone
/// number and, for Lost Mode, a footnote, never stored. Otherwise, when nothing has to be
/// typed, the inspectors use a dialog instead (`opensSheet`).
struct CommandConfirmationSheet: View {
    let confirmation: MDMCommand.Confirmation
    /// A wipe's devices and their Activation Lock (`ActivationLockSection`).
    var activationLock: ActivationLockCheck? = nil
    /// What the number to type counts (2.14.1): devices a command goes to,
    /// records removed, or devices an Apple write changes.
    var counting: TypedConfirmation.Counting = .commandDevices
    /// Called with the confirmation's approval (carrying the PIN, when one
    /// is asked) and whether Restart Computer asks the user, once
    /// everything matches.
    let onConfirm: (MDMCommand.Confirmation.Approval, _ notifyingUser: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var notifyUser = false
    @State private var pin = ""
    @State private var pinAgain = ""
    @State private var typedCount = ""
    @State private var lockMessage = ""
    @State private var phoneNumber = ""
    @State private var footnote = ""
    /// Set by the first click: the button sends once.
    @State private var isConfirmed = false
    @FocusState private var focused: Field?
    /// The form's content height, measured; nil until laid out.
    @State private var formHeight: CGFloat?

    /// The PIN's footer (2.14.1): Lock Computer's PIN can be looked up in
    /// Jamf Pro afterward; a wiped Mac's record may be gone by then.
    static func pinFooter(wipe: Bool, count: Int) -> String {
        let macs = count == 1 ? "the Mac" : "the Macs"
        let same = count == 1 ? "" : " Every selected Mac gets the same PIN."
        return wipe
            ? "Needed to unlock \(macs) after the erase.\(same) Keep it somewhere safe: Checkpoint doesn’t save it."
            : "Needed to unlock \(macs) afterward.\(same) You can look it up later with Show Device Lock PIN."
    }

    /// The number's footer (2.14.1), saying what it counts.
    static func countFooter(_ counting: TypedConfirmation.Counting, count: Int, action: String) -> String {
        switch counting {
        case .commandDevices: "Type \(count) to confirm that the command goes to \(count) devices."
        case .records: "Type \(count) to confirm: \(action), \(count) records."
        case .appleDevices: "Type \(count) to confirm: \(action), \(count) devices."
        }
    }

    /// The tallest the form gets, so the sheet fits a 13-inch screen with
    /// its title and buttons.
    static let maximumFormHeight: CGFloat = 440

    private enum Field { case pin, pinAgain, count, message }

    /// What the device shows, as typed.
    private var parameters: MDMCommand.Parameters {
        MDMCommand.Parameters(message: lockMessage, phoneNumber: phoneNumber, footnote: footnote)
    }

    private var problem: String? {
        confirmation.problem(typedCount: typedCount, pin: pin, pinAgain: pinAgain, parameters: parameters)
    }

    /// Enable Lost Mode, or Lock Computer through Apple Business.
    private var takesMessage: Bool {
        guard let command = confirmation.command, let product = confirmation.product else { return false }
        return command.takesMessage(on: product)
    }

    private var takesFootnote: Bool { confirmation.command?.takesFootnote == true }

    /// Enable Lost Mode needs a message or a phone number; Lock's are optional.
    private var messageRequired: Bool { confirmation.command == .enableLostMode }

    private var hasTyped: Bool {
        !(pin.isEmpty && pinAgain.isEmpty && typedCount.isEmpty && lockMessage.isEmpty && phoneNumber.isEmpty && footnote.isEmpty)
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
                if takesMessage {
                    Section {
                        TextField("Message", text: $lockMessage, prompt: Text(messageRequired ? "Shown on the lock screen" : "Optional"),
                                  axis: .vertical)
                            .lineLimit(1...3)
                            .focused($focused, equals: .message)
                        TextField("Phone Number", text: $phoneNumber, prompt: Text(messageRequired ? "A number to call" : "Optional"))
                            .textContentType(.telephoneNumber)
                        if takesFootnote {
                            TextField("Footnote", text: $footnote, prompt: Text("Optional"))
                        }
                    } footer: {
                        Text(messageRequired
                             ? "A message, a phone number or both. The device shows them until Lost Mode is disabled. Nothing is saved."
                             : "Shown on the locked Mac. Nothing is saved.")
                    }
                }
                if confirmation.asksPINTwice {
                    Section {
                        SecureField("PIN", text: $pin, prompt: Text("6 digits"))
                            .focused($focused, equals: .pin)
                        SecureField("Confirm PIN", text: $pinAgain, prompt: Text("6 digits"))
                            .focused($focused, equals: .pinAgain)
                    } footer: {
                        Text(Self.pinFooter(wipe: confirmation.command?.isWipe == true, count: confirmation.deviceCount))
                    }
                }
                if let count = confirmation.typedCount {
                    Section {
                        TextField(counting == .records ? "Number of records" : "Number of devices", text: $typedCount,
                                  prompt: Text("Type \(count)"))
                            .focused($focused, equals: .count)
                    } footer: {
                        Text(Self.countFooter(counting, count: count, action: confirmation.actionTitle))
                    }
                }
            }
            .formStyle(.grouped)
            // As tall as its content up to a maximum (decided by Jordy,
            // 2026-12-12): beyond it the form scrolls, the Activation Lock
            // list with it, and the buttons below stay in view.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            } action: { _, height in
                formHeight = height
            }
            .frame(height: min(formHeight ?? Self.maximumFormHeight, Self.maximumFormHeight))
        } footer: {
            // A refused confirmation has nothing to type, so its reason shows
            // at once; otherwise only once something has been typed.
            if let problem, confirmation.isRefused || hasTyped {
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
                guard !isConfirmed,
                      let approval = try? confirmation.approve(typedCount: typedCount, pin: pin, pinAgain: pinAgain,
                                                               parameters: parameters) else { return }
                isConfirmed = true
                dismiss()
                onConfirm(approval, offersNotifyUser && notifyUser)
            }
            .disabled(problem != nil || isConfirmed)
            // why it's dimmed, read with the button
            .accessibilityHint(problem ?? "")
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if confirmation.asksPINTwice {
                focused = .pin
            } else if takesMessage {
                focused = .message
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

#Preview("Enable Lost Mode") {
    let iPad = MDMCommand.Target.appleBusiness(serial: "ZZDEMOI01XX", kind: .mobileDevice, supervised: true)
    CommandConfirmationSheet(
        confirmation: MDMCommand.Confirmation(.enableLostMode, plan: MDMCommand.enableLostMode.plan(for: [iPad], on: .appleBusiness),
                                              on: .appleBusiness, connectionName: "Contoso"),
        onConfirm: { _, _ in })
}
