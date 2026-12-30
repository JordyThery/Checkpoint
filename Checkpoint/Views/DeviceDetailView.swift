import JTKit
import SwiftUI

/// Inspector pane for a single device: the Apple organization and device
/// management detail, the actions on both, and the MDM remote commands the
/// connected product offers. Every action asks for confirmation first.
struct DeviceDetailView: View {
    @Environment(LookupModel.self) private var model
    let report: DeviceReport

    @State private var mdmSelection: String?
    @State private var migrationDeadline = Date().addingTimeInterval(7 * 24 * 60 * 60)
    @State private var revealedSecret: RevealedSecret?

    /// A recovery secret held only for as long as its sheet is on screen.
    private struct RevealedSecret: Identifiable {
        let id = UUID()
        let title: String
        let value: String
        let note: String?
    }
    @State private var prestageSelection: String?
    @State private var assetTagField = ""
    @State private var siteSelection = "-1"
    /// Jamf School location, that product's equivalent of a site.
    @State private var locationSelection: String?
    @State private var isWorking = false
    /// Check Again is reading: its button shows a spinner.
    @State private var isCheckingAgain = false
    /// Raised by a failed read's Try Again: the inspector's reads run again.
    @State private var readAttempt = 0
    @State private var pending: PendingAction?
    /// A confirmation with something to type (the PIN, twice).
    @State private var typed: TypedConfirmation?
    @State private var localAdmins: [JamfLocalAdminAccount] = []
    @State private var rotationTime: TimeInterval?
    /// The device's declarative status report: software update state and the
    /// declarations it has processed, from one request.
    @State private var ddm: JamfDDMStatus?
    /// The software update target the device is held to, read back from the
    /// declaration itself because the status report does not carry it.
    @State private var enforcement: JamfUpdateEnforcement?
    /// The Blueprint a declaration came from, named when the connection can.
    @State private var blueprintName: String?
    /// AppleCare coverage fetched on selection, when the lookup read Apple
    /// Business in bulk and therefore could not include it.
    @State private var loadedCoverage: [AppleCareCoverage]?
    /// Compliance fetched on selection, for the connection that serves it
    /// per device rather than with the lookup.
    @State private var compliance: JamfDeviceCompliance?
    /// Activation Lock state fetched on selection. Nil both while loading
    /// and when no answer came, which is why the row tracks loading
    /// separately.
    @State private var activationLock: ABMActivationLock?
    @State private var isLoadingActivationLock = false
    /// Jamf School's per-device record, which carries the passcode state its
    /// device list leaves out. Fetched on selection for the same reason
    /// AppleCare coverage is.
    @State private var schoolDetails: JamfSchoolDeviceDetails?
    /// The device's history from the organization's audit log. Fetched when
    /// the disclosure opens, not on selection, so showing a device does not
    /// spend a third Apple request; kept until the selection changes.
    @State private var historyExpanded = false
    @State private var historyEvents: [ABMAuditEvent] = []
    @State private var historyNextCursor: String?
    @State private var historyLoaded = false
    @State private var isLoadingHistory = false
    @State private var showingFullHistory = false
    /// Management state from Apple's built-in device management, for records
    /// it holds. Fetched on selection like the other per-device reads.
    @State private var appleDetail: ABMManagedDeviceDetail?
    /// Apple reads that failed, by what they were for, with the message to
    /// show in place of the value: an error, not "none".
    @State private var appleReadErrors: [AppleRead: String] = [:]

    private enum AppleRead: Hashable {
        case coverage, activationLock, history, management
    }

    /// The per-device MDM reads that failed, as `appleReadErrors`.
    @State private var mdmReadErrors: [MDMRead: String] = [:]
    /// True while the declarative status is read, so the row shows progress,
    /// not "Not reported".
    @State private var isLoadingDDM = false

    private enum MDMRead: Hashable {
        case passcode, softwareUpdate, compliance, localAdmins
    }

    private enum PendingAction {
        case applyMDM
        case unassignMDM
        case release
        case scheduleMigration
        case updateDeadline
        case cancelMigration
        case applyPrestage
        case applySite
        case applyLocation
        case applyAssetTag
        case deleteRecord
        case removeOtherRecord(ManagedDeviceInfo)
        case command(MDMCommand)
        case viewLocalAdminPassword(JamfLocalAdminAccount)
    }

    /// How long a viewed local administrator password stays valid, worded the
    /// way Jamf Pro words it. The interval is an instance setting, so it is
    /// read from the server rather than assumed.
    private var rotationDescription: String {
        LookupModel.rotationPhrase(rotationTime)
    }

    /// The heading of a record beside the working one: "Also on Jamf B",
    /// or, for a further record on the working record's own connection
    /// (the same serial twice), "Another Record on Jamf A".
    private func otherRecordTitle(_ info: ManagedDeviceInfo) -> String {
        let place = model.connection(for: info)?.displayName ?? "another connection"
        return info.connectionID == report.mdm.value?.connectionID ? "Another Record on \(place)" : "Also on \(place)"
    }

    /// One extra record's facts and its exit. Lean on purpose: the working
    /// record above carries the detail, and what matters here is where this
    /// one is, whether it is alive, and how to remove it.
    @ViewBuilder
    private func otherRecordRows(_ info: ManagedDeviceInfo) -> some View {
        let product = model.connection(for: info)?.product ?? .jamfPro
        LabeledContent("Device Name", value: info.name ?? "—")
        if let method = info.enrollmentMethod, !method.isEmpty {
            LabeledContent("Enrollment", value: method)
        }
        if let managed = info.isManaged {
            LabeledContent("Managed", value: managed ? "Yes" : "No")
        }
        LabeledContent("Last Contact", value: DateFormatting.short(info.lastContact ?? info.lastContactTime ?? info.reportDate))
        if let url = info.webURL {
            Link("Open in \(product.label)", destination: url)
        }
        Button(product.removeRecordAction, role: .destructive) {
            pending = .removeOtherRecord(info)
        }
    }


    /// What Apple's built-in management reports about the device. Read on
    /// selection, and again after a command through Apple Business.
    @ViewBuilder
    private var appleManagementRows: some View {
        if let message = appleReadErrors[.management] {
            LabeledContent("Apple Management") { readFailure(message) }
        } else if let detail = appleDetail {
            if let os = detail.osVersion, !os.isEmpty {
                LabeledContent("OS Version", value: os)
            }
            LabeledContent("Last Check-in", value: DateFormatting.short(detail.lastCheckInDateTime))
            // Apple reports the flags as false on devices that have no such
            // feature, so both rows are for Macs only.
            if report.mdm.value?.kind == .computer {
                if let fileVault = detail.isFileVaultEnabled {
                    LabeledContent("FileVault") {
                        if fileVault {
                            Text("Enabled")
                        } else {
                            StatusBadge("Not enabled", style: .attention)
                        }
                    }
                }
                if let firewall = detail.isFirewallEnabled {
                    LabeledContent("Firewall", value: firewall ? "Enabled" : "Not enabled")
                }
            }
            if detail.deviceLockStatus?.uppercased() == "LOCKED" {
                LabeledContent("Locked") { StatusBadge("Yes", style: .attention) }
                    .help(report.mdm.value?.kind == .computer ? MDMCommand.appleLockPINNote : "")
            }
            // iPhone and iPad; nothing when Apple doesn't say
            if report.mdm.value?.kind == .mobileDevice, let lostMode = detail.isInLostMode {
                LabeledContent("Lost Mode") {
                    if lostMode { StatusBadge("Enabled", style: .attention) } else { Text("Disabled") }
                }
                .help("Reported by Apple Business. Checkpoint never reads or shows the device’s location.")
            }
            if detail.deviceEraseStatus?.uppercased() == "ERASED" {
                LabeledContent("Erased") { StatusBadge("Yes", style: .attention) }
            }
        } else {
            LabeledContent("Management State") { ProgressView().accessibilityLabel("In progress").controlSize(.small) }
        }
    }

    /// The actions are dimmed while a lookup or the refresh after an Apple
    /// write runs: the rows they act on are still changing. The status bar
    /// shows the progress.
    private var actionsDimmed: Bool { model.isLoading }

    /// The Apple section is titled for the device's own organization's kind
    /// (Apple Business or Apple School Manager), and for the scope before
    /// the device is found.
    private var appleSectionTitle: String {
        guard let orgID = report.abm.value?.orgID,
              let org = model.abmOrgs.first(where: { $0.id == orgID }) else { return model.appleScopeLabel }
        return org.kind.label
    }

    /// The MDM section is titled for the record's product once there is a
    /// record, and for the scope before there is one.
    private var mdmSectionTitle: String {
        if report.mdm.value?.managedByApple == true { return "Apple Device Management" }
        return report.mdm.value != nil ? model.product(for: report).label : model.mdmScopeLabel
    }

    private var missingConnectionHint: String {
        model.readsAllConnections
            ? "Add a connection in Settings to see enrollment details."
            : model.mdmProduct.missingConnectionHint
    }

    private var noRecordHint: String {
        model.readsAllConnections
            ? "No record on any configured connection."
            : "No record on \(model.selectedConnection?.displayName ?? model.mdmProduct.label)."
    }

    var body: some View {
        Form {
            // The last action on this device, also where it was started.
            if let outcome = model.outcome(for: [report.serial]) {
                Section { ActionOutcomeRow(outcome: outcome) }
            }
            Section {
                LabeledContent("Serial Number") {
                    Text(report.serial).monospaced().textSelection(.enabled)
                }
                if let url = report.mdm.value?.webURL {
                    Link("Open in \(model.product(for: report).label)", destination: url)
                }
                if actionsDimmed {
                    // Why the actions below are dimmed; the status bar has the progress.
                    Text("Actions are available once the rows finish loading.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Read-only detail and the actions that act on it are kept in
            // separate sections, so the form reads as facts then choices.
            Section(appleSectionTitle) { abmContent }
            if let info = report.abm.value, !info.isReleased {
                Section { abmActions(info) }
                    .disabled(actionsDimmed)
            }
            if let verdict = report.mdmVerdict, let summary = verdict.summary {
                Section("Finding") {
                    Label {
                        Text(summary)
                    } icon: {
                        Image(systemName: verdict.isFinding ? "exclamationmark.triangle.fill" : "questionmark.circle")
                            .foregroundStyle(verdict.isFinding ? .orange : .secondary)
                    }
                    .font(.callout)
                }
            }
            Section(mdmSectionTitle) {
                mdmContent
                // whatever the finding says, so the row's count under
                // “couldn’t be read” is explained
                if let note = report.unreadConnectionsNote { WarningLabel(note) }
            }
            // Apple's built-in management takes no record changes, so its
            // records get the reporting section alone; its commands go
            // through Apple Business, with the Apple actions above.
            if let info = report.mdm.value, !info.managedByApple {
                Section { mdmActions(info) }
                    .disabled(actionsDimmed)
                if !localAdmins.isEmpty {
                    Section("Managed Local Administrator Accounts") { localAdminRows }
                        .disabled(actionsDimmed)
                } else if let message = mdmReadErrors[.localAdmins] {
                    Section("Managed Local Administrator Accounts") { readFailure(message, alignment: .leading) }
                }
                Section("MDM Commands") { commandButtons(info) }
                    .disabled(actionsDimmed)
            } else if let info = report.mdm.value, info.managedByApple, !model.commands(for: report).isEmpty {
                // Apple Business's built-in device management (2.13.0): its
                // commands, and the last one's status with Check Again.
                Section("MDM Commands") {
                    lastAppleCommandRow
                    commandButtons(info)
                }
                .disabled(actionsDimmed)
            }
            // Records beside the working one, each with the way out that
            // fits its product. This is where a stale record gets cleaned up
            // from the place it was discovered.
            // Identified by connection and record ID: record IDs repeat across connections.
            ForEach(report.otherRecords, id: \.key) { info in
                Section(otherRecordTitle(info)) {
                    otherRecordRows(info)
                }
                .disabled(actionsDimmed)
            }
        }
        .formStyle(.grouped)
        // also while another inspector's action runs: one at a time
        .disabled(isWorking || model.isActing)
        .overlay {
            // Check Again shows its own spinner, on the button
            if (isWorking || model.isActing) && !isCheckingAgain { WorkingOverlay() }
        }
        .onAppear(perform: syncSelections)
        // The Device menu offers the same actions.
        .focusedSceneValue(\.deviceActions, isWorking || model.isActing || actionsDimmed ? deviceMenu.dimmed : deviceMenu)
        // Keyed on resolution as well as the serial: a row selected while its
        // lookup is still running resolves without changing serial, and the
        // fetch must re-run once there is a record to fetch detail for.
        .task(id: "\(report.serial)|\(report.abm.value != nil)|\(report.mdm.value?.recordID ?? "")|\(readAttempt)|\(model.readsRefusedAfterEdit(report))") {
            await loadDeviceDetail()
        }
        // Kept out of loadDeviceDetail: it is server-wide, cached for the
        // session, and slow enough that the rows above should not wait on it.
        // After a command through Apple Business: only this device's detail
        // is read again, nothing else of the inspector.
        .task(id: model.appleDetailRevision) {
            guard model.appleDetailRevision > 0, report.mdm.value?.managedByApple == true,
                  model.appleManagedState(for: report) == nil else { return }
            do {
                let detail = try await model.appleManagementDetail(for: report)
                // a successful re-read replaces an earlier "Couldn’t load"
                if !Task.isCancelled {
                    appleDetail = detail
                    appleReadErrors[.management] = nil
                }
            } catch {
                if !Task.isCancelled, !Stopping.isStop(error) { appleReadErrors[.management] = describe(error) }
            }
        }
        .task(id: report.mdm.value?.connectionID) {
            if let connection = model.connection(for: report) {
                await model.loadADEInstances(for: connection)
            }
        }
        // Canceled with the view, so a page still loading never lands on
        // another device's inspector.
        .task(id: "\(historyExpanded)|\(readAttempt)") {
            if historyExpanded, !historyLoaded { await loadHistory() }
        }
        .sheet(isPresented: $showingFullHistory) { fullHistorySheet }
        .onChange(of: report.abm.value?.mdmServerID) { syncSelections() }
        .onChange(of: report.mdm.value?.prestageID) { syncSelections() }
        .onChange(of: report.mdm.value?.assetTag) { syncSelections() }
        .onChange(of: report.mdm.value?.siteID) { syncSelections() }
        .onChange(of: report.mdm.value?.locationID) { syncSelections() }
        .sheet(item: $revealedSecret) { secret in
            SheetFrame(title: secret.title, systemImage: "key") {
            VStack(alignment: .leading, spacing: 16) {
                Text(report.serial).font(.caption).foregroundStyle(.secondary)
                // Not selectable: copying goes through the Copy button
                // alone, which clears the clipboard again (SecretPasteboard).
                Text(secret.value)
                    .font(.title3.monospaced())
                    // a key or PIN is read one character at a time
                    .speechSpellsOutCharacters()
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                if let note = secret.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            } footer: {
                // concealed, kept on this Mac, cleared after 60 s (JTKit)
                Button("Copy") { SecretPasteboard.copy(secret.value) }
                    .help("Copies it for 60 seconds, then clears the clipboard if it still holds it.")
                Spacer()
                doneButton { revealedSecret = nil }
            }
            .frame(width: 380)
            .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $typed) { item in
            CommandConfirmationSheet(confirmation: item.confirmation, activationLock: item.activationLock,
                                     counting: item.counting) { approval, notifyingUser in
                if case .command(let command) = item.action {
                    execute(command, on: item.reports, approval: approval, notifyingUser: notifyingUser)
                }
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

    // MARK: Confirmation

    /// PreStages the device can actually join: ones tied to the same
    /// device-enrollment (ADE) instance that synced this serial. Falls back
    /// to the full list when the instance is unknown.
    private var prestageChoices: [JamfPrestage] {
        let all = report.mdm.value?.kind == .mobileDevice ? model.mobilePrestages(for: report) : model.prestages(for: report)
        guard let instance = model.adeInstance(for: report) else { return all }
        let matching = all.filter { $0.enrollmentInstanceID == instance }
        return matching.isEmpty ? all : matching
    }

    private var selectedPrestageName: String? {
        prestageSelection.map { id in prestageChoices.first { $0.id == id }?.displayName ?? id }
    }

    private var selectedSiteName: String {
        model.sites(for: report).first { $0.id == siteSelection }?.name ?? "None"
    }

    private var selectedLocationName: String {
        locationSelection.map { id in
            model.locations(for: report).first { $0.id == id }?.name ?? id
        } ?? "None"
    }

    /// The Apple write a pending action stands for, nil for the others.
    private var pendingAppleWrite: AppleWrite? {
        switch pending {
        case .applyMDM: .setServer(mdmSelection)
        case .unassignMDM: .setServer(nil)
        case .release: .release
        case .scheduleMigration: mdmSelection.map { .scheduleMigration(server: $0, deadline: migrationDeadline) }
        case .updateDeadline: .updateDeadline(migrationDeadline)
        case .cancelMigration: .cancelMigration
        default: nil
        }
    }

    /// The pending Apple write's confirmation (JTKit's rules). One device
    /// never has a number to type, so it is always a dialog.
    private var appleDialog: MDMCommand.Confirmation? {
        pendingAppleWrite.flatMap { model.appleConfirmation($0, reports: [report]) }
    }

    private var pendingTitle: String {
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            (appleDialog?.title).map { $0 + "?" } ?? ""
        case .applyPrestage:
            if let selectedPrestageName {
                "Move \(report.serial) to PreStage “\(selectedPrestageName)”?"
            } else {
                "Remove \(report.serial) from its PreStage?"
            }
        case .applySite:
            "Move \(report.serial) to site “\(selectedSiteName)”?"
        case .applyLocation:
            "Move \(report.serial) to location “\(selectedLocationName)”?"
        case .applyAssetTag:
            assetTagField.trimmingCharacters(in: .whitespaces).isEmpty
                ? "Clear the asset tag on \(report.serial)?"
                : "Set the asset tag on \(report.serial) to “\(assetTagField.trimmingCharacters(in: .whitespaces))”?"
        case .deleteRecord:
            (model.deleteConfirmation(reports: [report])?.title).map { $0 + "?" } ?? ""
        case .removeOtherRecord(let info):
            model.recordRemovalConfirmation(info, serial: report.serial).title + "?"
        case .command(let command):
            (model.commandConfirmation(command, reports: [report])?.title ?? "\(command.title(on: model.commandProduct(for: [report]))) — \(report.serial)") + "?"
        case .viewLocalAdminPassword(let account):
            LookupModel.revealConfirmation(.localAdminPassword, account: account.username, rotationTime: rotationTime)?.title ?? ""
        case nil:
            ""
        }
    }

    private var pendingMessage: String {
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            appleDialog?.dialogMessage ?? ""
        case .applyPrestage:
            "The device will be removed from its current PreStage scope\(selectedPrestageName == nil ? "." : " and added to the selected one.")"
        case .applySite:
            "Only the Jamf Pro record moves to the other site. The PreStages the device can join stay the same, because they follow the ADE token that synced it."
        case .applyLocation:
            "The device record moves to the other location. Its groups and the profiles scoped to it are re-evaluated for the new location."
        case .applyAssetTag:
            "The tag is written to the \(model.product(for: report).label) record."
        case .deleteRecord:
            model.deleteConfirmation(reports: [report])?.dialogMessage ?? model.product(for: report).removeRecordConsequence
        case .removeOtherRecord(let info):
            model.recordRemovalConfirmation(info, serial: report.serial).dialogMessage
        case .command(let command):
            model.commandConfirmation(command, reports: [report])?.dialogMessage ?? command.consequence(on: model.commandProduct(for: [report]))
        case .viewLocalAdminPassword(let account):
            LookupModel.revealConfirmation(.localAdminPassword, account: account.username, rotationTime: rotationTime)?.message ?? ""
        case nil:
            ""
        }
    }

    @ViewBuilder
    private var dialogActions: some View {
        switch pending {
        case .applyMDM, .unassignMDM, .release, .scheduleMigration, .updateDeadline, .cancelMigration:
            if let write = pendingAppleWrite, let confirmation = appleDialog {
                Button(confirmation.actionTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    let approval = try? confirmation.approve()
                    let asked = report
                    run(successMessage: "\(confirmation.actionTitle): done for \(asked.serial).",
                        failure: "Couldn’t \(confirmation.actionTitle)") {
                        try await model.perform(write, reports: [asked], approval: approval)
                    }
                }
            }
        case .applyPrestage:
            Button("Change PreStage") {
                let kind = report.mdm.value?.kind ?? .computer
                run(successMessage: "PreStage changed for \(report.serial).", failure: "Couldn’t Change PreStage") {
                    try await model.setPrestage(reports: [report], to: prestageSelection, kind: kind)
                }
            }
        case .applySite:
            Button("Change Site") {
                let siteID = siteSelection
                run(successMessage: "Site changed for \(report.serial).", failure: "Couldn’t Change Site") { try await model.setSite(reports: [report], to: siteID) }
            }
        case .applyLocation:
            Button("Change Location") {
                let locationID = locationSelection
                run(successMessage: "Location changed for \(report.serial).", failure: "Couldn’t Change Location") {
                    guard let locationID else { return }
                    try await model.setLocation(reports: [report], to: locationID)
                }
            }
        case .applyAssetTag:
            Button(assetTagField.trimmingCharacters(in: .whitespaces).isEmpty ? "Clear Asset Tag" : "Set Asset Tag") {
                let tag = assetTagField
                let cleared = tag.trimmingCharacters(in: .whitespaces).isEmpty
                run(successMessage: "Asset tag \(cleared ? "cleared" : "set") for \(report.serial).",
                    failure: cleared ? "Couldn’t Clear Asset Tag" : "Couldn’t Set Asset Tag") {
                    try await model.setAssetTag(tag, for: report)
                }
            }
        case .deleteRecord:
            Button(
                model.product(for: report).removeRecordAction,
                role: .destructive
            ) {
                let approval = try? model.deleteConfirmation(reports: [report])?.approve()
                run(successMessage: "\(model.product(for: report).removeRecordAction): done for \(report.serial).",
                    failure: "Couldn’t \(model.product(for: report).removeRecordAction)") {
                    try await model.deleteMDMRecord(reports: [report], approval: approval)
                }
            }
        case .removeOtherRecord(let info):
            Button(
                (model.connection(for: info)?.product ?? .jamfPro).removeRecordAction,
                role: .destructive
            ) {
                let approval = try? model.recordRemovalConfirmation(info, serial: report.serial).approve()
                let action = (model.connection(for: info)?.product ?? .jamfPro).removeRecordAction
                run(successMessage: "\(action): done for \(report.serial).", failure: "Couldn’t \(action)") {
                    try await model.removeRecord(info, serial: report.serial, approval: approval)
                }
            }
        case .command(let command):
            Button(command.title(on: model.commandProduct(for: [report])), role: command.isDestructive ? .destructive : nil) {
                execute(command, approval: try? model.commandConfirmation(command, reports: [report])?.approve())
            }
        case .viewLocalAdminPassword(let account):
            Button("View Password") {
                reveal(title: "Password for \(account.username)") {
                    let password = try await model.localAdminPassword(for: report, account: account)
                    return (password, "Jamf Pro will rotate this password \(rotationDescription).")
                }
            }
        case nil:
            EmptyView()
        }
    }

    // MARK: Apple


    /// The device's life in the organization — added, assigned, released —
    /// from the audit log. Collapsed until asked: it is the one Apple read
    /// the inspector does not need for its rows, and the per-minute budget
    /// is better spent on the reads it does.
    private var historyDisclosure: some View {
        DisclosureGroup("History", isExpanded: $historyExpanded) {
            if let refusal = model.appleReadRefusal(for: report) {
                // also over events read before the organization was edited
                readFailure(refusal, alignment: .leading, retry: false)
            } else if let message = appleReadErrors[.history], historyEvents.isEmpty {
                readFailure(message, alignment: .leading)
            } else if isLoadingHistory && historyEvents.isEmpty {
                ProgressView().accessibilityLabel("In progress").controlSize(.small)
            } else if historyEvents.isEmpty {
                Text("No events in the organization’s audit log for this device.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(historyEvents.prefix(4)) { event in
                    historyRow(event, withTime: false)
                }
                Button("Show Full History") { showingFullHistory = true }
            }
        }
    }

    /// A timeline row: the sentence first, the date and actor as a caption.
    /// Left-aligned on purpose — server names are long, and a trailing
    /// column wraps them into a ragged block.
    private func historyRow(_ event: ABMAuditEvent, withTime: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if event.isFailure {
                WarningLabel(event.summary + " — failed")
            } else {
                Text(event.summary)
            }
            Text(
                [
                    withTime ? DateFormatting.short(event.dateTime) : DateFormatting.dateOnly(event.dateTime),
                    event.actorName ?? "",
                    event.context ?? "",
                ]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // one VoiceOver stop per event, with its date
        .accessibilityElement(children: .combine)
    }

    /// The complete timeline, paged backwards through the organization's log.
    private var fullHistorySheet: some View {
        SheetFrame(title: "Device History", systemImage: "clock") {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.serial).font(.caption).foregroundStyle(.secondary)
                .padding([.horizontal, .top], 20)
            Form {
                if let refusal = model.appleReadRefusal(for: report) {
                    // the organization was edited while the sheet was open
                    readFailure(refusal, alignment: .leading, retry: false)
                } else {
                    ForEach(historyEvents) { event in
                        historyRow(event, withTime: true)
                    }
                    if historyNextCursor != nil {
                        Button("Load Earlier Events") { Task { await loadHistory() } }
                            .disabled(isLoadingHistory)
                    }
                }
            }
            .formStyle(.grouped)
        }
        } footer: {
            Spacer()
            doneButton { showingFullHistory = false }
        }
        // opens at the size its events need, and can be resized
        .frame(minWidth: 480, idealWidth: 480, minHeight: 280,
               idealHeight: min(max(180 + CGFloat(historyEvents.count) * 56, 280), 560))
    }

    /// Done, closing the sheet with Return and with Escape, as JTKit's
    /// update sheet does: a button takes one shortcut, so an invisible twin
    /// takes Escape.
    private func doneButton(_ action: @escaping () -> Void) -> some View {
        ZStack {
            Button("Done", action: action)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
            Button("Done", action: action)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func loadHistory() async {
        guard !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            appleReadErrors[.history] = nil
            let page = try await model.deviceHistory(for: report, cursor: historyLoaded ? historyNextCursor : nil)
            guard !Task.isCancelled else { return }
            if let page {
                if historyLoaded {
                    historyEvents += page.events
                } else {
                    historyEvents = page.events
                }
                historyNextCursor = page.nextCursor
            }
            historyLoaded = true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            appleReadErrors[.history] = describe(error)
        }
    }

    /// A failed Apple read in place of its value: "Couldn’t load" and
    /// Apple's message, selectable so the Error ID can be copied.
    /// - Parameter retry: offers Try Again, which runs the inspector's reads
    ///   again; false for a failure the lookup reported (Look Up Failed
    ///   Again reads that).
    private func readFailure(_ message: String, alignment: HorizontalAlignment = .trailing, retry: Bool = true) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            WarningLabel("Couldn’t load")
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
                .textSelection(.enabled)
            if retry {
                Button("Try Again") { readAttempt += 1 }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(isWorking || model.isLoading)
                    .help("Read this device’s details from the server again")
            }
        }
    }

    /// The hardware identifiers Apple reports, folded away because they are
    /// looked up rarely and read like noise beside the status rows. The
    /// disclosure only exists when at least one is present.
    @ViewBuilder
    private func identifiersDisclosure(_ device: ABMDevice) -> some View {
        let rows: [(String, String)] = [
            ("Product Type", device.productType ?? ""),
            ("Part Number", device.partNumber ?? ""),
            ("IMEI", device.imeiDisplay ?? ""),
            ("MEID", device.meid?.joined(separator: ", ") ?? ""),
            ("EID", device.eid ?? ""),
            ("Wi-Fi MAC", device.wifiMacAddress ?? ""),
            ("Bluetooth MAC", device.bluetoothMacAddress ?? ""),
            ("Ethernet MAC", device.ethernetMacAddress?.joined(separator: ", ") ?? ""),
        ].filter { !$0.1.isEmpty }
        if !rows.isEmpty {
            DisclosureGroup("Identifiers") {
                ForEach(rows, id: \.0) { row in
                    LabeledContent(row.0) {
                        Text(row.1).monospaced().textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var abmContent: some View {
        switch report.abm {
        case .pending:
            ProgressView().accessibilityLabel("In progress").controlSize(.small)
        case .notConfigured:
            Text("Add your \(model.abmKind.label) API credentials in Settings to see device status, warranty, and MDM assignment.")
                .foregroundStyle(.secondary)
        case .notFound:
            Text("No configured \(model.appleScopeLabel) organization reports this serial number.")
                .foregroundStyle(.secondary)
        case .failed(let message):
            WarningLabel(message)
        case .found(let info):
            abmDetails(info)
        }
    }

    @ViewBuilder
    private func abmDetails(_ info: ABMInfo) -> some View {
        LabeledContent("Status") {
            if info.isReleased {
                StatusBadge("Released \(DateFormatting.short(info.device.releasedFromOrgDateTime))", style: .failure)
            } else if info.device.status?.uppercased() == "ASSIGNED" {
                StatusBadge("Assigned", style: .success)
            } else {
                StatusBadge("Unassigned", style: .attention)
            }
        }
        if model.readsAllABMOrgs, let org = info.orgName {
            LabeledContent("Organization", value: org)
        }
        // Color and capacity belong to the model rather than to rows of
        // their own, so the model row carries them.
        LabeledContent("Model") {
            VStack(alignment: .trailing, spacing: 2) {
                Text(info.device.deviceModel ?? "—")
                if let detail = [info.device.color, info.device.deviceCapacity]
                    .compactMap({ $0?.isEmpty == false ? $0 : nil })
                    .joined(separator: " · ") as String?, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if !info.isReleased {
            activationLockRow
        }
        LabeledContent("Date Added", value: DateFormatting.short(info.device.addedToOrgDateTime))
        LabeledContent("Order") {
            VStack(alignment: .trailing, spacing: 2) {
                Text(info.device.orderNumber ?? "—")
                if let ordered = info.device.orderDateTime, !ordered.isEmpty {
                    Text("Ordered \(DateFormatting.dateOnly(ordered))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        LabeledContent("Purchase Source") {
            VStack(alignment: .trailing, spacing: 2) {
                Text(info.device.purchaseSourceType ?? "—")
                if let id = info.device.purchaseSourceId, !id.isEmpty {
                    Text(id).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        identifiersDisclosure(info.device)
        if model.supportsDeviceHistory(for: report) {
            historyDisclosure
        }

        let coverage = loadedCoverage ?? info.coverage
        if let message = appleReadErrors[.coverage] {
            LabeledContent("Warranty Coverage") { readFailure(message) }
        } else if !info.coverageLoaded && loadedCoverage == nil {
            LabeledContent("Warranty Coverage") {
                ProgressView().accessibilityLabel("In progress").controlSize(.small)
            }
        } else if coverage.isEmpty {
            LabeledContent("Warranty Coverage", value: "No coverage found")
        } else {
            ForEach(coverage) { coverage in
                LabeledContent("Warranty Coverage") {
                    VStack(alignment: .trailing, spacing: 2) {
                        switch coverage.displayStatus {
                        case "Expired": StatusBadge("Expired", style: .failure)
                        case "Active": StatusBadge("Active", style: .success)
                        default: Text(coverage.displayStatus)
                        }
                        if let description = coverage.description {
                            Text(description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("\(DateFormatting.dateOnly(coverage.startDateTime)) – \(DateFormatting.dateOnly(coverage.endDateTime))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        if info.device.hasActiveMigration {
            LabeledContent("Migration") {
                VStack(alignment: .trailing, spacing: 2) {
                    StatusBadge(info.device.mdmMigrationStatus?.capitalized ?? "In progress", style: .attention)
                    Text("by \(DateFormatting.short(info.device.mdmMigrationDeadlineDateTime))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if let outcome = info.device.migrationOutcome {
            LabeledContent("Migration", value: outcome)
        }

    }

    /// Activation Lock, from the Apple organization rather than the MDM.
    ///
    /// Unknown rather than Disabled when the organization gave no answer:
    /// Apple fails this read for a device reporting an internal-only lock
    /// state, and Disabled would be the wrong conclusion from a failure.
    @ViewBuilder
    private var activationLockRow: some View {
        LabeledContent("Activation Lock") {
            if isLoadingActivationLock {
                ProgressView().accessibilityLabel("In progress").controlSize(.small)
            } else if let message = appleReadErrors[.activationLock] {
                readFailure(message)
            } else if let lock = activationLock {
                VStack(alignment: .trailing, spacing: 2) {
                    // An orange badge for enabled, plain for disabled: a lock
                    // can stand in the way of reusing a device, but neither
                    // state is a fault.
                    if lock.isLocked {
                        StatusBadge(lock.summary, style: .attention)
                    } else {
                        Text(lock.summary)
                    }
                    if let detail = lock.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Unknown")
                    .foregroundStyle(.secondary)
                    .help("The organization didn’t report a lock state for this device.")
            }
        }
        .help("Reported by the Apple organization. Checkpoint doesn’t read bypass codes or clear locks.")
    }

    @ViewBuilder
    private func abmActions(_ info: ABMInfo) -> some View {
        Picker("Device Management Service", selection: $mdmSelection) {
            // not "Unassigned" when Apple says it is assigned but the server
            // couldn't be read
            Text(info.assignmentUnknown ? "Unknown" : "Unassigned").tag(String?.none)
            // The device's own organization: a service ID from another one
            // would be rejected.
            ForEach(model.mdmServers(for: model.appleActionOrg(for: [report]))) { server in
                Text(server.name).tag(Optional(server.id))
            }
        }
        Button("Apply MDM Assignment") { pending = .applyMDM }
            .disabled(mdmSelection == info.mdmServerID)
        Button("Unassign from Device Management Service") { pending = .unassignMDM }
            .disabled(info.mdmServerID == nil)
        if info.assignmentUnknown {
            Text("Apple reports the device as assigned, but which device management service couldn’t be read.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if info.device.hasActiveMigration {
            DatePicker("New Deadline", selection: $migrationDeadline, in: migrationDeadlineRange)
            Button("Update Deadline") { pending = .updateDeadline }
            Button("Cancel Migration", role: .destructive) { pending = .cancelMigration }
            Text("Canceling stops only the scheduled migration. The device stays assigned to \(info.mdmServerName ?? "the new device management service").")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if info.device.isMdmMigrationCapable == true {
            DatePicker("Migration Deadline", selection: $migrationDeadline, in: migrationDeadlineRange)
            Button("Assign with Migration Deadline") { pending = .scheduleMigration }
                .disabled(mdmSelection == nil || mdmSelection == info.mdmServerID)
        }

        let releaseUnavailable = model.releaseUnavailabilityReason(for: [report])
        Button("Release from \(info.orgName ?? model.abmKind.label)", role: .destructive) { pending = .release }
            .disabled(releaseUnavailable != nil)
            .help(releaseUnavailable ?? "")
            .accessibilityHint(releaseUnavailable ?? "")
        if let releaseUnavailable {
            Text(releaseUnavailable)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Apple rejects anything beyond 90 days.
    private var migrationDeadlineRange: ClosedRange<Date> {
        let now = Date()
        return now...now.addingTimeInterval(ABMClient.maximumMigrationDeadline)
    }

    // MARK: Jamf

    @ViewBuilder
    private var mdmContent: some View {
        switch report.mdm {
        case .pending:
            ProgressView().accessibilityLabel("In progress").controlSize(.small)
        case .notConfigured:
            Text(missingConnectionHint)
                .foregroundStyle(.secondary)
        case .notFound:
            Text(noRecordHint)
                .foregroundStyle(.secondary)
        case .failed(let message):
            WarningLabel(message)
        case .found(let info):
            mdmDetails(info)
        }
    }

    /// The device management side of the inspector.
    ///
    /// Rows are gated on what the connected product reports, and a product
    /// that reports nothing for one gets no row at all rather than a row
    /// reading "—". Jamf School has no source for FileVault, MDM profile
    /// expiry, software update state or any enrollment date, so on a Jamf
    /// School server those five rows do not exist.
    @ViewBuilder
    private func mdmDetails(_ info: ManagedDeviceInfo) -> some View {
        let capabilities = model.capabilities(for: report)
        LabeledContent(info.kind == .computer ? "Computer Name" : "Device Name", value: info.name ?? "—")
        if let os = info.osDisplay {
            LabeledContent("OS Version", value: os)
        }
        if capabilities.contains(.sites), model.sites(for: report).isEmpty {
            LabeledContent("Site", value: info.siteName ?? "None")
        }
        if capabilities.contains(.locations), model.locations(for: report).isEmpty {
            LabeledContent("Location", value: info.locationName ?? "None")
        }
        // Shown only where there is something to show: a device with no
        // assignment, or a product that reports none, gets no row.
        if let department = info.department, !department.isEmpty {
            LabeledContent("Department", value: department)
        }
        if let building = info.building, !building.isEmpty {
            LabeledContent("Building", value: building)
        }
        if let room = info.room, !room.isEmpty {
            LabeledContent("Room", value: room)
        }
        if info.managedByApple {
            appleManagementRows
        }
        // No read-only asset tag row: the editable field among the actions
        // shows the current value, and one label should not appear twice.
        if capabilities.contains(.enrollmentDate) {
            LabeledContent("Last Enrollment Date", value: DateFormatting.short(info.lastEnrolledDate))
        }
        if capabilities.contains(.inventoryDates) {
            LabeledContent("Last Inventory Update", value: DateFormatting.short(info.reportDate))
        }
        if capabilities.contains(.compliance), let summary = info.complianceSummary {
            LabeledContent("Compliance", value: summary)
        }
        if capabilities.contains(.complianceOnDemand), let message = mdmReadErrors[.compliance] {
            LabeledContent("Compliance") { readFailure(message) }
        } else if capabilities.contains(.complianceOnDemand), let summary = compliance?.summary {
            LabeledContent("Compliance") {
                VStack(alignment: .trailing, spacing: 2) {
                    if compliance?.state == "NON_COMPLIANT" {
                        StatusBadge(summary, style: .attention)
                    } else {
                        Text(summary)
                    }
                    // Named because Jamf Pro relays the verdict rather than
                    // reaching it, so the vendor is who to ask about it.
                    if let vendor = compliance?.vendor, !vendor.isEmpty {
                        Text("Reported by \(DisplayText.sentenceCase(vendor))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        if !info.managedByApple, info.kind == .mobileDevice || info.lastContact != nil {
            LabeledContent(model.product(for: report).lastContactLabel, value: DateFormatting.short(info.lastContact))
        }
        if capabilities.contains(.inventoryDates), info.kind == .computer {
            LabeledContent("Last Check-in", value: DateFormatting.short(info.lastContactTime))
        }
        if capabilities.contains(.mdmProfileExpiry) {
            LabeledContent("MDM Profile Expiration") {
                let expired = info.mdmProfileExpiration
                    .flatMap(DateFormatting.parseISO)
                    .map { $0 < Date() } ?? false
                if expired {
                    StatusBadge("Expired \(DateFormatting.short(info.mdmProfileExpiration))", style: .failure)
                } else {
                    Text(DateFormatting.short(info.mdmProfileExpiration))
                        .foregroundStyle(.secondary)
                }
            }
        }
        // Whether the device is still managed and supervised, as its product
        // reports it.
        if let managed = info.isManaged {
            LabeledContent("Managed") {
                if managed {
                    Text("Yes").foregroundStyle(.secondary)
                } else {
                    StatusBadge("No", style: .attention)
                }
            }
        }
        if let supervised = info.isSupervised {
            LabeledContent("Supervised", value: supervised ? "Yes" : "No")
        }
        // Jamf Pro 11.32. Null from Jamf reads "Unknown", never No.
        if capabilities.contains(.setupState) {
            LabeledContent("Waiting in Setup Assistant") {
                switch info.awaitingConfiguration {
                case true?: StatusBadge("Yes", style: .attention)
                case false?: Text("No").foregroundStyle(.secondary)
                case nil: Text("Unknown").foregroundStyle(.secondary)
                }
            }
            .help("Jamf Pro reports the device waiting in Setup Assistant for its configuration (awaiting configuration).")
        }
        if capabilities.contains(.lockdownMode) {
            LabeledContent("Lockdown Mode", value: info.lockdownModeEnabled.map { $0 ? "On" : "Off" } ?? "Unknown")
        }
        // Only when Jamf Pro says: unknown is no row, never "Off". No location.
        if capabilities.contains(.lostMode), info.kind == .mobileDevice, let lostMode = info.lostModeEnabled {
            LabeledContent("Lost Mode") {
                if lostMode { StatusBadge("Enabled", style: .attention) } else { Text("Disabled") }
            }
            .help("Reported by Jamf Pro when the device was looked up. Checkpoint never reads or shows the device’s location.")
        }
        if capabilities.contains(.returnToService), info.kind == .mobileDevice {
            LabeledContent("Return to Service", value: info.returnToServiceEnabled.map { $0 ? "On" : "Off" } ?? "Unknown")
        }
        if let encryption = info.encryption {
            encryptionRow(encryption, kind: info.kind)
        }
        if let security = info.security {
            passcodeRow(security)
                .help(model.product(for: report) == .intune
                      ? "Derived from data protection, which iPhone and iPad enable exactly when a passcode is set."
                      : "")
        }
        if capabilities.contains(.passcodeOnDemand), info.kind == .mobileDevice {
            schoolPasscodeRow
        }
        if capabilities.contains(.softwareUpdate) {
            // Always shown for a device with a Jamf Pro record: "no update
            // plan" is itself the answer, and leaving the row out looked like
            // a feature that did not work.
            if let message = mdmReadErrors[.softwareUpdate] {
                LabeledContent("Software Update") { readFailure(message) }
            } else if isLoadingDDM {
                LabeledContent("Software Update") {
                    ProgressView().accessibilityLabel("In progress").controlSize(.small)
                }
            } else {
                softwareUpdateRow(ddm?.softwareUpdate)
                betaProgramRow(ddm?.softwareUpdate)
            }
        }
        if capabilities.contains(.declarations) {
            declarationRows
        }
    }

    /// Passcode state on Jamf School, which serves it only per device.
    ///
    /// The row shows that it is still loading rather than appearing late, so
    /// an empty passcode state is never mistaken for "no passcode".
    @ViewBuilder
    private var schoolPasscodeRow: some View {
        LabeledContent("Passcode") {
            if let details = schoolDetails {
                VStack(alignment: .trailing, spacing: 2) {
                    switch details.hasPasscode {
                    case true: StatusBadge("Set", style: .success)
                    case false: StatusBadge("Not set", style: .attention)
                    case nil: Text("—").accessibilityLabel("Unknown")
                    }
                    if details.passcodeCompliant == false {
                        WarningLabel("Doesn’t meet requirements")
                            .font(.caption)
                    }
                }
            } else if let message = mdmReadErrors[.passcode] {
                readFailure(message)
            } else {
                ProgressView().accessibilityLabel("In progress").controlSize(.small)
            }
        }
    }

    /// Encryption state from inventory, labeled by device kind: FileVault on
    /// a computer, plain encryption on a mobile device. The mobile case is
    /// only ever an Intune device on a non-Apple platform — on iPhone and
    /// iPad the same flag reports data protection and fills the Passcode row
    /// instead. Distinct from the recovery key, which is fetched only on
    /// request.
    @ViewBuilder
    private func encryptionRow(_ encryption: DiskEncryptionState, kind: DeviceKind) -> some View {
        LabeledContent(kind == .computer ? "FileVault" : "Encryption") {
            VStack(alignment: .trailing, spacing: 2) {
                encryptionStatus(encryption)
                if let warning = encryption.keyValidityWarning {
                    WarningLabel(warning)
                        .font(.caption)
                }
            }
        }
        .help(kind == .mobileDevice ? "Storage encryption, as Intune reports it." : "")
    }

    @ViewBuilder
    private func encryptionStatus(_ encryption: DiskEncryptionState) -> some View {
        switch encryption.status {
        case .enabled: StatusBadge(encryption.displaySummary, style: .success)
        case .notEnabled, .inProgress: StatusBadge(encryption.displaySummary, style: .attention)
        case .ineligible, .unknown: Text(encryption.displaySummary).foregroundStyle(.secondary)
        }
    }

    /// Passcode state for a mobile device. Presence and compliance are shown
    /// together: a device with no passcode can still be compliant when no
    /// profile requires one, so either alone would mislead.
    @ViewBuilder
    private func passcodeRow(_ security: MobileSecurityState) -> some View {
        if security.passcodePresent != nil || security.passcodeCompliant != nil {
            LabeledContent("Passcode") {
                VStack(alignment: .trailing, spacing: 2) {
                    if security.passcodePresent == true {
                        StatusBadge("Set", style: .success)
                    } else if security.passcodePresent == false {
                        StatusBadge("Not set", style: .attention)
                    } else {
                        Text("—")
                    }
                    if security.passcodeCompliantWithProfile == false {
                        WarningLabel("Doesn’t meet the scoped profile")
                            .font(.caption)
                    } else if security.passcodeCompliant == false {
                        WarningLabel("Doesn’t meet requirements")
                            .font(.caption)
                    }
                }
            }
        }
    }

    /// What the device last reported about software updates.
    ///
    /// The version and deadline appear only while an update is outstanding,
    /// and a failure the report still remembers appears as history: the
    /// report keeps all three long after they stop being true.
    @ViewBuilder
    private func softwareUpdateRow(_ update: JamfSoftwareUpdateStatus?) -> some View {
        LabeledContent("Software Update") {
            if let update {
                VStack(alignment: .trailing, spacing: 2) {
                    updateState(update)
                    if let version = update.pendingVersion {
                        Text(version).font(.caption).foregroundStyle(.secondary)
                    }
                    if update.hasPendingUpdate, let deadline = update.deadline {
                        let overdue = deadline < Date()
                        Text("\(overdue ? "Was due" : "Due") \(DateFormatting.short(deadline))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // Enforcement is not restated here: the deadline above
                    // only exists while an update is enforced, and the
                    // Update Enforcement row below says what by and when.
                    if update.hasPendingUpdate, let reported = update.offerReportedAt {
                        Text("Reported \(DateFormatting.short(reported))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if update.hasCurrentFailure {
                        // The readable sentence, with the whole NSError text
                        // kept in the tooltip for diagnosis.
                        WarningLabel(update.failureSummary ?? "Software update failed.")
                            .font(.caption)
                            .multilineTextAlignment(.trailing)
                            .help(update.lastFailureReason ?? "")
                        if let at = update.lastFailureAt {
                            Text("Failed \(DateFormatting.short(at))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if update.hasPastFailure, let at = update.lastFailureAt {
                        // Deliberately quiet and past tense: this is a
                        // record of an attempt that is no longer current.
                        Text("Last failed \(DateFormatting.short(at))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(update.failureSummary ?? "Software update failed.")
                    }
                }
            } else {
                Text("Not reported")
                    .foregroundStyle(.secondary)
                    .help("The device has sent no declarative status report, so it’s either not managed declaratively or hasn’t reported yet.")
            }
        }
    }

    /// Whether the device is on a beta release, stated either way.
    ///
    /// Its own row rather than a line under Software Update: it is a standing
    /// fact about the device rather than part of a pending update, and "not
    /// enrolled" is worth saying rather than leaving to be inferred from an
    /// absent line.
    @ViewBuilder
    private func betaProgramRow(_ update: JamfSoftwareUpdateStatus?) -> some View {
        if let update, let beta = update.betaDisplay {
            LabeledContent("Beta Program") {
                Text(beta)
                    .foregroundStyle(update.isInBetaProgram ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    /// The failure badge is reserved for the state that is itself a failure.
    /// Marking "Ready to install" failed because a later attempt failed
    /// labels a sound state as a broken one, and the failure below already
    /// says so.
    @ViewBuilder
    private func updateState(_ update: JamfSoftwareUpdateStatus) -> some View {
        if update.isFailedState {
            StatusBadge(update.displayState, style: .failure)
        } else {
            Text(update.displayState)
                .foregroundStyle(update.hasPendingUpdate ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        }
    }

    /// What the device made of the declarations sent to it, and when it last
    /// said so.
    ///
    /// Its own rows because the server's view and the device's can disagree:
    /// Jamf Pro reports a Blueprint as deployed once it has handed the
    /// declaration over, while the device decides whether it can be applied.
    /// A rejected software update declaration means nothing is enforcing
    /// updates, however healthy the Blueprint looks.
    @ViewBuilder
    private var declarationRows: some View {
        if let ddm, !ddm.declarations.isEmpty {
            // Once the declaration has been read back, its identifier settles
            // which one enforces updates. Without it, the device's own
            // wording is the only clue.
            let rejected = ddm.invalidDeclarations.first { $0.identifier == enforcement?.declarationID }
                ?? ddm.rejectedUpdateEnforcement
            if rejected != nil || enforcement != nil {
                let installed = report.mdm.value?.osVersion
                let satisfied = enforcement?.isSatisfied(
                    byOSVersion: installed,
                    build: report.mdm.value?.osBuild
                ) ?? false
                LabeledContent("Update Enforcement") {
                    VStack(alignment: .trailing, spacing: 2) {
                        if rejected != nil {
                            StatusBadge("Rejected by the device", style: .failure)
                        } else if satisfied {
                            Text("Satisfied").foregroundStyle(.secondary)
                        } else {
                            Text("Outstanding").foregroundStyle(.primary)
                        }
                        // The target, read from the declaration. It is the
                        // version a device is actually held to, which is not
                        // the same as the one it has been offered.
                        if let target = enforcement?.targetVersion {
                            Text(target).font(.caption).foregroundStyle(.secondary)
                        }
                        // A date in the past means a missed deadline only
                        // while the target is still owed. On a device that
                        // complied it is just when it had to comply by.
                        if !satisfied, let due = enforcement?.targetLocalDateTime {
                            let overdue = due < Date()
                            Text("\(overdue ? "Was due" : "Due") \(DateFormatting.short(due))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !satisfied, let installed, !installed.isEmpty {
                            Text("Installed \(installed)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !satisfied, enforcement?.isMajorUpgrade(fromOSVersion: installed) == true {
                            Text("Major upgrade")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        // Apple's own words: they name the version that no
                        // longer applies, which is the actionable part.
                        ForEach(Array((rejected?.reasons ?? []).prefix(2)), id: \.self) { reason in
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        if let declaration = rejected { blueprintLink(for: declaration) }
                    }
                }
            }
            LabeledContent("Declarations") {
                VStack(alignment: .trailing, spacing: 2) {
                    if ddm.invalidDeclarations.isEmpty && ddm.notAppliedDeclarations.isEmpty {
                        Text(declarationSummary(ddm)).foregroundStyle(.secondary)
                    } else {
                        WarningLabel(declarationSummary(ddm))
                    }
                    // Ones already spelled out above are not repeated.
                    ForEach(otherInvalidDeclarations(ddm)) { declaration in
                        Text(declaration.reasons.first ?? declaration.identifier)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                }
            }
        }
        if let reported = ddm?.reportedAt {
            LabeledContent("Status Reported") {
                // A report months old describes a device that has stopped
                // talking, not one that is in the state shown above.
                let stale = reported < Date().addingTimeInterval(-30 * 24 * 60 * 60)
                Text(DateFormatting.short(reported) + (stale ? " · over a month old" : ""))
                    .foregroundStyle(.secondary)
                    .help(stale ? "Over a month old, so everything above may have changed since." : "")
            }
        }
    }

    /// Counts every outcome, not just the good one. A device can hold two
    /// dozen declarations with only one in effect, and reporting the active
    /// count alone would read as healthy.
    private func declarationSummary(_ ddm: JamfDDMStatus) -> String {
        var parts = ["\(ddm.activeDeclarations.count) active"]
        if !ddm.invalidDeclarations.isEmpty {
            parts.append("\(ddm.invalidDeclarations.count) invalid")
        }
        if !ddm.notAppliedDeclarations.isEmpty {
            parts.append("\(ddm.notAppliedDeclarations.count) not applied")
        }
        return parts.joined(separator: ", ")
    }

    private func otherInvalidDeclarations(_ ddm: JamfDDMStatus) -> [JamfDeclaration] {
        let named = ddm.rejectedUpdateEnforcement?.identifier
        return ddm.invalidDeclarations.filter { $0.identifier != named }
    }

    /// Links a declaration back to the Blueprint that produced it, named when
    /// the connection can resolve one and identified by UUID otherwise.
    ///
    /// The link is built from the server URL rather than the API host, since
    /// the gateway serves no web interface.
    @ViewBuilder
    private func blueprintLink(for declaration: JamfDeclaration) -> some View {
        if let blueprint = declaration.blueprintID,
           let url = model.blueprintURL(blueprint, for: report) {
            Link(blueprintName ?? "Open Blueprint", destination: url)
                .font(.caption)
                .help(blueprintName == nil ? blueprint : "Blueprint \(blueprint)")
        }
    }

    @ViewBuilder
    private func mdmActions(_ info: ManagedDeviceInfo) -> some View {
        let capabilities = model.capabilities(for: report)
        if capabilities.contains(.sites), !model.sites(for: report).isEmpty {
            Picker("Site", selection: $siteSelection) {
                Text("None").tag("-1")
                ForEach(model.sites(for: report)) { site in
                    Text(site.name).tag(site.id)
                }
            }
            Button("Apply Site") { pending = .applySite }
                .disabled(siteSelection == (info.siteID ?? "-1"))
        }
        if capabilities.contains(.locations), !model.locations(for: report).isEmpty {
            Picker("Location", selection: $locationSelection) {
                Text("None").tag(String?.none)
                ForEach(model.locations(for: report)) { location in
                    Text(location.name).tag(Optional(location.id))
                }
            }
            Button("Apply Location") { pending = .applyLocation }
                .disabled(locationSelection == nil || locationSelection == info.locationID)
        }
        if capabilities.contains(.prestageScope), let error = info.prestageReadError {
            // unknown, so no picker that would read "None"
            LabeledContent("PreStage") { readFailure(error, retry: false) }
        } else if capabilities.contains(.prestageScope) {
            Picker("PreStage", selection: $prestageSelection) {
                Text("None").tag(String?.none)
                ForEach(prestageChoices) { prestage in
                    Text(prestage.displayName).tag(Optional(prestage.id))
                }
            }
            Button("Apply PreStage") { pending = .applyPrestage }
                .disabled(prestageSelection == info.prestageID)
        }
        if capabilities.contains(.assetTag) {
            let tagChanged = assetTagField.trimmingCharacters(in: .whitespaces) != (info.assetTag ?? "")
            // Return asks the same confirmation as the button
            TextField("Asset Tag", text: $assetTagField, prompt: Text("None"))
                .onSubmit { if tagChanged { pending = .applyAssetTag } }
            if tagChanged {
                Text("Not applied yet: choose Apply Asset Tag or press Return.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Apply Asset Tag") { pending = .applyAssetTag }
                .disabled(!tagChanged)
        }
        // Recovery secrets are read on demand and never kept on the report, so
        // they are not fetched by a lookup and do not appear in the table.
        if capabilities.contains(.recoverySecrets), info.kind == .computer {
            // Dimmed only when the disk is known not to be encrypted. While
            // encrypting, or when the state cannot be read, the key may still
            // exist, so the button stays available.
            let noKeyExpected = info.encryption?.isEncrypted == false
            Button("Show FileVault Recovery Key", action: showFileVaultKey)
            .disabled(noKeyExpected)
            .help(noKeyExpected ? "FileVault isn’t enabled on this Mac." : "")
            .accessibilityHint(noKeyExpected ? "FileVault isn’t enabled on this Mac." : "")
            if noKeyExpected {
                Text("FileVault isn’t enabled on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Show Recovery Lock Password", action: showRecoveryLock)
            Button("Show Device Lock PIN", action: showLockPIN)
        }
        // Destructive action last, matching Release in the Apple block.
        Button(model.product(for: report).removeRecordAction, role: .destructive) { pending = .deleteRecord }
    }

    /// One row per managed local administrator account Jamf Pro holds, in the
    /// shape the Jamf Pro interface uses. Accounts are enumerated rather than
    /// assumed: a Mac may carry the PreStage account, the one the Jamf binary
    /// created, both, or neither, under any username.
    @ViewBuilder
    private var localAdminRows: some View {
        ForEach(localAdmins) { account in
            LabeledContent(account.username) {
                HStack(spacing: 12) {
                    Text(account.sourceLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("View") { pending = .viewLocalAdminPassword(account) }
                }
            }
        }
        Text("Viewing a password causes Jamf Pro to rotate it \(rotationDescription).")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// Loads the detail that is fetched per device rather than per lookup.
    /// Apple's reads show their error in place of the value;
    /// the others stay silent: they are supplementary, the LAPS privilege is
    /// optional, and this runs every time a device is selected.
    private func loadDeviceDetail() async {
        localAdmins = []
        rotationTime = nil
        ddm = nil
        enforcement = nil
        blueprintName = nil
        loadedCoverage = nil
        schoolDetails = nil
        compliance = nil
        activationLock = nil
        appleDetail = nil
        appleReadErrors = [:]
        mdmReadErrors = [:]
        isLoadingDDM = false
        isLoadingActivationLock = report.abm.value?.isReleased == false
        // A read canceled because the selection moved on (the task's ID
        // changed) writes nothing: neither its value nor its cancellation
        // as an error.
        func cancelled(_ error: (any Error)? = nil) -> Bool {
            Task.isCancelled || error is CancellationError
        }
        do {
            let coverage = try await model.appleCareCoverage(for: report)
            if cancelled() { return }
            loadedCoverage = coverage
        } catch {
            if cancelled(error) { return }
            appleReadErrors[.coverage] = describe(error)
        }
        do {
            let lock = try await model.activationLock(for: report)
            if cancelled() { return }
            activationLock = lock
        } catch {
            if cancelled(error) { return }
            appleReadErrors[.activationLock] = describe(error)
        }
        isLoadingActivationLock = false
        guard report.mdm.value != nil else { return }
        // Only ask each product for what it actually serves: a Jamf School
        // server has none of the endpoints below, and a Jamf Pro one carries
        // passcode state in the lookup already.
        if model.capabilities(for: report).contains(.passcodeOnDemand) {
            do {
                let details = try await model.jamfSchoolDetails(for: report)
                if !cancelled() { schoolDetails = details }
            } catch {
                if !cancelled(error) { mdmReadErrors[.passcode] = describe(error) }
            }
            return
        }
        if report.mdm.value?.managedByApple == true {
            do {
                let detail = try await model.appleManagementDetail(for: report)
                if cancelled() { return }
                appleDetail = detail
            } catch {
                if cancelled(error) { return }
                appleReadErrors[.management] = describe(error)
            }
        }
        do {
            let compliance = try await model.deviceCompliance(for: report)
            if cancelled() { return }
            self.compliance = compliance
        } catch {
            if cancelled(error) { return }
            mdmReadErrors[.compliance] = describe(error)
        }
        // Gated rather than left to the client factory to refuse: a product
        // with no declarative reporting should not be asked in the first
        // place, and the same goes for the recovery secrets below.
        guard model.capabilities(for: report).contains(.declarations) else { return }
        isLoadingDDM = true
        let ddm: JamfDDMStatus?
        do {
            ddm = try await model.ddmStatus(for: report)
            if cancelled() { return }
        } catch {
            if cancelled(error) { return }
            mdmReadErrors[.softwareUpdate] = describe(error)
            ddm = nil
        }
        isLoadingDDM = false
        self.ddm = ddm
        // Both need the status first, and neither is worth a request for a
        // device with nothing declarative to say.
        if let ddm {
            let enforcement = await model.updateEnforcement(in: ddm, for: report)
            if cancelled() { return }
            self.enforcement = enforcement
            if let blueprint = ddm.rejectedUpdateEnforcement?.blueprintID
                ?? ddm.declarations.compactMap(\.blueprintID).first {
                let name = await model.blueprintName(for: blueprint, report: report)
                if cancelled() { return }
                blueprintName = name
            }
        }
        guard report.mdm.value?.kind == .computer,
              model.capabilities(for: report).contains(.recoverySecrets) else { return }
        let admins: [JamfLocalAdminAccount]
        do {
            admins = try await model.localAdminAccounts(for: report)
            if cancelled() { return }
        } catch {
            if cancelled(error) { return }
            mdmReadErrors[.localAdmins] = describe(error)
            return
        }
        localAdmins = admins
        if !admins.isEmpty {
            let rotation = await model.localAdminRotationTime(for: report)
            if !cancelled() { rotationTime = rotation }
        }
    }

    /// Fetches a secret and shows it in a sheet. Nothing is retained after the
    /// sheet is dismissed.
    // The three secrets, from their buttons or the Device menu.
    private func showFileVaultKey() {
        reveal(title: "FileVault Recovery Key") {
            let key = try await model.fileVaultRecoveryKey(for: report)
            return (key.personalRecoveryKey, key.validityStatus.map { "Key status: \($0)" })
        }
    }

    private func showRecoveryLock() {
        reveal(title: "Recovery Lock Password") {
            (try await model.recoveryLockPassword(for: report), nil)
        }
    }

    private func showLockPIN() {
        reveal(title: "Device Lock PIN") {
            (try await model.deviceLockPIN(for: report), "Set when the Mac was locked through Jamf Pro.")
        }
    }

    private func reveal(title: String, _ fetch: @escaping () async throws -> (String, String?)) {
        isWorking = true
        Task {
            do {
                let (value, note) = try await fetch()
                revealedSecret = RevealedSecret(title: title, value: value, note: note)
            } catch {
                model.actionFailure = ActionFailure(error, title: "Couldn’t Show \(title)")
            }
            isWorking = false
        }
    }

    // MARK: MDM commands

    /// The command's confirmation, from its button or the Device menu.
    private func requestCommand(_ command: MDMCommand) {
        guard let confirmation = model.commandConfirmation(command, reports: [report]) else { return }
        if confirmation.opensSheet {
            typed = model.typedConfirmation(command, confirmation, reports: [report])
        } else {
            pending = .command(command)
        }
    }

    /// The inspector's actions for the Device menu: the same buttons, the
    /// same confirmations, dimmed when the button is. Only what the
    /// inspector shows is filled in; the menu dims the rest
    /// (`DeviceMenuCatalog`).
    private var deviceMenu: DeviceActions {
        var actions = DeviceActions()
        actions.appleTitle = appleSectionTitle
        actions.recordTitle = mdmSectionTitle
        if let info = report.abm.value, !info.isReleased {
            let releaseUnavailable = model.releaseUnavailabilityReason(for: [report])
            actions.add(DeviceMenuItem(id: "apply", title: "Apply MDM Assignment",
                                       action: mdmSelection == info.mdmServerID ? nil : { pending = .applyMDM }))
            actions.add(DeviceMenuItem(id: "unassign", title: "Unassign from Device Management Service",
                                       action: info.mdmServerID == nil ? nil : { pending = .unassignMDM }))
            if info.device.hasActiveMigration {
                actions.add(DeviceMenuItem(id: "updateDeadline", title: "Update Deadline", action: { pending = .updateDeadline }))
                actions.add(DeviceMenuItem(id: "cancelMigration", title: "Cancel Migration", isDestructive: true,
                                           action: { pending = .cancelMigration }))
            } else if info.device.isMdmMigrationCapable == true {
                actions.add(DeviceMenuItem(id: "scheduleMigration", title: "Assign with Migration Deadline",
                                           action: mdmSelection == nil || mdmSelection == info.mdmServerID
                                               ? nil : { pending = .scheduleMigration }))
            }
            actions.add(DeviceMenuItem(id: "release", title: "Release from \(info.orgName ?? model.abmKind.label)", isDestructive: true,
                                       action: releaseUnavailable == nil ? { pending = .release } : nil))
        }
        if let info = report.mdm.value, !info.managedByApple {
            recordMenuItems(info, into: &actions)
        }
        for (other, title) in zip(report.otherRecords, model.otherRecordMenuTitles(report.otherRecords)) {
            actions.otherRecords.append(DeviceMenuItem(id: String(describing: other.key), title: title,
                                                       isDestructive: true, action: { pending = .removeOtherRecord(other) }))
        }
        if report.mdm.value != nil {
            let product = model.commandProduct(for: [report])
            for command in model.commands(for: report) {
                let unavailable = commandUnavailable(command)
                let opensSheet = model.commandConfirmation(command, reports: [report])?.opensSheet == true
                actions.add(DeviceMenuItem(id: command.rawValue, title: command.title(on: product) + (opensSheet ? "…" : ""),
                                           isDestructive: command.isDestructive,
                                           action: unavailable == nil ? { requestCommand(command) } : nil))
            }
            if let record = model.lastAppleCommand(for: report), record.canCheckAgain(report.serial) {
                actions.add(DeviceMenuItem(id: "checkAgain", title: "Check \(record.title) Again", action: { checkAgain() }))
            }
        }
        return actions
    }

    /// The MDM section's record changes, secrets and removal, for the Device
    /// menu: shown and dimmed as the section's buttons are.
    private func recordMenuItems(_ info: ManagedDeviceInfo, into actions: inout DeviceActions) {
        let capabilities = model.capabilities(for: report)
        if capabilities.contains(.sites), !model.sites(for: report).isEmpty {
            actions.add(DeviceMenuItem(id: "applySite", title: "Apply Site",
                                       action: siteSelection == (info.siteID ?? "-1") ? nil : { pending = .applySite }))
        }
        if capabilities.contains(.locations), !model.locations(for: report).isEmpty {
            actions.add(DeviceMenuItem(id: "applyLocation", title: "Apply Location",
                                       action: locationSelection == nil || locationSelection == info.locationID
                                           ? nil : { pending = .applyLocation }))
        }
        if capabilities.contains(.prestageScope), info.prestageReadError == nil {
            actions.add(DeviceMenuItem(id: info.kind == .computer ? "applyComputerPrestage" : "applyMobilePrestage",
                                       title: "Apply PreStage",
                                       action: prestageSelection == info.prestageID ? nil : { pending = .applyPrestage }))
        }
        if capabilities.contains(.assetTag) {
            let tagChanged = assetTagField.trimmingCharacters(in: .whitespaces) != (info.assetTag ?? "")
            actions.add(DeviceMenuItem(id: "applyAssetTag", title: "Apply Asset Tag",
                                       action: tagChanged ? { pending = .applyAssetTag } : nil))
        }
        if capabilities.contains(.recoverySecrets), info.kind == .computer {
            let noKeyExpected = info.encryption?.isEncrypted == false
            actions.add(DeviceMenuItem(id: "showFileVaultKey", title: "Show FileVault Recovery Key",
                                       action: noKeyExpected ? nil : { showFileVaultKey() }))
            actions.add(DeviceMenuItem(id: "showRecoveryLock", title: "Show Recovery Lock Password", action: { showRecoveryLock() }))
            actions.add(DeviceMenuItem(id: "showLockPIN", title: "Show Device Lock PIN", action: { showLockPIN() }))
        }
        actions.localAdmins = localAdmins.map { account in
            DeviceMenuItem(id: account.id, title: account.username, action: { pending = .viewLocalAdminPassword(account) })
        }
        actions.add(DeviceMenuItem(id: "removeRecord", title: model.product(for: report).removeRecordAction, isDestructive: true,
                                   action: { pending = .deleteRecord }))
    }

    /// Why the command is dimmed for this device, or nil: the route or
    /// connection first, then what Checkpoint knows of the device.
    private func commandUnavailable(_ command: MDMCommand) -> String? {
        model.commandUnavailableReason(command, reports: [report]) ?? model.commandInapplicability(command, for: report)
    }

    @ViewBuilder
    private func commandButtons(_ info: ManagedDeviceInfo) -> some View {
        let product = model.commandProduct(for: [report])
        let commands = model.commands(for: report)
        ForEach(commands, id: \.self) { command in
            let unavailable = commandUnavailable(command)
            // An ellipsis when it opens a sheet to type into (the PIN, a message).
            let opensSheet = model.commandConfirmation(command, reports: [report])?.opensSheet == true
            Button(command.title(on: product) + (opensSheet ? "…" : ""),
                   role: command.isDestructive ? .destructive : nil) {
                requestCommand(command)
            }
            .disabled(unavailable != nil)
            .help(unavailable ?? command.consequence(on: product))
            .accessibilityHint(unavailable ?? "")
        }
        // Each reason once: several commands often share one.
        let blocked = commands
            .compactMap { commandUnavailable($0) }
            .reduce(into: [String]()) { reasons, reason in
                if !reasons.contains(reason) { reasons.append(reason) }
            }
        if !blocked.isEmpty {
            Text(blocked.joined(separator: " "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The last command sent through Apple Business to this device in this
    /// session, with Check Again (one status read, nothing sent).
    @ViewBuilder
    private var lastAppleCommandRow: some View {
        if let record = model.lastAppleCommand(for: report) {
            LabeledContent("Last Command") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(record.title)
                    if let line = record.line(for: report.serial) {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            // only a send Apple gave a command for has a status to read again
            if record.canCheckAgain(report.serial) {
                Button(action: checkAgain) {
                    CheckAgainLabel(isChecking: isCheckingAgain)
                }
                .help("Reads the command’s status from Apple Business once more. Nothing is sent to the device.")
                .accessibilityLabel("Check \(record.title) Again")
                .accessibilityValue(isCheckingAgain ? "Reading" : "")
            }
        }
    }

    /// One status read of the last Apple Business command, nothing sent:
    /// from its button (which shows a spinner meanwhile) or the Device menu.
    private func checkAgain() {
        guard !isWorking, !model.isActing else { return }
        isCheckingAgain = true
        run(failure: "Couldn’t Check the Command") {
            defer { isCheckingAgain = false }
            let outcome = try await model.checkAppleCommandAgainReport(for: report)
            model.report(outcome.message ?? "", incomplete: outcome.incomplete, for: [report.serial])
        }
    }

    /// Sends to the devices the confirmation was asked for (`reports`, kept
    /// when it was shown), else to this device as it is now.
    private func execute(_ command: MDMCommand, on reports: [DeviceReport]? = nil,
                         approval: MDMCommand.Confirmation.Approval?, notifyingUser: Bool = false) {
        let asked = reports ?? [report]
        let product = model.commandProduct(for: asked)
        let title = command.title(on: product) + (notifyingUser ? " (asking the user)" : "")
        let place = model.commandPlaceLabel(for: asked)
        let serial = report.serial
        run(failure: "Couldn’t Send \(command.title(on: product))") {
            let outcome = try await model.runCommand(command, reports: asked, approval: approval, notifyingUser: notifyingUser)
            // Apple Business says what each device answered; the others "sent to"
            model.report(outcome.message ?? "\(title): sent to \(serial) in \(place).", incomplete: outcome.incomplete, for: [serial])
        }
    }

    // MARK: Helpers

    /// Reads the report fresh from the model rather than from this view
    /// value: the async `run` closure captures the view (and its `report`)
    /// from before the action, so syncing from `self.report` there would
    /// reset the pickers to the pre-action values.
    private func syncSelections() {
        let current = model.reports.first { $0.serial == report.serial } ?? report
        mdmSelection = current.abm.value?.mdmServerID
        prestageSelection = current.mdm.value?.prestageID
        assetTagField = current.mdm.value?.assetTag ?? ""
        siteSelection = current.mdm.value?.siteID ?? "-1"
        locationSelection = current.mdm.value?.locationID
    }

    /// - Parameter failure: the alert's title when it fails, e.g.
    ///   "Couldn’t Change Site"; "Action Failed" without one.
    private func run(successMessage: String? = nil, failure: String? = nil, _ operation: @escaping () async throws -> Void) {
        // one action at a time, in the whole window: a second click while
        // one runs does nothing
        guard !isWorking, !model.isActing else { return }
        isWorking = true
        model.beginAction()
        model.clearStatus()
        Task {
            defer { model.endAction() }
            do {
                try await operation()
                // In the window's status bar, not a pop-up to dismiss.
                if let successMessage { model.report(successMessage, for: [report.serial]) }
            } catch {
                // Stopped by the user: said in the status bar only. Anything
                // else also in the window's alert, kept when another device
                // is selected meanwhile.
                if !Stopping.isStop(error) { model.actionFailure = ActionFailure(error, title: failure) }
                model.report(error, for: [report.serial])
            }
            isWorking = false
            syncSelections()
        }
    }
}
