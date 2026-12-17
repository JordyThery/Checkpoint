import Foundation
import JTKit

// Device commands through Apple Business's built-in device management
// (2.13.0, Apple Business API 2.9, JTKit 1.17.0), and Lost Mode on every
// product. JTKit has the requests, titles, consequences and confirmation
// rules; which commands Checkpoint offers, in which order, and the
// one-organization rule are here.

/// The switches for Apple Business's commands.
enum AppleBusinessCommands {
    /// Lock Computer (2.14.0): one supervised Mac at a time; the unlock PIN
    /// is only in Apple Business's own site (Apple's request and answers have
    /// no PIN field). False removes it from the inspector, the Device menu
    /// and the bulk actions; nothing else changes.
    @MainActor static var offersLock = true
}

extension MDMCommand {
    /// Commands offered for a device in Apple Business's built-in device
    /// management, in the order they are shown; the erase last. Never the
    /// three that set a secret (Set Recovery Lock, Set Firmware Password,
    /// Rotate FileVault Key), and no Lock for Apple Vision Pro until one is
    /// checked by hand.
    ///
    /// Adding or removing one means a row in `docs/permissions.md` and the
    /// README's Permissions tables (`ReadmePermissionsTests`).
    ///
    /// - Parameter family: Apple's product family (Mac, iPhone, iPad,
    ///   AppleTV, Watch, Vision); nil when unknown, which gets the erase only.
    nonisolated static func appleBusinessCommands(for kind: Checkpoint.DeviceKind, family: String?,
                                                  offersLock: Bool) -> [MDMCommand] {
        switch kind {
        case .computer:
            (offersLock ? [.lockComputer] : []) + [.wipeComputer]
        case .mobileDevice:
            isPhoneOrPad(family)
                ? [.clearPasscode, .enableLostMode, .playLostModeSound, .disableLostMode, .wipeMobile]
                : [.wipeMobile]
        }
    }

    /// iPhone or iPad, the only devices Lost Mode and Clear Passcode reach.
    nonisolated static func isPhoneOrPad(_ family: String?) -> Bool {
        guard let family = family?.lowercased() else { return false }
        return family == "iphone" || family == "ipad"
    }
}

extension MDMProduct {
    /// Why the product has no Lost Mode, shown on its dimmed Lost Mode
    /// commands; nil for Jamf Pro, which has it (`MDMCapabilities.lostMode`).
    var lostModeUnavailableReason: String? {
        switch self {
        case .jamfPro: nil
        case .jamfSchool: "Jamf School’s API has no Lost Mode."
        case .intune: "Enabling Lost Mode is in Microsoft Graph beta only; Checkpoint uses v1.0."
        }
    }
}

/// What came of the last command sent through Apple Business to a device in
/// this session, for the inspector's Check Again. Memory only: Apple has no
/// list of executions, so after quitting the device's own state tells.
struct AppleCommandRecord {
    let command: MDMCommand
    let title: String
    let orgID: UUID
    var result: MDMCommand.Result

    /// Whether Check Again can read this device's status: only a send Apple
    /// gave an execution for has one to read (2.14.1). An unconfirmed send
    /// has none.
    func canCheckAgain(_ serial: String) -> Bool {
        result.executions.contains { execution in
            execution.serials.contains { $0.caseInsensitiveCompare(serial) == .orderedSame }
        }
    }

    /// This device's line, e.g. "waiting for the device."
    func line(for serial: String) -> String? {
        result.outcomes.first { $0.target.serial.caseInsensitiveCompare(serial) == .orderedSame }
            .map { $0.outcome.line ?? Self.sentLine($0.outcome) }
    }

    private static func sentLine(_ outcome: MDMCommand.Outcome) -> String {
        switch outcome {
        case .acknowledged: "acknowledged."
        case .sent: "sent."
        default: "not sent."
        }
    }
}

/// A Lock Computer sent to a Mac through Apple Business in this session
/// (2.14.0). Apple answers no details while a Mac is locked, so this is how
/// Checkpoint knows not to offer Lock again. Memory only.
struct AppleLockRecord: Equatable {
    enum State: Equatable {
        /// Sent, not yet acknowledged.
        case waiting
        /// Apple Business didn't confirm the send, or gave no command to
        /// follow (2.14.1): a lock may be waiting, and Check Again has
        /// nothing to read.
        case unconfirmed
        /// The Mac acknowledged it.
        case locked
    }

    var state: State
    /// When the Lock was sent: a details read showing the Mac unlocked with
    /// a check-in after it ends the record (the Mac checked in after the
    /// lock and is unlocked, so someone entered the PIN, or the lock never
    /// arrived and the Mac is readable again).
    var since: Date
}

/// Apple Business didn't confirm the send (a server error or no answer
/// after the request left): the command may have been sent. Shown under its
/// own title, never "Couldn't Send".
struct UnconfirmedCommand: LocalizedError {
    /// "Lock Computer Not Confirmed"
    let title: String
    let message: String
    var errorDescription: String? { message }
}

/// An action that failed, for the window's alert (2.14.1).
struct ActionFailure: Identifiable {
    let id = UUID()
    /// "Action Failed", "Lock Computer Not Confirmed"
    let title: String
    let message: String

    init(_ error: any Error, title: String?) {
        self.title = (error as? UnconfirmedCommand)?.title ?? title ?? "Action Failed"
        message = describe(error)
    }
}

/// What a command did, for the status bar: Apple Business's status summary
/// and device lines; nil for the other products, whose views say "sent to".
struct CommandReport {
    let sent: Int
    let message: String?
    /// A device hasn't answered yet (or Apple's status word is unknown):
    /// sent, not finished. Shown as such, never as a success.
    var incomplete = false
}

extension LookupModel {
    // MARK: Which route

    /// Every selected record is in Apple's built-in device management.
    func isAppleManagedSelection(_ reports: [DeviceReport]) -> Bool {
        let records = reports.compactMap(\.mdm.value)
        return !records.isEmpty && records.allSatisfy(\.managedByApple)
    }

    /// The one Apple Business organization a command for these records goes
    /// to, from the records themselves (a built-in record's connection is its
    /// organization), never from the toolbar.
    func appleCommandOrg(for reports: [DeviceReport]) -> ABMConfig? {
        guard isAppleManagedSelection(reports) else { return nil }
        let ids = Set(reports.compactMap { $0.mdm.value?.connectionID })
        guard ids.count == 1, let id = ids.first, let org = abmOrgs.first(where: { $0.id == id }),
              org.kind == .business else { return nil }
        return org
    }

    /// Why no command can go to these records through Apple Business, or nil.
    func appleCommandUnavailableReason(for reports: [DeviceReport]) -> String? {
        guard isAppleManagedSelection(reports) else { return nil }
        if let org = appleCommandOrg(for: reports) {
            // the rows may be another organization's than the one now saved
            return editedConnections.contains(org.id) ? Self.editedOrganizationMessage(org.displayName) : nil
        }
        let ids = Set(reports.compactMap { $0.mdm.value?.connectionID })
        let names = ids.map { id in abmOrgs.first { $0.id == id }?.displayName ?? "an organization no longer configured" }.sorted()
        if ids.count > 1 {
            return "The selected devices are in \(names.formatted(.list(type: .and))). "
                + "Commands through Apple Business work in one organization at a time, so narrow the selection to one of them."
        }
        guard let id = ids.first, let org = abmOrgs.first(where: { $0.id == id }) else {
            return "The organization these devices were found in is no longer configured, so no command can be sent."
        }
        return org.kind == .school ? "Apple School Manager has no device commands." : nil
    }

    /// "“Lab Org” was changed after these devices were looked up. …"
    nonisolated static func editedOrganizationMessage(_ name: String) -> String {
        "“\(name)” was changed after these devices were looked up. Look them up again before sending a command."
    }

    /// Why no command can be sent for this selection, or nil: the Apple
    /// Business route's reason, else the MDM connection's.
    func commandRouteUnavailableReason(for reports: [DeviceReport]) -> String? {
        isAppleManagedSelection(reports) ? appleCommandUnavailableReason(for: reports) : mdmActionUnavailableReason(for: reports)
    }

    /// The product a command for these records goes through.
    func commandProduct(for reports: [DeviceReport]) -> MDMCommand.Product {
        isAppleManagedSelection(reports) ? .appleBusiness : (mdmActionConnection(for: reports)?.product ?? mdmProduct).commandProduct
    }

    /// Where the command goes, for "sent to N devices in …".
    func commandPlaceLabel(for reports: [DeviceReport]) -> String {
        if isAppleManagedSelection(reports) { return appleCommandOrg(for: reports)?.displayName ?? "Apple Business" }
        return (mdmActionConnection(for: reports)?.product ?? mdmProduct).label
    }

    // MARK: Which commands

    /// The commands the inspector and the Device menu offer for one record,
    /// in order.
    func commands(for report: DeviceReport) -> [MDMCommand] {
        guard let info = report.mdm.value else { return [] }
        if info.managedByApple {
            // Apple Business only: Apple School Manager has no device commands
            guard abmOrgs.first(where: { $0.id == info.connectionID })?.kind == .business else { return [] }
            return MDMCommand.appleBusinessCommands(for: info.kind, family: report.abm.value?.device.productFamily,
                                                    offersLock: offersAppleLock)
        }
        return MDMCommand.commands(for: info.kind, product: product(for: report))
    }

    /// Whether the command is offered for this record.
    func offers(_ command: MDMCommand, for report: DeviceReport) -> Bool {
        commands(for: report).contains(command)
    }

    /// Display order when a mixed selection is shown, with Apple Business's
    /// commands where the switch allows them.
    var commandsInDisplayOrder: [MDMCommand] {
        MDMCommand.allInDisplayOrder
    }

    /// Why the command can't be sent for these records, or nil: the route,
    /// the connection, a product without Lost Mode.
    func commandUnavailableReason(_ command: MDMCommand, reports: [DeviceReport]) -> String? {
        if let reason = commandRouteUnavailableReason(for: reports) { return reason }
        if isAppleManagedSelection(reports) {
            // each Mac gets its own unlock PIN, shown only in Apple Business
            if command == .lockComputer, reports.filter({ offers(command, for: $0) }).count > 1 {
                return Self.appleLockOneMacMessage
            }
            return nil
        }
        if command.isLostMode, let reason = (mdmActionConnection(for: reports)?.product ?? mdmProduct).lostModeUnavailableReason {
            return reason
        }
        return unavailabilityReason(for: command, reports: reports)
    }

    /// Why this command would do nothing to this device, from what
    /// Checkpoint knows of it, or nil. What it can't know beforehand the
    /// device or Apple refuses, and the reason is shown then.
    func commandInapplicability(_ command: MDMCommand, for report: DeviceReport) -> String? {
        guard let info = report.mdm.value else { return nil }
        let product: MDMCommand.Product = info.managedByApple ? .appleBusiness : product(for: report).commandProduct
        if command == .clearPasscode, info.security?.passcodePresent == false {
            return "This device has no passcode set."
        }
        if command.isLostMode || command.needsSupervision(on: product) {
            if let family = report.abm.value?.device.productFamily, !MDMCommand.isPhoneOrPad(family), command.isLostMode {
                return "Lost Mode is for iPhone and iPad."
            }
            if isSupervised(report) == false {
                if command.isLostMode { return "Lost Mode needs a supervised device." }
                let kind = command == .lockComputer ? "Mac" : "device"
                return "\(command.title(on: product)) through Apple Business needs a supervised \(kind)."
            }
        }
        if command == .lockComputer, product == .appleBusiness {
            if appleManagedState(for: report)?.isLocked == true { return "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in." }
            switch appleLockRecord(for: report)?.state {
            case .locked?: return "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in."
            case .waiting?: return "A lock is already waiting for this Mac."
            case .unconfirmed?: return Self.appleLockUnconfirmedReason
            case nil: break
            }
            // Apple answers no details while a Mac is locked or being erased:
            // a second Lock would be rejected or come too late (2.14.1)
            if let key = report.mdm.value?.key, appleDetailsUnavailable.contains(key) {
                return Self.appleLockUnreportedReason
            }
        }
        // Apple has no detail for the device yet (just enrolled): it can't be
        // in Lost Mode, and Apple refuses commands to it without a reason
        if product == .appleBusiness, command == .disableLostMode || command == .playLostModeSound || command == .lockComputer,
           appleDetailsMissing.contains(info.key) {
            return Self.appleDetailMissingReason
        }
        switch (command, lostModeState(for: report)) {
        case (.enableLostMode, true?): return "The device is already in Lost Mode."
        case (.disableLostMode, false?), (.playLostModeSound, false?): return "The device isn’t in Lost Mode."
        // Apple: Clear Passcode isn't for a device in Lost Mode (error 12078)
        case (.clearPasscode, true?) where product == .appleBusiness: return MDMCommand.inLostModeMessage
        default: break
        }
        return nil
    }

    /// Why Play Lost Mode Sound, Disable Lost Mode and Lock Computer are
    /// dimmed for a device Apple has no detail for yet.
    nonisolated static let appleDetailMissingReason =
        "Apple Business doesn’t have this device’s details yet. This can take a few minutes after enrollment."

    /// Why Lock Computer is dimmed after a send Apple Business didn't confirm.
    nonisolated static let appleLockUnconfirmedReason =
        "A lock may already be waiting for this Mac: Apple Business didn’t confirm the last one. Check the Mac in Apple Business. Lock is offered again once the Mac checks in unlocked."

    /// Why Lock Computer is dimmed while Apple can't report the Mac.
    nonisolated static let appleLockUnreportedReason =
        "Apple Business can’t report this Mac’s state right now, which it does while a Mac is locked or being erased."

    /// Why Lock Computer through Apple Business is dimmed for several Macs.
    nonisolated static let appleLockOneMacMessage =
        "Lock Computer through Apple Business goes to one Mac at a time: each Mac gets its own unlock PIN in Apple Business."

    // MARK: Lock Computer through Apple Business

    /// The Lock Computer sent to this Mac through Apple Business in this
    /// session, until a details read shows it unlocked again.
    func appleLockRecord(for report: DeviceReport) -> AppleLockRecord? {
        guard let info = report.mdm.value, info.managedByApple, let orgID = info.connectionID else { return nil }
        return appleLockRecords[Self.appleCommandKey(orgID: orgID, serial: report.serial)]
    }

    /// Keeps what a Lock Computer's outcomes say of each Mac's lock.
    ///
    /// The record keeps the time of the send (`since`), also when Check
    /// Again later reads the lock acknowledged: an unlock and check-in that
    /// happened before Check Again still end it (2.14.1).
    ///
    /// - Parameter checkedAgain: from Check Again, where a refusal or failure
    ///   ends a waiting lock; at a send it leaves an earlier one in place.
    func noteAppleLock(_ result: MDMCommand.Result, orgID: UUID, checkedAgain: Bool) {
        let now = appleNow
        for item in result.outcomes {
            let key = Self.appleCommandKey(orgID: orgID, serial: item.target.serial)
            let since = appleLockRecords[key]?.since ?? now
            // Apple gave no command to follow for this Mac: nothing to check again
            let followed = result.executions.contains { execution in
                execution.serials.contains { $0.caseInsensitiveCompare(item.target.serial) == .orderedSame }
            }
            switch item.outcome {
            case .acknowledged:
                if appleLockRecords[key]?.state != .locked { appleLockRecords[key] = AppleLockRecord(state: .locked, since: since) }
            case .unconfirmed:
                if appleLockRecords[key] == nil { appleLockRecords[key] = AppleLockRecord(state: .unconfirmed, since: now) }
            case .sent, .waitingForDevice, .reported:
                if appleLockRecords[key] == nil {
                    appleLockRecords[key] = AppleLockRecord(state: followed ? .waiting : .unconfirmed, since: now)
                }
            case .failed, .rejected, .notProcessed:
                if checkedAgain, appleLockRecords[key]?.state == .waiting { appleLockRecords[key] = nil }
            case .skipped:
                break
            }
        }
    }

    /// What a details read says of a lock Checkpoint sent (2.14.1). A Mac
    /// reported locked is locked, whoever locked it. A Mac shown unlocked
    /// with a check-in after the send has no lock: someone entered the PIN,
    /// or a lock that was waiting (or may have been) never arrived. Apple
    /// answers no details at all while a Mac is locked, so a readable,
    /// unlocked detail after the send is real evidence.
    func settleAppleLock(_ detail: ABMManagedDeviceDetail, orgID: UUID, serial: String) {
        let key = Self.appleCommandKey(orgID: orgID, serial: serial)
        guard let record = appleLockRecords[key] else { return }
        if detail.isLocked == true {
            if record.state != .locked { appleLockRecords[key] = AppleLockRecord(state: .locked, since: record.since) }
            return
        }
        guard detail.isLocked == false,
              let checkIn = detail.lastCheckInDateTime.flatMap(DateFormatting.parseISO), checkIn > record.since else { return }
        appleLockRecords[key] = nil
    }

    /// The status line after Lock Computer reached a Mac: where its PIN is.
    nonisolated static func withAppleLockPINNote(_ message: String?, _ command: MDMCommand,
                                                 _ result: MDMCommand.Result) -> String? {
        guard command == .lockComputer, result.outcomes.contains(where: { $0.outcome == .acknowledged }) else { return message }
        return [message, MDMCommand.appleLockPINNote].compactMap { $0 }.joined(separator: "\n")
    }

    // MARK: What Checkpoint knows of the device

    /// The built-in device's detail, kept from the inspector's read for this
    /// session (memory only).
    func appleManagedState(for report: DeviceReport) -> ABMManagedDeviceDetail? {
        guard let info = report.mdm.value, info.managedByApple else { return nil }
        return appleManagedStates[info.key]
    }

    /// In Lost Mode: Jamf Pro's mobile record, or Apple's built-in detail;
    /// nil where Checkpoint doesn't know, never false.
    func lostModeState(for report: DeviceReport) -> Bool? {
        guard let info = report.mdm.value else { return nil }
        return info.managedByApple ? appleManagedState(for: report)?.isInLostMode : info.lostModeEnabled
    }

    func isSupervised(_ report: DeviceReport) -> Bool? {
        guard let info = report.mdm.value else { return nil }
        return info.managedByApple ? appleManagedState(for: report)?.isSupervised : info.isSupervised
    }

    /// The selection as Apple Business targets: serial number, kind, and
    /// supervision where the detail was read.
    ///
    /// - Parameter command: only the devices it is offered for (e.g. Clear
    ///   Passcode and Lost Mode for iPhone and iPad, not an Apple TV), so the
    ///   confirmation's count is the button's.
    func appleCommandTargets(_ reports: [DeviceReport], for command: MDMCommand? = nil) -> [MDMCommand.Target] {
        reports.compactMap { report in
            guard let info = report.mdm.value, info.managedByApple else { return nil }
            if let command, !offers(command, for: report) { return nil }
            return .appleBusiness(serial: report.serial, kind: info.kind.commandKind, supervised: isSupervised(report))
        }
    }

    /// The organization or connection a command's confirmation is tied to,
    /// when JTKit asks for one (every Apple Business command, Lost Mode).
    func commandDestination(_ command: MDMCommand, reports: [DeviceReport]) -> MDMCommand.Destination? {
        let product = commandProduct(for: reports)
        guard command.needsDestination(on: product) else { return nil }
        if product == .appleBusiness {
            return appleCommandOrg(for: reports).flatMap { makeABMClient(for: $0) }?.commandDestination
        }
        return mdmActionConnection(for: reports).flatMap { connectionDestination($0) }
    }

    /// The connection a confirmation is tied to (JTKit 2.0.0): its approval
    /// is refused by every other one. Nil when its client can't be made.
    func connectionDestination(_ connection: MDMConnection) -> MDMCommand.Destination? {
        switch connection.product {
        case .jamfPro: makeJamfClient(for: connection)?.commandDestination
        case .jamfSchool: makeJamfSchoolClient(for: connection)?.commandDestination
        case .intune: makeIntuneClient(for: connection)?.commandDestination
        }
    }

    // MARK: Sending through Apple Business

    /// Sends the command through Apple Business and reads its status for up
    /// to 30 seconds (JTKit). One Action entry; the outcome is kept for
    /// Check Again; the devices' detail is read again by the inspector.
    func sendAppleCommand(_ command: MDMCommand, reports: [DeviceReport],
                          approval: MDMCommand.Confirmation.Approval?) async throws -> CommandReport {
        if let reason = appleCommandUnavailableReason(for: reports) { throw ActionError(message: reason) }
        guard let org = appleCommandOrg(for: reports) else {
            throw ActionError(message: "None of the selected devices are in Apple Business’s device management.")
        }
        let title = command.title(on: .appleBusiness)
        // Under tests no Apple Business command is sent: never a live command.
        try guards(for: .apple(org)).commands.check(command,
            "\(title) (Apple Business), \(Self.deviceCount(reports.map(\.serial)))")
        guard let abm = makeABMClient(for: org) else {
            throw ActionError(message: "No private key is saved for “\(org.displayName)”.")
        }
        let targets = appleCommandTargets(reports, for: command)
        guard targets.contains(where: { command.applies(to: $0.kind, on: .appleBusiness) }) else {
            throw ActionError(message: "\(title) doesn’t apply to any of the selected devices.")
        }
        // one Mac at a time, also when the dimmed button is bypassed
        if command == .lockComputer, targets.count > 1 { throw ActionError(message: Self.appleLockOneMacMessage) }
        let service = org.kind.activityService.label
        let result: MDMCommand.Result
        do {
            result = try await withAppleCommandStop(title) {
                try await abm.sendCommand(command, to: targets, approval: approval)
            }
        } catch where Stopping.isStop(error) {
            let outcomes = targets.map { MDMCommand.DeviceOutcome(target: $0, outcome: .skipped(.stopped)) }
            log.recordCommand(title, outcomes: outcomes, service: service, connection: org.displayName)
            throw StoppedRun(sent: 0, notSent: outcomes.count)
        } catch {
            log.recordCommand(title, outcomes: targets.map { .init(target: $0, outcome: .failed(describe(error))) },
                              failure: describe(error), service: service, connection: org.displayName)
            throw error
        }
        log.recordCommand(title, outcomes: result.outcomes, warning: result.warning,
                          service: service, connection: org.displayName)
        keep(AppleCommandRecord(command: command, title: title, orgID: org.id, result: result), for: reports)
        if command == .lockComputer { noteAppleLock(result, orgID: org.id, checkedAgain: false) }
        let report = try Self.appleCommandReport(title, result)
        return CommandReport(sent: report.sent, message: Self.withAppleLockPINNote(report.message, command, result),
                             incomplete: report.incomplete)
    }

    /// Runs the send (and its status watch) so the status bar can say what
    /// is going on and Stop it. Stop cancels it: JTKit then keeps what was
    /// sent as sent (a group on its way is "may have been sent", one waiting
    /// for Apple's limit isn't sent, a stopped watch leaves the devices sent).
    func withAppleCommandStop(_ title: String,
                              _ operation: @escaping @Sendable () async throws -> MDMCommand.Result) async throws -> MDMCommand.Result {
        let task = Task { try await operation() }
        appleCommandProgress = "\(title): sending through Apple Business and reading the devices’ answers…"
        appleCommandStop = { task.cancel() }
        defer {
            appleCommandProgress = nil
            appleCommandStop = nil
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stop's help, in the status bar and the inspector.
    nonisolated static let appleCommandStopHelp =
        "Stop waiting for Apple Business. A command already sent stays sent; use Check Again later to read its status."

    /// Stop in the status bar while a command goes through Apple Business.
    func stopAppleCommand() {
        appleCommandStop?()
    }

    /// The last command through Apple Business that every one of these
    /// devices shares (the same executions), for the bulk inspector's
    /// Check Again; nil when they differ or one has none.
    func sharedAppleCommand(for reports: [DeviceReport]) -> AppleCommandRecord? {
        let records = reports.map { lastAppleCommand(for: $0) }
        guard let first = records.first ?? nil, !first.result.executions.isEmpty else { return nil }
        let executions = first.result.executions.map(\.id)
        return records.allSatisfy { $0?.result.executions.map(\.id) == executions } ? first : nil
    }

    /// Check Again for several devices that share their last command: one
    /// status read per execution, nothing sent.
    func checkAppleCommandAgain(for reports: [DeviceReport]) async throws -> CommandReport {
        guard reports.count > 1 else {
            guard let report = reports.first else { throw ActionError(message: "No device is selected.") }
            return try await checkAppleCommandAgainReport(for: report)
        }
        guard let shared = sharedAppleCommand(for: reports), let report = reports.first(where: { shared.canCheckAgain($0.serial) })
                ?? reports.first else {
            throw ActionError(message: "These devices didn’t get the same command. Select one device to check its command.")
        }
        let single = try await checkAppleCommandAgainReport(for: report)
        guard let record = lastAppleCommand(for: report) else { return single }
        let summary = record.result.statusSummary.map { "\(record.title): \($0)" } ?? "\(record.title): checked."
        return CommandReport(sent: single.sent, message: summary, incomplete: Self.isIncomplete(record.result))
    }

    /// Check Again with how it went, for the outcome row.
    func checkAppleCommandAgainReport(for report: DeviceReport) async throws -> CommandReport {
        let message = try await checkAppleCommandAgain(for: report)
        let incomplete = lastAppleCommand(for: report).map { Self.isIncomplete($0.result) } ?? false
        return CommandReport(sent: 0, message: message, incomplete: incomplete)
    }

    /// A device hasn't answered, or answered with a word Checkpoint doesn't know.
    nonisolated static func isIncomplete(_ result: MDMCommand.Result) -> Bool {
        result.outcomes.contains { item in
            switch item.outcome {
            case .waitingForDevice, .reported: true
            default: false
            }
        }
    }

    /// Reads the status of this device's last command once more; nothing is
    /// sent. The new status is kept and said in the status bar.
    func checkAppleCommandAgain(for report: DeviceReport) async throws -> String {
        guard var record = lastAppleCommand(for: report),
              let org = abmOrgs.first(where: { $0.id == record.orgID }), let abm = makeABMClient(for: org) else {
            throw ActionError(message: "There is no command to check for \(report.serial).")
        }
        // an unconfirmed send has no command at Apple to read (2.14.1)
        guard record.canCheckAgain(report.serial) else {
            throw ActionError(message: "Apple Business didn’t confirm \(record.title) for \(report.serial), so there is no status to read. Check the device in Apple Business.")
        }
        let executions = record.result.executions.map(\.id)
        record.result = try await abm.checkAgain(record.result)
        let serials = record.result.outcomes.map(\.target.serial)
        // only devices whose last command is still this one: a device sent
        // another command since keeps that one for its own Check Again
        for serial in serials {
            let key = Self.appleCommandKey(orgID: org.id, serial: serial)
            if appleCommandRecords[key]?.result.executions.map(\.id) == executions { appleCommandRecords[key] = record }
        }
        if record.command == .lockComputer { noteAppleLock(record.result, orgID: org.id, checkedAgain: true) }
        // this device's detail is read again
        if let key = report.mdm.value?.key { appleManagedStates[key] = nil }
        appleDetailRevision += 1
        let summary = record.result.statusSummary ?? ""
        log.append(.action("Checked \(record.title) again: \(summary)", service: org.kind.activityService.label,
                           connection: org.displayName, devices: serials))
        let line = "\(record.title): \(record.line(for: report.serial).map { "\(report.serial): \($0)" } ?? summary)"
        return Self.withAppleLockPINNote(line, record.command, record.result) ?? line
    }

    /// This device's last command through Apple Business in this session.
    func lastAppleCommand(for report: DeviceReport) -> AppleCommandRecord? {
        guard let info = report.mdm.value, info.managedByApple, let orgID = info.connectionID else { return nil }
        return appleCommandRecords[Self.appleCommandKey(orgID: orgID, serial: report.serial)]
    }

    private func keep(_ record: AppleCommandRecord, for reports: [DeviceReport]) {
        for item in record.result.outcomes where item.outcome.reachedDevice || item.outcome == .unconfirmed {
            appleCommandRecords[Self.appleCommandKey(orgID: record.orgID, serial: item.target.serial)] = record
        }
        // only these devices' detail is read again
        for report in reports { if let key = report.mdm.value?.key { appleManagedStates[key] = nil } }
        appleDetailRevision += 1
    }

    nonisolated static func appleCommandKey(orgID: UUID, serial: String) -> String {
        "\(orgID.uuidString)|\(serial.uppercased())"
    }

    /// The status bar's text for a command sent through Apple Business:
    /// "Lock Computer: 2 acknowledged, 1 waiting for the device." and a line
    /// for each device not acknowledged. Throws `ActionError` when a device
    /// failed or Apple didn't accept it, `UnconfirmedCommand` when Apple
    /// didn't confirm the send, and otherwise, after a stop, `StoppedRun`
    /// ("Stopped: n sent, m not sent.", a stop, never a failure): a sent
    /// device is never counted failed.
    nonisolated static func appleCommandReport(_ title: String, _ result: MDMCommand.Result) throws -> CommandReport {
        let summary = result.statusSummary.map { "\(title): \($0)" }
        let lines = [summary, result.problems].compactMap { $0 }
        let wasStopped = result.wasStopped || result.watchWasStopped
        let stopped = StoppedRun(sent: result.sent.count, notSent: result.stopped.count)
        let message = ((wasStopped ? [stopped.errorDescription ?? ""] : []) + lines).joined(separator: "\n")
        let failed = result.outcomes.contains { item in
            switch item.outcome {
            case .failed, .rejected, .notProcessed: true
            default: false
            }
        }
        if failed {
            throw ActionError(message: message)
        }
        if result.outcomes.contains(where: { $0.outcome == .unconfirmed }) {
            throw UnconfirmedCommand(title: "\(title) Not Confirmed", message: message)
        }
        if wasStopped {
            throw StoppedRun(sent: stopped.sent, notSent: stopped.notSent,
                             detail: lines.isEmpty ? nil : lines.joined(separator: "\n"))
        }
        return CommandReport(sent: result.sent.count,
                             message: lines.isEmpty ? "\(title): sent." : lines.joined(separator: "\n"),
                             incomplete: isIncomplete(result))
    }
}
