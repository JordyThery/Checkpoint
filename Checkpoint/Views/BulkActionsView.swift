import JTKit
import SwiftUI

/// Inspector pane shown when several devices are selected: runs the same
/// actions as the single-device view against the whole selection at once,
/// including MDM remote commands. Every action asks for confirmation and
/// states how many devices it affects.
struct BulkActionsView: View {
    @Environment(LookupModel.self) private var model
    let reports: [DeviceReport]

    @State private var mdmSelection: BulkChoice = .none
    @State private var migrationDeadline = Date().addingTimeInterval(7 * 24 * 60 * 60)
    @State private var computerPrestageSelection: BulkChoice = .none
    @State private var mobilePrestageSelection: BulkChoice = .none
    @State private var siteSelection: BulkChoice = .none
    /// Jamf School location, that product's equivalent of a site.
    @State private var locationSelection: BulkChoice = .none
    @State private var isWorking = false
    /// Check Again is reading: its button shows a spinner.
    @State private var isCheckingAgain = false
    /// The failure alert's title for the action that failed.
    @State private var pending: PendingAction?
    /// The selection as it was when the pending dialog was asked: the dialog
    /// shows these devices and the action goes to them, even when rows load
    /// or change while it is open.
    @State private var pendingReports: [DeviceReport] = []
    /// A confirmation with something to type (a PIN, the number of devices).
    @State private var typed: TypedConfirmation?

    /// A picker value for a mixed selection: a concrete target, explicitly
    /// none, or "Multiple" when the selected devices currently differ.
    private enum BulkChoice: Hashable {
        case mixed
        case none
        case value(String)

        var appliedID: String? {
            if case .value(let id) = self { return id }
            return nil
        }
    }

    private enum PendingAction {
        case applyMDM
        case unassignMDM
        case release
        case scheduleMigration
        case updateDeadline
        case cancelMigration
        case applyComputerPrestage
        case applyMobilePrestage
        case applySite
        case applyLocation
        case deleteRecord
        case removeStaleRecords
        case command(MDMCommand)
    }


    /// The one connection every selected record is on, or nil when the
    /// selection spans several — in which case the MDM controls are replaced
    /// by the reason, the way the Apple section handles two organizations.
    private var actionConnection: MDMConnection? {
        model.mdmActionConnection(for: reports)
    }

    private var actionProduct: MDMProduct {
        actionConnection?.product ?? model.mdmProduct
    }

    /// A report whose record names the acting connection, for the pickers'
    /// name lists. Only consulted when the selection resolves to one
    /// connection, so any record-bearing report answers alike.
    private var referenceReport: DeviceReport? {
        reports.first { $0.mdm.value != nil }
    }

    private var actionSites: [JamfSite] {
        referenceReport.map { model.sites(for: $0) } ?? []
    }

    private var actionLocations: [JamfSchoolLocation] {
        referenceReport.map { model.locations(for: $0) } ?? []
    }

    private func actionPrestages(kind: DeviceKind) -> [JamfPrestage] {
        guard let referenceReport else { return [] }
        return kind == .computer ? model.prestages(for: referenceReport) : model.mobilePrestages(for: referenceReport)
    }

    /// Records the combined lookup settled as stale, the bulk cleanup's input.
    private var staleEntries: [(serial: String, info: ManagedDeviceInfo)] {
        model.staleRecords(in: reports)
    }

    /// Devices that are in an Apple organization and not released, the ones
    /// Apple actions can touch.
    private var abmCount: Int {
        reports.filter { $0.abm.value.map { !$0.isReleased } ?? false }.count
    }

    /// Devices currently assigned to an MDM server, the only ones unassigning affects.
    private var assignedCount: Int {
        reports.filter { report in
            report.abm.value.map { !$0.isReleased && $0.mdmServerID != nil } ?? false
        }.count
    }

    /// Devices Apple reports as eligible for a device management service migration.
    private var migratableCount: Int {
        reports.filter { $0.abm.value?.device.isMdmMigrationCapable == true }.count
    }

    /// Devices with a migration already under way.
    private var migratingCount: Int {
        reports.filter { $0.abm.value?.device.hasActiveMigration == true }.count
    }

    /// Apple rejects anything beyond 90 days.
    private var migrationDeadlineRange: ClosedRange<Date> {
        let now = Date()
        return now...now.addingTimeInterval(ABMClient.maximumMigrationDeadline)
    }

    /// Devices with an MDM record (computer or mobile device).
    private var managedCount: Int {
        reports.filter { $0.mdm.value != nil }.count
    }

    private var computerCount: Int {
        reports.filter { $0.deviceKind == .computer }.count
    }

    private var mobileCount: Int {
        reports.filter { $0.deviceKind == .mobileDevice }.count
    }

    /// "Couldn’t load" and why, as the single-device inspector shows it.
    private func prestageReadFailure(_ message: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            WarningLabel("Couldn’t load")
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    /// Why the PreStage of a selected record of this kind is unknown.
    private func prestageReadError(_ kind: DeviceKind) -> String? {
        reports.lazy.filter { $0.deviceKind == kind }.compactMap { $0.mdm.value?.prestageReadError }.first
    }

    private var reportIDs: [String] {
        reports.map(\.id)
    }

    private func commandCount(_ command: MDMCommand) -> Int {
        reports.filter { model.offers(command, for: $0) }.count
    }

    /// The product the selection's commands go through: Apple Business for
    /// records in its built-in device management.
    private var commandProduct: MDMCommand.Product {
        model.commandProduct(for: reports)
    }

    /// Why the command is dimmed for the selection, or nil.
    private func commandUnavailable(_ command: MDMCommand) -> String? {
        if let reason = model.commandUnavailableReason(command, reports: reports) { return reason }
        // dimmed when no selected device can take it, with the reason they share
        let offered = reports.filter { model.offers(command, for: $0) }
        let reasons = offered.map { model.commandInapplicability(command, for: $0) }
        guard !reasons.isEmpty, reasons.allSatisfy({ $0 != nil }) else { return nil }
        return reasons.first ?? nil
    }

    // MARK: Current shared state across the selection

    private var currentMDMState: BulkChoice {
        var values = Set<String?>()
        for report in reports {
            if let abm = report.abm.value, !abm.isReleased {
                values.insert(abm.mdmServerID)
            }
        }
        if values.isEmpty { return .none }
        if values.count == 1 { return values.first!.map(BulkChoice.value) ?? .none }
        return .mixed
    }

    /// PreStages every selected device of the kind can join: filtered to the
    /// shared device-enrollment (ADE) instance when the selection has exactly
    /// one, the full list otherwise.
    private func prestageOptions(kind: DeviceKind) -> [JamfPrestage] {
        let all = actionPrestages(kind: kind)
        let instances = Set(
            reports
                .filter { $0.deviceKind == kind && $0.mdm.value != nil }
                .compactMap { model.adeInstance(for: $0) }
        )
        guard instances.count == 1, let instance = instances.first else { return all }
        let matching = all.filter { $0.enrollmentInstanceID == instance }
        return matching.isEmpty ? all : matching
    }

    private func currentPrestageState(kind: DeviceKind) -> BulkChoice {
        var values = Set<String?>()
        for report in reports where report.deviceKind == kind {
            values.insert(report.mdm.value?.prestageID)
        }
        if values.isEmpty { return .none }
        if values.count == 1 { return values.first!.map(BulkChoice.value) ?? .none }
        return .mixed
    }

    private var currentSiteState: BulkChoice {
        var values = Set<String>()
        for report in reports {
            if let info = report.mdm.value {
                values.insert(info.siteID ?? "-1")
            }
        }
        if values.isEmpty { return .none }
        if values.count == 1 { return values.first == "-1" ? .none : .value(values.first!) }
        return .mixed
    }

    private var currentLocationState: BulkChoice {
        var values = Set<String?>()
        for report in reports {
            if let info = report.mdm.value {
                values.insert(info.locationID)
            }
        }
        if values.isEmpty { return .none }
        if values.count == 1 { return values.first!.map(BulkChoice.value) ?? .none }
        return .mixed
    }

    /// The Apple side of the bulk inspector.
    ///
    /// Every Apple action names a device management service, and a service
    /// belongs to one organization, so a selection spanning two has nothing
    /// valid to send. The reason replaces the controls rather than disabling
    /// them: a picker whose options have gone would not match its own
    /// selection, and six dimmed buttons say less than one sentence.
    @ViewBuilder
    private var appleSection: some View {
        if let reason = model.appleActionUnavailableReason(for: reports) {
            Label {
                Text(reason)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.callout)
        } else {
            appleActions
        }
    }

    /// The Apple actions themselves, shown only once the selection resolves
    /// to one organization.
    @ViewBuilder
    private var appleActions: some View {
        let appleServers = model.mdmServers(for: model.appleActionOrg(for: reports))
        bulkPicker(
            "Device Management Service",
            selection: $mdmSelection,
            currentState: currentMDMState,
            noneLabel: "Unassigned",
            options: appleServers.map { ($0.id, $0.name) }
        )
        Button(counted("Apply MDM Assignment", abmCount)) { ask(.applyMDM) }
            .disabled(abmCount == 0 || mdmSelection == .mixed || mdmSelection == currentMDMState)
        Button(counted("Unassign from Device Management Service", assignedCount)) { ask(.unassignMDM) }
            .disabled(assignedCount == 0)
        if migratableCount > 0 {
            DatePicker("Migration Deadline", selection: $migrationDeadline, in: migrationDeadlineRange)
            Button(counted("Assign with Migration Deadline", migratableCount)) { ask(.scheduleMigration) }
                .disabled(mdmSelection.appliedID == nil || mdmSelection == .mixed || mdmSelection == currentMDMState)
        }
        if migratingCount > 0 {
            Button(counted("Update Deadline", migratingCount)) { ask(.updateDeadline) }
            Button(counted("Cancel Migration", migratingCount), role: .destructive) { ask(.cancelMigration) }
        }
        let releaseUnavailable = model.releaseUnavailabilityReason(for: reports)
        // Named after the organization being released from, as the
        // single-device button is, rather than after the service.
        let releaseFrom = model.appleActionOrg(for: reports)?.displayName ?? model.appleScopeLabel
        Button(counted("Release from \(releaseFrom)", abmCount), role: .destructive) { ask(.release) }
            .disabled(abmCount == 0 || releaseUnavailable != nil)
            .help(releaseUnavailable ?? "")
            .accessibilityHint(releaseUnavailable ?? "")
        if let releaseUnavailable {
            Text(releaseUnavailable)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The device management side of the bulk inspector.
    ///
    /// Each control is gated on what the connected product can do, so a Jamf
    /// School server offers a location change where a Jamf Pro one offers a
    /// site and two PreStage pickers, and neither shows the other's controls
    /// disabled.
    @ViewBuilder
    private var mdmSection: some View {
        let capabilities = actionConnection?.capabilities ?? model.mdmCapabilities
        if capabilities.contains(.sites), managedCount > 0, !actionSites.isEmpty {
            bulkPicker("Site", selection: $siteSelection, currentState: currentSiteState, noneLabel: "None", options: actionSites.map { ($0.id, $0.name) })
            Button(counted("Apply Site", siteMoveCount)) { ask(.applySite) }
                .disabled(siteSelection == .mixed || siteSelection == currentSiteState || siteMoveCount == 0)
        }
        if capabilities.contains(.locations), managedCount > 0, !actionLocations.isEmpty {
            bulkPicker("Location", selection: $locationSelection, currentState: currentLocationState, noneLabel: "None", options: actionLocations.map { ($0.id, $0.name) })
            Button(counted("Apply Location", locationMoveCount)) { ask(.applyLocation) }
                .disabled(locationSelection.appliedID == nil || locationSelection == .mixed || locationSelection == currentLocationState
                          || locationMoveCount == 0)
        }
        if capabilities.contains(.prestageScope) {
            // A selected record whose PreStage couldn't be read: its PreStage
            // is unknown, so no picker that would read "None" (2.14.1)
            if let error = prestageReadError(.computer) {
                LabeledContent("Computer PreStage") { prestageReadFailure(error) }
            } else if computerCount > 0 {
                bulkPicker("Computer PreStage", selection: $computerPrestageSelection, currentState: currentPrestageState(kind: .computer), noneLabel: "None", options: prestageOptions(kind: .computer).map { ($0.id, $0.displayName) })
                Button(counted("Apply PreStage", prestageMoveCount(.computer))) { ask(.applyComputerPrestage) }
                    .disabled(computerPrestageSelection == .mixed || computerPrestageSelection == currentPrestageState(kind: .computer)
                              || prestageMoveCount(.computer) == 0)
            }
            if let error = prestageReadError(.mobileDevice) {
                LabeledContent("Mobile Device PreStage") { prestageReadFailure(error) }
            } else if mobileCount > 0 {
                bulkPicker("Mobile Device PreStage", selection: $mobilePrestageSelection, currentState: currentPrestageState(kind: .mobileDevice), noneLabel: "None", options: prestageOptions(kind: .mobileDevice).map { ($0.id, $0.displayName) })
                Button(counted("Apply PreStage", prestageMoveCount(.mobileDevice))) { ask(.applyMobilePrestage) }
                    .disabled(mobilePrestageSelection == .mixed || mobilePrestageSelection == currentPrestageState(kind: .mobileDevice)
                              || prestageMoveCount(.mobileDevice) == 0)
            }
        }
        Button(
            counted(actionProduct.removeRecordAction, managedCount,
                    opensSheet: model.deleteConfirmation(reports: reports)?.needsTyping == true),
            role: .destructive,
            action: requestDelete
        )
        .disabled(managedCount == 0)
    }

    /// The command's confirmation, from its button or the Device menu.
    private func requestCommand(_ command: MDMCommand) {
        guard let confirmation = model.commandConfirmation(command, reports: reports) else { return }
        if confirmation.opensSheet {
            typed = model.typedConfirmation(command, confirmation, reports: reports)
        } else {
            ask(.command(command))
        }
    }

    /// The bulk inspector's actions for the Device menu: the same buttons,
    /// titles and confirmations, dimmed when the button is. Only what the
    /// inspector shows is filled in; the menu dims the rest
    /// (`DeviceMenuCatalog`).
    private var deviceMenu: DeviceActions {
        var actions = DeviceActions()
        actions.appleTitle = model.appleScopeLabel
        actions.recordTitle = actionConnection?.product.label ?? model.mdmScopeLabel
        if abmCount > 0, model.appleActionOrg(for: reports) != nil {
            let releaseUnavailable = model.releaseUnavailabilityReason(for: reports)
            let releaseFrom = model.appleActionOrg(for: reports)?.displayName ?? model.appleScopeLabel
            let applies = mdmSelection != .mixed && mdmSelection != currentMDMState
            actions.add(DeviceMenuItem(id: "apply", title: counted("Apply MDM Assignment", abmCount),
                                       action: applies ? { ask(.applyMDM) } : nil))
            actions.add(DeviceMenuItem(id: "unassign", title: counted("Unassign from Device Management Service", assignedCount),
                                       action: assignedCount > 0 ? { ask(.unassignMDM) } : nil))
            if migratableCount > 0 {
                let schedules = mdmSelection.appliedID != nil && mdmSelection != .mixed && mdmSelection != currentMDMState
                actions.add(DeviceMenuItem(id: "scheduleMigration", title: counted("Assign with Migration Deadline", migratableCount),
                                           action: schedules ? { ask(.scheduleMigration) } : nil))
            }
            if migratingCount > 0 {
                actions.add(DeviceMenuItem(id: "updateDeadline", title: counted("Update Deadline", migratingCount),
                                           action: { ask(.updateDeadline) }))
                actions.add(DeviceMenuItem(id: "cancelMigration", title: counted("Cancel Migration", migratingCount),
                                           isDestructive: true, action: { ask(.cancelMigration) }))
            }
            actions.add(DeviceMenuItem(id: "release", title: counted("Release from \(releaseFrom)", abmCount), isDestructive: true,
                                       action: releaseUnavailable == nil ? { ask(.release) } : nil))
        }
        if model.mdmActionUnavailableReason(for: reports) == nil, managedCount > 0 || computerCount > 0 || mobileCount > 0 {
            recordMenuItems(into: &actions)
        }
        if !staleEntries.isEmpty {
            let opensSheet = model.staleRemovalConfirmation(reports: reports).needsTyping
            actions.add(DeviceMenuItem(id: "removeStaleRecords",
                                       title: counted("Remove Stale Records", staleEntries.count, opensSheet: opensSheet),
                                       isDestructive: true, action: { requestStaleRemoval() }))
        }
        let product = commandProduct
        for command in MDMCommand.allInDisplayOrder where commandCount(command) > 0 {
            let unavailable = commandUnavailable(command)
            let opensSheet = model.commandConfirmation(command, reports: reports)?.opensSheet == true
            actions.add(DeviceMenuItem(id: command.rawValue,
                                       title: counted(command.title(on: product), commandCount(command), opensSheet: opensSheet),
                                       isDestructive: command.isDestructive,
                                       action: unavailable == nil ? { requestCommand(command) } : nil))
        }
        if let record = model.sharedAppleCommand(for: reports), reports.contains(where: { record.canCheckAgain($0.serial) }) {
            actions.add(DeviceMenuItem(id: "checkAgain", title: "Check \(record.title) Again", action: { checkAgain() }))
        }
        return actions
    }

    /// The MDM section's record changes and removal, for the Device menu:
    /// shown and dimmed as the section's buttons are.
    private func recordMenuItems(into actions: inout DeviceActions) {
        let capabilities = actionConnection?.capabilities ?? model.mdmCapabilities
        if capabilities.contains(.sites), managedCount > 0, !actionSites.isEmpty {
            let applies = siteSelection != .mixed && siteSelection != currentSiteState && siteMoveCount > 0
            actions.add(DeviceMenuItem(id: "applySite", title: counted("Apply Site", siteMoveCount),
                                       action: applies ? { ask(.applySite) } : nil))
        }
        if capabilities.contains(.locations), managedCount > 0, !actionLocations.isEmpty {
            let applies = locationSelection.appliedID != nil && locationSelection != .mixed
                && locationSelection != currentLocationState && locationMoveCount > 0
            actions.add(DeviceMenuItem(id: "applyLocation", title: counted("Apply Location", locationMoveCount),
                                       action: applies ? { ask(.applyLocation) } : nil))
        }
        if capabilities.contains(.prestageScope) {
            if computerCount > 0 {
                let applies = computerPrestageSelection != .mixed
                    && computerPrestageSelection != currentPrestageState(kind: .computer) && prestageMoveCount(.computer) > 0
                actions.add(DeviceMenuItem(id: "applyComputerPrestage",
                                           title: counted("Apply Computer PreStage", prestageMoveCount(.computer)),
                                           action: applies ? { ask(.applyComputerPrestage) } : nil))
            }
            if mobileCount > 0 {
                let applies = mobilePrestageSelection != .mixed
                    && mobilePrestageSelection != currentPrestageState(kind: .mobileDevice) && prestageMoveCount(.mobileDevice) > 0
                actions.add(DeviceMenuItem(id: "applyMobilePrestage",
                                           title: counted("Apply Mobile Device PreStage", prestageMoveCount(.mobileDevice)),
                                           action: applies ? { ask(.applyMobilePrestage) } : nil))
            }
        }
        actions.add(DeviceMenuItem(
            id: "removeRecord",
            title: counted(actionProduct.removeRecordAction, managedCount,
                           opensSheet: model.deleteConfirmation(reports: reports)?.needsTyping == true),
            isDestructive: true, action: managedCount > 0 ? { requestDelete() } : nil))
    }

    /// Removing the records: the typed sheet or the dialog, from the button
    /// or the Device menu.
    private func requestDelete() {
        guard let confirmation = model.deleteConfirmation(reports: reports) else { return }
        if confirmation.needsTyping {
            typed = TypedConfirmation(confirmation: confirmation, action: .deleteRecord, reports: reports)
        } else {
            ask(.deleteRecord)
        }
    }

    /// Removing the stale records, from the button or the Device menu.
    private func requestStaleRemoval() {
        let confirmation = model.staleRemovalConfirmation(reports: reports)
        if confirmation.needsTyping {
            typed = TypedConfirmation(confirmation: confirmation, action: .removeStaleRecords, reports: reports)
        } else {
            ask(.removeStaleRecords)
        }
    }

    /// One status read of the devices' last Apple Business command, nothing
    /// sent: from its button (which shows a spinner meanwhile) or the menu.
    private func checkAgain() {
        guard !isWorking, !model.isActing else { return }
        isCheckingAgain = true
        runOutcome(failure: "Couldn’t Check the Command") {
            defer { isCheckingAgain = false }
            return try await model.checkAppleCommandAgain(for: reports)
        }
    }

    @ViewBuilder
    private func commandButton(_ command: MDMCommand) -> some View {
        let product = commandProduct
        let unavailable = commandUnavailable(command)
        // An ellipsis when it opens a sheet to type into (a PIN, the number, a message).
        let opensSheet = model.commandConfirmation(command, reports: reports)?.opensSheet == true
        Button(counted(command.title(on: product), commandCount(command), opensSheet: opensSheet),
               role: command.isDestructive ? .destructive : nil) {
            requestCommand(command)
        }
        .disabled(unavailable != nil)
        .help(unavailable ?? command.consequence(on: product))
        .accessibilityHint(unavailable ?? "")
    }

    var body: some View {
        Form {
            // The last action on this selection, also where it was started.
            if let outcome = model.outcome(for: reports.map(\.serial)) {
                Section { ActionOutcomeRow(outcome: outcome) }
            }
            Section {
                LabeledContent("Selected Devices", value: "\(reports.count)")
                LabeledContent("Computers", value: "\(computerCount)")
                LabeledContent("Mobile Devices", value: "\(mobileCount)")
                LabeledContent("In \(model.appleScopeLabel)", value: "\(abmCount)")
                LabeledContent("With \(model.readsAllConnections ? "MDM" : model.mdmProduct.label) Record", value: "\(managedCount)")
                if model.isLoading {
                    // Why the actions below are dimmed; the status bar has the progress.
                    Text("Actions are available once the rows finish loading.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section(model.appleScopeLabel) { appleSection }
            // One Jamf Pro group, mirroring the device inspector. Each device
            // kind keeps its own PreStage picker, distinguished by row label
            // rather than by section header.
            if managedCount > 0 || computerCount > 0 || mobileCount > 0 {
                Section(actionConnection?.product.label ?? model.mdmScopeLabel) {
                    if let reason = model.mdmActionUnavailableReason(for: reports) {
                        spanningSelectionLabel(reason)
                    } else {
                        mdmSection
                    }
                }
            }
            if !staleEntries.isEmpty {
                Section("Findings") {
                    LabeledContent("Stale Records", value: model.staleRecordSummary(in: reports))
                    // Deliberately not gated on a single connection: removal
                    // follows each record home, which is the point.
                    let opensSheet = model.staleRemovalConfirmation(reports: reports).needsTyping
                    Button(counted("Remove Stale Records", staleEntries.count, opensSheet: opensSheet),
                           role: .destructive, action: requestStaleRemoval)
                }
            }
            // only when one of the commands reaches a selected device
            if MDMCommand.allInDisplayOrder.contains(where: { commandCount($0) > 0 }) {
                Section(commandsTitle) { commandsSection }
            }
        }
        .formStyle(.grouped)
        // Also while a lookup or the refresh after an Apple write runs: the
        // selection's rows are still changing (the status bar shows the
        // progress), and a count confirmed now could be stale when sent.
        // and while another inspector's action runs: one at a time
        .disabled(isWorking || model.isActing || model.isLoading)
        .overlay {
            // Check Again shows its own spinner, on the button
            if (isWorking || model.isActing) && !isCheckingAgain { WorkingOverlay() }
        }
        .onAppear(perform: syncSelections)
        // Server-wide and cached for the session; without it the PreStage
        // picker simply offers every PreStage.
        .task(id: actionConnection?.id) {
            if let actionConnection {
                await model.loadADEInstances(for: actionConnection)
            }
        }
        .onChange(of: reportIDs) { syncSelections() }
        // The Device menu offers the same actions.
        .focusedSceneValue(\.deviceActions, isWorking || model.isActing || model.isLoading ? deviceMenu.dimmed : deviceMenu)
        .onChange(of: currentMDMState) { _, newValue in mdmSelection = newValue }
        .onChange(of: currentPrestageState(kind: .computer)) { _, newValue in computerPrestageSelection = newValue }
        .onChange(of: currentPrestageState(kind: .mobileDevice)) { _, newValue in mobilePrestageSelection = newValue }
        .onChange(of: currentSiteState) { _, newValue in siteSelection = newValue }
        .onChange(of: currentLocationState) { _, newValue in locationSelection = newValue }
        .sheet(item: $typed) { item in
            CommandConfirmationSheet(confirmation: item.confirmation, activationLock: item.activationLock,
                                     counting: item.counting) { approval, notifyingUser in
                perform(item.action, on: item.reports, approval: approval, notifyingUser: notifyingUser,
                        title: item.confirmation.actionTitle)
            }
        }
        .confirmationDialog(
            pendingTitle,
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            dialogActions
        } message: {
            Text(pendingMessage)
        }
    }

    /// "MDM Commands" everywhere, Apple Business included (decided by Jordy, 2026-12-12).
    private var commandsTitle: String { "MDM Commands" }

    @ViewBuilder
    private var commandsSection: some View {
        lastAppleCommandRows
        let visible = MDMCommand.allInDisplayOrder.filter { commandCount($0) > 0 }
        ForEach(visible, id: \.self) { command in
            commandButton(command)
        }
        let blocked = visible.compactMap { commandUnavailable($0) }
            .reduce(into: [String]()) { reasons, reason in
                if !reasons.contains(reason) { reasons.append(reason) }
            }
        if let reason = model.commandRouteUnavailableReason(for: reports), !visible.isEmpty {
            spanningSelectionLabel(reason)
        } else if !blocked.isEmpty {
            Text(blocked.joined(separator: " "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The last command through Apple Business these devices share (sent to
    /// them together in this session), with Check Again: one status read,
    /// nothing sent. Not shown when their last commands differ.
    @ViewBuilder
    private var lastAppleCommandRows: some View {
        if let record = model.sharedAppleCommand(for: reports) {
            LabeledContent("Last Command") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(record.title)
                    if let summary = record.result.statusSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            // only a send Apple gave a command for has a status to read again
            if reports.contains(where: { record.canCheckAgain($0.serial) }) {
                Button(action: checkAgain) {
                    CheckAgainLabel(isChecking: isCheckingAgain)
                }
                .help("Reads the command’s status from Apple Business once more. Nothing is sent to the devices.")
                .accessibilityLabel("Check \(record.title) Again")
                .accessibilityValue(isCheckingAgain ? "Reading" : "")
            }
        }
    }

    /// The warning that replaces the MDM controls when the selected records
    /// span connections.
    private func spanningSelectionLabel(_ reason: String) -> some View {
        Label {
            Text(reason)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.callout)
    }

    /// Picker that shows a "Multiple" entry when the selected devices
    /// currently have differing values.
    @ViewBuilder
    private func bulkPicker(
        _ title: String,
        selection: Binding<BulkChoice>,
        currentState: BulkChoice,
        noneLabel: String,
        options: [(id: String, name: String)]
    ) -> some View {
        Picker(title, selection: selection) {
            if currentState == .mixed {
                Text("Multiple").tag(BulkChoice.mixed)
            }
            Text(noneLabel).tag(BulkChoice.none)
            ForEach(options, id: \.id) { option in
                Text(option.name).tag(BulkChoice.value(option.id))
            }
        }
    }

    // MARK: Confirmation

    /// "3 devices", for the confirmations' titles: full questions, in
    /// sentence case as the device inspector's ("Move ZZ01 to site …?").
    private func count(_ n: Int) -> String {
        "\(n) device\(n == 1 ? "" : "s")"
    }

    /// Every bulk button the same way: the action, an ellipsis when it opens
    /// a sheet to type into, then how many devices (or records) it acts on.
    private func counted(_ title: String, _ n: Int, opensSheet: Bool = false) -> String {
        "\(title)\(opensSheet ? "…" : "") (\(n))"
    }

    // How many devices each move would change, as the model sends it:
    // devices already there are skipped, so they aren't counted.
    private var siteMoveCount: Int { siteMoveCount(in: reports) }

    private func siteMoveCount(in reports: [DeviceReport]) -> Int {
        model.siteMoves(reports, to: siteSelection.appliedID ?? "-1").count
    }

    private var locationMoveCount: Int { locationMoveCount(in: reports) }

    private func locationMoveCount(in reports: [DeviceReport]) -> Int {
        locationSelection.appliedID.map { model.locationMoves(reports, to: $0).count } ?? 0
    }

    private func prestageMoveCount(_ kind: DeviceKind, in reports: [DeviceReport]? = nil) -> Int {
        let choice = kind == .computer ? computerPrestageSelection : mobilePrestageSelection
        return model.prestageMoves(reports ?? self.reports, to: choice.appliedID, kind: kind).count
    }

    private func selectedPrestageName(_ choice: BulkChoice, in prestages: [JamfPrestage]) -> String? {
        choice.appliedID.map { id in prestages.first { $0.id == id }?.displayName ?? id }
    }

    /// The Apple write an action stands for, nil for the others.
    private func appleWrite(for action: PendingAction?) -> AppleWrite? {
        switch action {
        case .applyMDM: .setServer(mdmSelection.appliedID)
        case .unassignMDM: .setServer(nil)
        case .release: .release
        case .scheduleMigration: mdmSelection.appliedID.map { .scheduleMigration(server: $0, deadline: migrationDeadline) }
        case .updateDeadline: .updateDeadline(migrationDeadline)
        case .cancelMigration: .cancelMigration
        default: nil
        }
    }

    /// The pending Apple write's confirmation (JTKit's rules).
    private var appleDialog: MDMCommand.Confirmation? {
        appleWrite(for: pending).flatMap { model.appleConfirmation($0, reports: pendingReports) }
    }

    /// Asks before an action, for the selection as it is now: a sheet when
    /// an Apple write's number has to be typed, otherwise the dialog.
    private func ask(_ action: PendingAction) {
        let asked = reports
        if let write = appleWrite(for: action), let confirmation = model.appleConfirmation(write, reports: asked),
           confirmation.needsTyping {
            typed = TypedConfirmation(confirmation: confirmation, action: .apple(write), reports: asked)
        } else {
            pendingReports = asked
            pending = action
        }
    }

    private var pendingTitle: String {
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            (appleDialog?.title).map { $0 + "?" } ?? ""
        case .applyComputerPrestage:
            if let name = selectedPrestageName(computerPrestageSelection, in: actionPrestages(kind: .computer)) {
                "Move \(count(prestageMoveCount(.computer, in: pendingReports))) to PreStage “\(name)”?"
            } else {
                "Remove \(count(prestageMoveCount(.computer, in: pendingReports))) from their PreStage?"
            }
        case .applyMobilePrestage:
            if let name = selectedPrestageName(mobilePrestageSelection, in: actionPrestages(kind: .mobileDevice)) {
                "Move \(count(prestageMoveCount(.mobileDevice, in: pendingReports))) to PreStage “\(name)”?"
            } else {
                "Remove \(count(prestageMoveCount(.mobileDevice, in: pendingReports))) from their PreStage?"
            }
        case .applySite:
            "Move \(count(siteMoveCount(in: pendingReports))) to site “\(selectedSiteName)”?"
        case .applyLocation:
            "Move \(count(locationMoveCount(in: pendingReports))) to location “\(selectedLocationName)”?"
        case .deleteRecord:
            (model.deleteConfirmation(reports: pendingReports)?.title).map { $0 + "?" } ?? ""
        case .removeStaleRecords:
            model.staleRemovalConfirmation(reports: pendingReports).title + "?"
        case .command(let command):
            (model.commandConfirmation(command, reports: pendingReports)?.title ?? command.title(on: commandProduct)) + "?"
        case nil:
            ""
        }
    }

    private var selectedSiteName: String {
        siteSelection.appliedID.flatMap { id in actionSites.first { $0.id == id }?.name } ?? "None"
    }

    private var selectedLocationName: String {
        locationSelection.appliedID.flatMap { id in actionLocations.first { $0.id == id }?.name } ?? "None"
    }

    private var pendingMessage: String {
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            appleDialog?.dialogMessage ?? ""
        case .applyComputerPrestage, .applyMobilePrestage:
            "Devices are removed from their current PreStage scope and added to the selected one. Devices already in the selected PreStage, and devices of the other type, are skipped."
        case .applySite:
            "Only the Jamf Pro records move to the other site. The PreStages each device can join stay the same, because they follow the ADE token that synced it."
        case .applyLocation:
            "The device records move to the other location. Their groups and the profiles scoped to them are re-evaluated for the new location. Jamf School accepts twenty devices per request, so a larger selection is sent in batches."
        case .deleteRecord:
            model.deleteConfirmation(reports: pendingReports)?.dialogMessage ?? actionProduct.removeRecordConsequence
        case .removeStaleRecords:
            model.staleRemovalConfirmation(reports: pendingReports).dialogMessage
        case .command(let command):
            model.commandConfirmation(command, reports: pendingReports)?.dialogMessage ?? command.consequence(on: commandProduct)
        case nil:
            ""
        }
    }

    @ViewBuilder
    private var dialogActions: some View {
        let asked = pendingReports
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            if let write = appleWrite(for: pending), let confirmation = appleDialog {
                Button(confirmation.actionTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    let approval = try? confirmation.approve()
                    // the devices it goes to, not the whole selection
                    run(done: "\(confirmation.actionTitle): done for \(LookupModel.deviceCount(confirmation.deviceCount)).",
                        failure: "Couldn’t \(confirmation.actionTitle)") {
                        try await model.perform(write, reports: asked, approval: approval)
                    }
                }
            }
        case .applyComputerPrestage:
            Button("Change PreStage") {
                let moving = prestageMoveCount(.computer, in: asked)
                run(done: "PreStage changed for \(LookupModel.deviceCount(moving)).", failure: "Couldn’t Change PreStage") {
                    try await model.setPrestage(reports: asked, to: computerPrestageSelection.appliedID, kind: .computer)
                }
            }
        case .applyMobilePrestage:
            Button("Change PreStage") {
                let moving = prestageMoveCount(.mobileDevice, in: asked)
                run(done: "PreStage changed for \(LookupModel.deviceCount(moving)).", failure: "Couldn’t Change PreStage") {
                    try await model.setPrestage(reports: asked, to: mobilePrestageSelection.appliedID, kind: .mobileDevice)
                }
            }
        case .applySite:
            Button("Change Site") {
                let siteID = siteSelection.appliedID ?? "-1"
                let moving = siteMoveCount(in: asked)
                run(done: "Site changed for \(LookupModel.deviceCount(moving)).", failure: "Couldn’t Change Site") { try await model.setSite(reports: asked, to: siteID) }
            }
        case .applyLocation:
            Button("Change Location") {
                let locationID = locationSelection.appliedID
                let moving = locationMoveCount(in: asked)
                run(done: "Location changed for \(LookupModel.deviceCount(moving)).", failure: "Couldn’t Change Location") {
                    guard let locationID else { return }
                    try await model.setLocation(reports: asked, to: locationID)
                }
            }
        case .deleteRecord:
            Button(
                actionProduct.removeRecordActionPlural,
                role: .destructive
            ) {
                let confirmation = model.deleteConfirmation(reports: asked)
                let approval = try? confirmation?.approve()
                run(done: "\(actionProduct.removeRecordActionPlural): done for \(LookupModel.recordCount(confirmation?.deviceCount ?? 0)).",
                    failure: "Couldn’t \(actionProduct.removeRecordActionPlural)") {
                    try await model.deleteMDMRecord(reports: asked, approval: approval)
                }
            }
        case .removeStaleRecords:
            Button("Remove Stale Records", role: .destructive) {
                let confirmation = model.staleRemovalConfirmation(reports: asked)
                let approval = try? confirmation.approve()
                run(done: "Remove Stale Records: done for \(LookupModel.recordCount(confirmation.deviceCount)).", failure: "Couldn’t Remove Stale Records") {
                    try await model.removeStaleRecords(reports: asked, approval: approval)
                }
            }
        case .command(let command):
            Button(command.title(on: commandProduct), role: command.isDestructive ? .destructive : nil) {
                execute(command, on: asked, approval: try? model.commandConfirmation(command, reports: asked)?.approve())
            }
        case nil:
            EmptyView()
        }
    }

    // MARK: Execution

    private func syncSelections() {
        mdmSelection = currentMDMState
        computerPrestageSelection = currentPrestageState(kind: .computer)
        mobilePrestageSelection = currentPrestageState(kind: .mobileDevice)
        siteSelection = currentSiteState
        locationSelection = currentLocationState
    }

    /// What a typed confirmation confirmed, with its approval, for the
    /// devices it was asked for.
    private func perform(_ action: TypedConfirmation.Action, on reports: [DeviceReport],
                         approval: MDMCommand.Confirmation.Approval, notifyingUser: Bool = false, title: String) {
        switch action {
        case .command(let command): execute(command, on: reports, approval: approval, notifyingUser: notifyingUser)
        case .deleteRecord:
            run(done: "\(actionProduct.removeRecordActionPlural): done for \(LookupModel.recordCount(approval.deviceCount)).",
                failure: "Couldn’t \(actionProduct.removeRecordActionPlural)") {
                try await model.deleteMDMRecord(reports: reports, approval: approval)
            }
        case .removeStaleRecords:
            run(done: "Remove Stale Records: done for \(LookupModel.recordCount(approval.deviceCount)).", failure: "Couldn’t Remove Stale Records") {
                try await model.removeStaleRecords(reports: reports, approval: approval)
            }
        case .apple(let write):
            run(done: "\(title): done for \(LookupModel.deviceCount(approval.deviceCount)).", failure: "Couldn’t \(title)") {
                try await model.perform(write, reports: reports, approval: approval)
            }
        }
    }

    private func execute(_ command: MDMCommand, on reports: [DeviceReport], approval: MDMCommand.Confirmation.Approval?,
                         notifyingUser: Bool = false) {
        let product = model.commandProduct(for: reports)
        let place = model.commandPlaceLabel(for: reports)
        runOutcome(failure: "Couldn’t Send \(command.title(on: product))") {
            let outcome = try await model.runCommand(command, reports: reports, approval: approval, notifyingUser: notifyingUser)
            // Apple Business says what each device answered; the others "sent to"
            return CommandReport(sent: outcome.sent, message: outcome.message
                ?? "\(command.title(on: product))\(notifyingUser ? " (asking the user)" : ""): sent to \(LookupModel.deviceCount(outcome.sent)) in \(place).",
                incomplete: outcome.incomplete)
        }
    }

    /// - Parameter done: said in the status bar (and to VoiceOver) when it succeeds.
    private func run(done: String? = nil, failure: String? = nil, _ operation: @escaping () async throws -> Void) {
        runReporting(failure: failure) {
            try await operation()
            return done
        }
    }

    /// Runs an action; a message it returns is shown when it succeeds.
    /// - Parameter failure: the alert's title when it fails, e.g.
    ///   "Couldn’t Change Site"; "Action Failed" without one.
    private func runReporting(failure: String? = nil, _ operation: @escaping () async throws -> String?) {
        runOutcome(failure: failure) {
            try await operation().map { CommandReport(sent: 0, message: $0) }
        }
    }

    /// Runs an action whose outcome may be incomplete (a device that hasn't
    /// answered yet): shown as such, never as done.
    private func runOutcome(failure: String? = nil, _ operation: @escaping () async throws -> CommandReport?) {
        // one action at a time, in the whole window: a second click while
        // one runs does nothing
        guard !isWorking, !model.isActing else { return }
        // the selection it started from, for its outcome row
        let origin = reports.map(\.serial)
        isWorking = true
        model.beginAction()
        model.clearStatus()
        Task {
            defer { model.endAction() }
            do {
                // In the window's status bar, not a pop-up to dismiss.
                if let outcome = try await operation(), let message = outcome.message {
                    model.report(message, incomplete: outcome.incomplete, for: origin)
                }
            } catch where Stopping.isStop(error) {
                // Stopped by the user: said in the status bar, not as a
                // failure and not as done.
                model.report(describe(error), incomplete: true, for: origin)
            } catch {
                // shown by the window: kept when the selection changes meanwhile
                model.actionFailure = ActionFailure(error, title: failure)
                model.report(describe(error), failed: true, for: origin)
            }
            isWorking = false
        }
    }
}
