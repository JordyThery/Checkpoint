import Foundation
import JTKit

/// A confirmation with something to type, shown as a sheet, and what it
/// confirms.
struct TypedConfirmation: Identifiable {
    enum Action {
        case command(MDMCommand)
        case deleteRecord
        case removeStaleRecords
        case apple(AppleWrite)
    }

    let id = UUID()
    let confirmation: MDMCommand.Confirmation
    let action: Action
    /// The devices the confirmation was built from, as they were when it was
    /// asked: the action goes to these, not to the selection at the moment
    /// it is confirmed.
    let reports: [DeviceReport]
    /// A wipe's Activation Lock check, read while the sheet is open.
    var activationLock: ActivationLockCheck? = nil

    /// What the number typed counts.
    enum Counting: Equatable {
        case commandDevices, records, appleDevices
    }

    var counting: Counting {
        switch action {
        case .command(let command): command == .deleteRecord ? .records : .commandDevices
        case .deleteRecord, .removeStaleRecords: .records
        case .apple: .appleDevices
        }
    }
}

extension LookupModel {
    /// A command's sheet, with the Activation Lock check when it is a wipe:
    /// only for the devices that receive it, never for another command.
    func typedConfirmation(_ command: MDMCommand, _ confirmation: MDMCommand.Confirmation,
                           reports: [DeviceReport]) -> TypedConfirmation {
        let receivers = wipeReceivers(command, reports: reports)
        return TypedConfirmation(confirmation: confirmation, action: .command(command), reports: reports,
                                 activationLock: receivers.isEmpty ? nil : activationLockCheck(for: receivers))
    }
}

/// Removing records, confirmed by JTKit's rules: the
/// connection is always named; deleting from Jamf Pro or Intune can't be
/// undone, so from two records the number is typed. Jamf School's Move to
/// Trash can be restored there, so it isn't asked for.
extension LookupModel {
    /// Delete Record (or Move to Trash) for the records in the selection.
    func deleteConfirmation(reports: [DeviceReport]) -> MDMCommand.Confirmation? {
        guard mdmActionUnavailableReason(for: reports) == nil,
              let connection = mdmActionConnection(for: reports) else { return nil }
        let withRecords = reports.filter { $0.mdm.value != nil }
        let product = connection.product
        let confirmation = MDMCommand.Confirmation(
            action: withRecords.count == 1 ? product.removeRecordAction : product.removeRecordActionPlural,
            subject: withRecords.first?.serial, count: withRecords.count,
            message: product.removeRecordConsequence,
            irreversible: product != .jamfSchool, namesConnection: true,
            connectionName: connection.displayName, isDestructive: true)
        return Self.removal(confirmation, product: product, serials: withRecords.map(\.serial),
                            connectionName: connection.displayName, destination: connectionDestination(connection))
    }

    /// One record beside the working one (the inspector's stale record).
    /// Its message says which record goes (its name and last contact) and
    /// that the current record stays, before what removing it does.
    func recordRemovalConfirmation(_ info: ManagedDeviceInfo, serial: String) -> MDMCommand.Confirmation {
        let connection = connection(for: info)
        let product = connection?.product ?? .jamfPro
        let current = reports.first { $0.serial == serial }?.mdm.value
        let which = Self.otherRecordLine(info, current: current,
                                         currentConnection: current.flatMap { self.connection(for: $0)?.displayName })
        let confirmation = MDMCommand.Confirmation(
            action: product.removeRecordAction, subject: serial, count: 1,
            message: which + "\n\n" + product.removeRecordConsequence,
            irreversible: product != .jamfSchool, namesConnection: true,
            connectionName: connection?.displayName, isDestructive: true)
        return Self.removal(confirmation, product: product, serials: [serial], connectionName: connection?.displayName,
                            destination: connection.flatMap { connectionDestination($0) })
    }

    /// "This is the other record: “Front Desk Mac”, last contact 12 Dec 2026
    /// at 10:02. The current record on “Jamf Pro” stays." When both are on
    /// the same connection, the current record is told apart by its own last
    /// contact instead.
    nonisolated static func otherRecordLine(_ other: ManagedDeviceInfo, current: ManagedDeviceInfo?,
                                            currentConnection: String?) -> String {
        let contact = lastContactPhrase
        let name = other.name.flatMap { $0.isEmpty ? nil : "“\($0)”, " } ?? ""
        let first = "This is the other record: \(name)\(contact(other))."
        guard let current else { return first }
        let stays = current.connectionID == other.connectionID || currentConnection == nil
            ? "The current record (\(contact(current))) stays."
            : "The current record on “\(currentConnection ?? "")” stays."
        return first + " " + stays
    }

    /// "last contact 12 Dec 2026 at 10:02", or that none was reported.
    nonisolated static func lastContactPhrase(_ info: ManagedDeviceInfo) -> String {
        let text = DateFormatting.short(info.lastContact ?? info.lastContactTime ?? info.reportDate)
        return text == "—" ? "no last contact reported" : "last contact \(text)"
    }

    /// The Device menu's item for each record beside the working one, e.g.
    /// "Delete Record on Jamf Pro (last contact 12 Dec 2026 at 10:02)". Items
    /// that would still read the same also say the record ID.
    func otherRecordMenuTitles(_ records: [ManagedDeviceInfo]) -> [String] {
        let parts = records.map { info in
            let connection = connection(for: info)
            return (action: "\((connection?.product ?? .jamfPro).removeRecordAction) on \(connection?.displayName ?? "another connection")",
                    contact: Self.lastContactPhrase(info), id: info.recordID)
        }
        return parts.map { part in
            let alike = parts.filter { $0.action == part.action && $0.contact == part.contact }.count > 1
            return "\(part.action) (\(part.contact)\(alike ? ", record ID \(part.id)" : ""))"
        }
    }

    /// What a PreStage change for several devices does; nil: no PreStage.
    nonisolated static func prestageChangeMessage(to prestageID: String?) -> String {
        prestageID == nil
            ? "Devices are removed from their current PreStage scope. Devices without a PreStage, and devices of the other type, are skipped."
            : "Devices are removed from their current PreStage scope and added to the selected one. Devices already in the selected PreStage, and devices of the other type, are skipped."
    }

    /// A removal's confirmation tied to its connection (JTKit 2.0.0), as
    /// JTKit takes it: Intune's Delete Record as its command, Jamf Pro's
    /// delete and Jamf School's Move to Trash as their action.
    nonisolated static func removal(_ confirmation: MDMCommand.Confirmation, product: MDMProduct, serials: [String],
                                    connectionName: String?,
                                    destination: MDMCommand.Destination?) -> MDMCommand.Confirmation {
        switch product {
        case .intune:
            intuneDeleteRecord(as: confirmation, serials: serials, connectionName: connectionName, destination: destination)
        case .jamfPro: confirmation.confirming(.deleteJamfProRecords, destination: destination)
        case .jamfSchool: confirmation.confirming(.moveToTrash, destination: destination)
        }
    }

    /// The stale-record cleanup's part on one connection: its one confirmation
    /// named every connection and was answered for all of the records, so each
    /// connection's records go with an approval tied to that connection and
    /// for exactly those records. Called only after that answer was checked.
    func connectionApproval(for serials: [String], on connection: MDMConnection) throws -> MDMCommand.Confirmation.Approval {
        let product = connection.product
        let shown = MDMCommand.Confirmation(
            action: serials.count == 1 ? product.removeRecordAction : product.removeRecordActionPlural,
            subject: serials.first, count: serials.count, message: product.removeRecordConsequence,
            irreversible: product != .jamfSchool, namesConnection: true,
            connectionName: connection.displayName, isDestructive: true)
        let confirmation = Self.removal(shown, product: product, serials: serials, connectionName: connection.displayName,
                                        destination: connectionDestination(connection))
        return try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "")
    }

    /// The stale-record cleanup. It can span connections, which its message
    /// names ("2 on Jamf School and 1 on Example Intune").
    func staleRemovalConfirmation(reports: [DeviceReport]) -> MDMCommand.Confirmation {
        let entries = staleRecords(in: reports)
        let deletes = entries.contains { connection(for: $0.info)?.product != .jamfSchool }
        let confirmation = MDMCommand.Confirmation(
            action: "Remove Stale Records", subject: entries.first?.serial, count: entries.count,
            message: "Removes \(staleRecordSummary(in: reports)). Each goes the way its product removes records — deleted from Jamf Pro and Intune, moved to the trash in Jamf School. The working records are untouched.",
            irreversible: deletes, connectionName: nil, isDestructive: true)
        // Intune's Delete Record is sent only with an approval: this one
        // confirmation answers for every record in the cleanup.
        guard entries.contains(where: { connection(for: $0.info)?.product == .intune }) else { return confirmation }
        return Self.intuneDeleteRecord(as: confirmation, serials: entries.map(\.serial), connectionName: nil, destination: nil)
    }

    /// Intune's Delete Record is JTKit's command, sent only with the approval
    /// of a confirmation built from its plan. That confirmation shows and asks
    /// exactly what `shown` does (its title, text, button and number to type).
    nonisolated static func intuneDeleteRecord(as shown: MDMCommand.Confirmation, serials: [String],
                                               connectionName: String?,
                                               destination: MDMCommand.Destination?) -> MDMCommand.Confirmation {
        let targets = serials.map { MDMCommand.Target(serial: $0, recordID: "", kind: .computer) }
        var confirmation = MDMCommand.Confirmation(.deleteRecord, plan: MDMCommand.deleteRecord.plan(for: targets, on: .intune),
                                                   on: .intune, connectionName: connectionName, destination: destination)
        confirmation.title = shown.title
        confirmation.message = shown.message
        confirmation.connectionLine = shown.connectionLine
        confirmation.explanation = shown.explanation
        confirmation.actionTitle = shown.actionTitle
        confirmation.isDestructive = shown.isDestructive
        confirmation.asksPINTwice = shown.asksPINTwice
        return confirmation
    }
}

/// One of the six Apple writes as the screens ask for it.
enum AppleWrite: Hashable, Sendable {
    /// Assign to a server, or unassign with nil.
    case setServer(String?)
    case release
    case scheduleMigration(server: String, deadline: Date)
    case updateDeadline(Date)
    case cancelMigration

    var type: ABM.ActivityType {
        switch self {
        case .setServer(let server): server == nil ? .unassign : .assign
        case .release: .release
        case .scheduleMigration: .assignWithMigrationDeadline
        case .updateDeadline: .updateMigrationDeadline
        case .cancelMigration: .cancelMigration
        }
    }

    var serverID: String? {
        switch self {
        case .setServer(let server): server
        case .scheduleMigration(let server, _): server
        default: nil
        }
    }

    var deadline: Date? {
        switch self {
        case .scheduleMigration(_, let deadline), .updateDeadline(let deadline): deadline
        default: nil
        }
    }
}

/// Apple writes, confirmed by JTKit's rules: every dialog names the organization; Release, Assign with
/// Migration Deadline and Update Deadline ask for the number from two
/// devices; Update Deadline warns when the new deadline is earlier.
extension LookupModel {
    /// The devices a write goes to, as the write itself picks them.
    func appleTargets(_ write: AppleWrite, reports: [DeviceReport]) -> [DeviceReport] {
        reports.filter { report in
            guard let abm = report.abm.value else { return false }
            switch write.type {
            case .assign, .release: return !abm.isReleased
            case .unassign: return !abm.isReleased && abm.mdmServerID != nil
            case .assignWithMigrationDeadline: return !abm.isReleased && abm.device.isMdmMigrationCapable == true
            case .updateMigrationDeadline, .cancelMigration: return abm.device.hasActiveMigration
            }
        }
    }

    /// Nil when the write can't go anywhere (no organization, no device).
    func appleConfirmation(_ write: AppleWrite, reports: [DeviceReport]) -> MDMCommand.Confirmation? {
        guard let org = appleActionOrg(for: reports) else { return nil }
        let receiving = appleTargets(write, reports: reports)
        guard !receiving.isEmpty else { return nil }
        let serverName = write.serverID.map { id in mdmServers(for: org).first { $0.id == id }?.name ?? id }
        let current = receiving.count == 1 ? receiving[0].abm.value?.mdmServerName : nil
        let skipped = reports.count - receiving.count
        let explanation = skipped > 0
            ? "\(skipped) of the \(reports.count) selected devices \(Self.skipReason(write.type, org: org.displayName)), so \(skipped == 1 ? "it isn’t" : "they aren’t") included."
            : nil
        return write.type.confirmation(
            serials: receiving.map(\.serial), organization: org.displayName, service: org.kind.service,
            server: serverName, currentServer: current, deadline: write.deadline,
            currentDeadlines: receiving.compactMap { $0.abm.value?.device.migrationDeadline },
            explanation: explanation)
            // tied to this organization; JTKit takes each device once (2.0.0)
            .confirming(.apple(write.type), destination: makeABMClient(for: org)?.commandDestination)
    }

    nonisolated static func skipReason(_ type: ABM.ActivityType, org: String) -> String {
        switch type {
        case .assign, .release: "are released or not in \(org)"
        case .unassign: "have no device management service"
        case .assignWithMigrationDeadline: "can’t be migrated"
        case .updateMigrationDeadline, .cancelMigration: "have no migration in progress"
        }
    }

    /// Sends the write, only with the approval of its confirmation and only
    /// to the devices it counted. `reports` are the ones the confirmation was
    /// built from, kept by the screen when it asked: rows that load or
    /// change while it is open never join the write.
    ///
    /// - Parameter approval: the answered `appleConfirmation(_:reports:)`.
    func perform(_ write: AppleWrite, reports: [DeviceReport],
                 approval: MDMCommand.Confirmation.Approval?) async throws {
        let receiving = appleTargets(write, reports: reports)
        try Self.checkAppleApproval(approval, count: receiving.count)
        switch write {
        case .setServer(let server): try await setMDMServer(reports: receiving, to: server, approval: approval)
        case .release: try await releaseFromABM(reports: receiving, approval: approval)
        case .scheduleMigration(let server, let deadline):
            try await scheduleMigration(reports: receiving, to: server, deadline: deadline, approval: approval)
        case .updateDeadline(let deadline): try await updateMigrationDeadline(reports: receiving, deadline: deadline, approval: approval)
        case .cancelMigration: try await cancelMigration(reports: receiving, approval: approval)
        }
    }

    /// Refuses an Apple write without the approval of its confirmation, or
    /// for another number of devices than it confirmed. An Apple write can't
    /// be called back (Release can't be undone at all), so nothing is sent.
    nonisolated static func checkAppleApproval(_ approval: MDMCommand.Confirmation.Approval?, count: Int) throws {
        guard let approval else {
            throw ActionError(message: "This action needs a confirmation first. Nothing was sent.")
        }
        guard approval.command == nil else {
            throw ActionError(message: "The confirmation was for another action. Nothing was sent.")
        }
        guard approval.deviceCount == count else {
            throw ActionError(message: "The confirmation was for \(deviceCount(approval.deviceCount)), not \(deviceCount(count)). Nothing was sent.")
        }
    }
}

extension MDMCommand.Confirmation {
    /// The dialog's message: the connection, what it does, and why fewer
    /// devices than selected receive it.
    var dialogMessage: String {
        [connectionLine, message, explanation].compactMap { $0 }.joined(separator: "\n\n")
    }
}

/// Reading a secret (JTKit's rules): only a LAPS password
/// rotates when viewed, so only it is asked about first.
extension LookupModel {
    /// "in 1 hour", "shortly afterwards", as Jamf Pro words the rotation. The
    /// interval is an instance setting, read from the server.
    nonisolated static func rotationPhrase(_ interval: TimeInterval?) -> String {
        guard let interval else { return "shortly afterwards" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        return formatter.string(from: interval).map { "in \($0)" } ?? "shortly afterwards"
    }

    /// The question before showing a secret; nil when it shows at once.
    nonisolated static func revealConfirmation(_ secret: JamfPro.Secret, account: String?,
                                               rotationTime: TimeInterval?) -> (title: String, message: String)? {
        secret.confirmation(account: account, rotation: rotationPhrase(rotationTime))
    }
}

extension MDMCommand.Confirmation {
    /// Shown in `CommandConfirmationSheet` rather than a dialog: something
    /// has to be typed, or Restart Computer offers to ask the Mac's user.
    /// A wipe always opens it too, for the devices' Activation Lock, which
    /// fills in while it is open.
    var opensSheet: Bool {
        needsTyping || command?.canNotifyUser == true || command?.isWipe == true
            // Lock's and Lost Mode's message and phone number (2.13.0)
            || (command.flatMap { command in product.map { command.takesMessage(on: $0) } } ?? false)
    }
}
