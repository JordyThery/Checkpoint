import Foundation
import JTKit
import Observation

// MARK: - Report models

enum FetchState<Value: Sendable>: Sendable {
    case pending
    case notConfigured
    case found(Value)
    case notFound
    case failed(String)

    var value: Value? {
        if case .found(let value) = self { return value }
        return nil
    }
}

struct ABMInfo: Sendable {
    var device: ABMDevice
    /// The organization the device was found in. Every lookup path sets it.
    var orgID: UUID?
    var orgName: String?
    var mdmServerID: String?
    var mdmServerName: String?
    var coverage: [AppleCareCoverage]
    /// False when the lookup came from an organization snapshot, which has no
    /// bulk source for AppleCare. Coverage is then read on demand instead.
    var coverageLoaded: Bool = true
    /// Apple says the device is assigned, but which service couldn't be read:
    /// shown as unknown, not unassigned.
    var assignmentUnknown: Bool = false
    /// When Apple was asked for this: the time of the organization's read
    /// it came from, or of the lookup that read the device itself. A refresh
    /// never replaces it with an older read (`refreshRows`).
    var readAt: Date?

    var isReleased: Bool { device.releasedFromOrgDateTime != nil }
}

/// What a combined lookup concluded about one device's MDM records, read off
/// Apple's assignment, each record's enrollment method, and each record's
/// activity. Only a lookup across several connections produces one.
nonisolated enum MDMVerdict: Hashable, Sendable {
    /// The records and Apple's assignment agree.
    case consistent
    /// Apple assigns the device to `expected`, and the device's working
    /// record is not there — the named connections hold one instead.
    case assignedElsewhere(expected: String, actual: [String])
    /// The record on the assigned connection is accompanied by records on the
    /// named connections. A device enrolls in one MDM at a time, so those
    /// are stale.
    case staleElsewhere(stale: [String])
    /// The working record's connection holds more than one record for the
    /// device (a replaced logic board, an older enrollment), and no other
    /// connection holds one. Those records are never stale cleanup
    /// candidates: the inspector shows each under "Another Record on …".
    case moreThanOneRecord(on: String)
    /// The device sits in an Apple organization unassigned to any device
    /// management service, or released from the organization, yet records
    /// exist.
    case unassignedWithRecords
    /// Apple and the records agree, but Jamf Pro reports the device waiting
    /// in Setup Assistant for its configuration (`awaitingConfiguration`).
    /// The record is the device's working one, so it is never a stale
    /// cleanup candidate.
    case waitingInSetup
    /// Waiting in Setup Assistant too, but a connection couldn't be read:
    /// the finding stands, and the reason says that the rest isn't settled.
    case waitingInSetupUnverified(String)
    /// The signals disagree, or cannot settle it, and the reason says why.
    case unverified(String)

    /// One sentence for the finding column and the inspector.
    var summary: String? {
        switch self {
        case .consistent:
            nil
        case .assignedElsewhere(let expected, let actual):
            "Assigned to \(expected); record on \(actual.formatted(.list(type: .and)))"
        case .staleElsewhere(let stale):
            "Stale record on \(stale.formatted(.list(type: .and)))"
        case .moreThanOneRecord(let connection):
            "\(connection) holds more than one record"
        case .unassignedWithRecords:
            "Unassigned in Apple, yet has an MDM record"
        case .waitingInSetup:
            "Waiting in Setup Assistant"
        case .waitingInSetupUnverified(let reason):
            "Waiting in Setup Assistant. \(reason)"
        case .unverified(let reason):
            reason
        }
    }

    /// Whether the verdict is a definite finding, as opposed to the neutral
    /// badge for what could not be settled.
    var isFinding: Bool {
        switch self {
        case .assignedElsewhere, .staleElsewhere, .moreThanOneRecord, .unassignedWithRecords, .waitingInSetup,
             .waitingInSetupUnverified: true
        case .consistent, .unverified: false
        }
    }
}

/// A whole-organization read rows came from, and when it was made.
nonisolated struct OrganizationRead: Hashable, Sendable {
    let name: String
    let date: Date
}

struct DeviceReport: Identifiable, Sendable {
    let serial: String
    var id: String { serial }
    var abm: FetchState<ABMInfo> = .pending
    /// The device's working record — on the Apple-assigned connection when
    /// one is known, otherwise the most recently active one.
    var mdm: FetchState<ManagedDeviceInfo> = .pending
    /// Records on other connections than the primary's. Filled only by a
    /// lookup across several connections.
    var otherRecords: [ManagedDeviceInfo] = []
    /// See `MDMVerdict`. Nil for a single-connection lookup, a device with no
    /// records, or one in no configured Apple organization.
    var mdmVerdict: MDMVerdict?
    /// Connections whose read failed for this device in a lookup across
    /// several connections: the row's records may be incomplete, so the
    /// inspector names them and Look Up Failed Again reads the row.
    var unreadConnections: [String] = []

    /// The inspector's line naming them, whatever the row's finding is.
    var unreadConnectionsNote: String? {
        guard !unreadConnections.isEmpty else { return nil }
        return "Couldn’t read \(unreadConnections.formatted(.list(type: .and))), so a record there isn’t shown."
    }

    /// The whole-organization reads this row's Apple side came from, for the
    /// status bar; empty when Apple was asked for the row itself.
    var appleReads: [UUID: OrganizationRead] = [:]
    /// When each Apple organization last answered for this device, found or
    /// not: the time of the organization's read the answer came from, or of
    /// the lookup that asked Apple itself. A refresh never puts an older
    /// read of an organization over it (`refreshRows`).
    var appleAnswerTimes: [UUID: Date] = [:]

    /// Apple or an MDM couldn't read the device (a stopped read included).
    var readFailed: Bool {
        if case .failed = abm { return true }
        if case .failed = mdm { return true }
        return !unreadConnections.isEmpty
    }

    /// Every record the lookup found, primary first.
    var allRecords: [ManagedDeviceInfo] {
        (mdm.value.map { [$0] } ?? []) + otherRecords
    }

    /// Whether any record did not come from Automated Device Enrollment —
    /// worth flagging on its own, whatever the verdict.
    var hasNonADERecord: Bool {
        allRecords.contains { $0.enrolledViaADE == false }
    }

    /// Best-effort classification from the MDM record kind, falling back to
    /// the Apple product family. Nil when neither service knows the device.
    var deviceKind: DeviceKind? {
        if let kind = mdm.value?.kind { return kind }
        if let family = abm.value?.device.productFamily {
            return family == "Mac" ? .computer : .mobileDevice
        }
        return nil
    }
}

/// The commands Checkpoint offers, on JTKit's command list:
/// JTKit has the titles, consequences, PIN and confirmation rules and the
/// routing; which commands each product offers, and in which order, is
/// Checkpoint's.
extension MDMCommand {
    /// Commands offered for a device kind, in the order they are shown.
    ///
    /// Restart and Shut Down reach Macs on Jamf Pro too (JTKit 1.15.0:
    /// Restart Computer and Shut Down Computer, "Send Computer Restart
    /// Command" and "Send Computer Shut Down Command"). Restart Computer can
    /// ask the Mac's user instead of restarting at once, a choice in its
    /// confirmation sheet.
    ///
    /// Remove MDM Profile is kept clear of Renew MDM Profile, whose name
    /// reads alike though only one of them is destructive.
    ///
    /// Jamf School has no computer/mobile split at all: one device resource
    /// serves both, so restart and wipe reach a Mac through the same endpoint
    /// as an iPad. Its list is the commands it shares with Jamf Pro; its API
    /// also defines clearing Activation Lock, which is deliberately not
    /// offered because Jamf Pro has no equivalent.
    ///
    /// Intune keeps one collection for every platform, so the split here is
    /// inferred from the platform rather than reported. Lock and clear
    /// passcode are offered for mobile devices only: Graph accepts both
    /// against a Mac, and neither does what the name suggests there.
    /// Bypassing Activation Lock is left out for the same reason as in Jamf
    /// School. Remove MDM Profile is Intune's retire, shown as "Retire
    /// Device" (JTKit's `title(on:)`).
    ///
    /// Lost Mode (2.13.0): Jamf Pro sends it to supervised iPhones and
    /// iPads (Classic API, "Send Mobile Device Lost Mode Command"). Jamf
    /// School and Intune list it dimmed, with
    /// `MDMProduct.lostModeUnavailableReason`: Jamf School's API has none,
    /// and enabling it is in Graph beta only. Apple Business's built-in
    /// device management has its own list (`appleBusinessCommands`).
    ///
    /// Adding or removing a command means a row in the privileges table in
    /// `docs/permissions.md` and in the README's Permissions tables (checked by
    /// `ReadmePermissionsTests`), and one in `docs/platform-api.md` if the
    /// gateway cannot carry it.
    static func commands(for kind: Checkpoint.DeviceKind, product: MDMProduct = .jamfPro) -> [MDMCommand] {
        switch (product, kind) {
        case (.jamfPro, .computer):
            [.lockComputer, .restartComputer, .shutDownComputer, .renewProfile, .redeployFramework, .wipeComputer,
             .blankPush, .unmanage]
        case (.jamfPro, .mobileDevice):
            [.updateInventory, .lockMobile, .clearPasscode, .enableLostMode, .playLostModeSound, .disableLostMode,
             .restartMobile, .shutDownMobile, .wipeMobile, .unmanage, .blankPush, .renewProfile]
        case (.jamfSchool, .computer):
            [.updateInventory, .restartMobile, .wipeComputer, .unmanage]
        // Lost Mode is listed, dimmed with `lostModeUnavailableReason`
        case (.jamfSchool, .mobileDevice):
            [.updateInventory, .enableLostMode, .playLostModeSound, .disableLostMode, .restartMobile, .wipeMobile, .unmanage]
        case (.intune, .computer):
            [.updateInventory, .restartMobile, .shutDownMobile, .wipeComputer, .unmanage]
        case (.intune, .mobileDevice):
            [.updateInventory, .lockMobile, .clearPasscode, .enableLostMode, .playLostModeSound, .disableLostMode,
             .restartMobile, .shutDownMobile, .wipeMobile, .unmanage]
        }
    }

    /// Display order when a mixed selection is shown.
    static let allInDisplayOrder: [MDMCommand] = [
        .updateInventory, .lockComputer, .lockMobile, .clearPasscode,
        .enableLostMode, .playLostModeSound, .disableLostMode,
        .restartComputer, .restartMobile, .shutDownComputer, .shutDownMobile, .renewProfile, .redeployFramework, .blankPush,
        .unmanage, .wipeComputer, .wipeMobile,
    ]

    func applies(to kind: Checkpoint.DeviceKind, product: MDMProduct = .jamfPro) -> Bool {
        Self.commands(for: kind, product: product).contains(self)
    }

    /// Why this command cannot be sent over the given connection, or nil when
    /// it can be. The list of what the gateway cannot carry is repeated for
    /// users in `docs/platform-api.md`, and in the warning shown when a
    /// Platform API connection is chosen in Settings; change them together.
    func unavailabilityReason(via authMethod: MDMAuthMethod) -> String? {
        guard authMethod == .platformGateway, !worksOverPlatformAPI else { return nil }
        return Self.unavailableOverPlatformAPI(self)
    }

    /// Why this command would do nothing to this particular device, or nil.
    /// Distinct from the connection check above: this one is about the state
    /// of the device rather than what the connection can carry.
    func inapplicabilityReason(for info: ManagedDeviceInfo) -> String? {
        guard self == .clearPasscode, info.security?.passcodePresent == false else { return nil }
        return "This device has no passcode set."
    }

    /// Computer lock and wipe require a 6-digit PIN, on Jamf Pro only: Jamf
    /// School's and Intune's wipes take no PIN.
    func needsPIN(product: MDMProduct = .jamfPro) -> Bool {
        needsPIN(on: product.commandProduct)
    }

    func message(for product: MDMProduct = .jamfPro, notifyingUser: Bool = false) -> String {
        consequence(on: product.commandProduct, notifyingUser: notifyingUser)
    }

    /// The command's name on the product: Intune's own for Sync and Retire.
    func title(for product: MDMProduct) -> String {
        title(on: product.commandProduct)
    }
}

extension MDMProduct {
    /// The product in JTKit's command list.
    nonisolated var commandProduct: MDMCommand.Product {
        switch self {
        case .jamfPro: .jamfPro
        case .jamfSchool: .jamfSchool
        case .intune: .intune
        }
    }
}

extension DeviceKind {
    nonisolated var commandKind: MDMCommand.DeviceKind {
        switch self {
        case .computer: .computer
        case .mobileDevice: .mobileDevice
        }
    }

    nonisolated init(_ kind: MDMCommand.DeviceKind) {
        switch kind {
        case .computer: self = .computer
        case .mobileDevice: self = .mobileDevice
        }
    }
}

// MARK: - Date helpers

nonisolated enum DateFormatting {
    static func parseISO(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    /// Parses a timestamp with no time zone, as Jamf Pro gives the times on
    /// declarative status items. Read in the current zone, which is what a
    /// server-local wall-clock time means to whoever is looking at it. The
    /// zoned parser is tried first, in case a release starts sending one.
    static func parseDeviceLocal(_ string: String) -> Date? {
        if let date = parseISO(string) { return date }
        // Report times carry milliseconds; other values do not.
        if let date = parse(string, format: "yyyy-MM-dd'T'HH:mm:ss.SSS", timeZone: .current) { return date }
        return parse(string, format: "yyyy-MM-dd'T'HH:mm:ss", timeZone: .current)
    }

    /// Values inside declarative status items use a space instead of the T and
    /// carry an offset, e.g. `2026-08-31 22:01:00 +0000`.
    static func parseStatusItemDate(_ string: String) -> Date? {
        if let date = parseISO(string) { return date }
        if let date = parse(string, format: "yyyy-MM-dd HH:mm:ss Z", timeZone: nil) { return date }
        return parseDeviceLocal(string)
    }

    /// Converts a Jamf School timestamp into an ISO one.
    ///
    /// Jamf School stamps `2026-09-12 17:42:00` with no offset, in the
    /// instance's own zone rather than UTC. The zone is not on that response;
    /// it appears only on the per-device record, and is passed in here. With
    /// it, a check-in reads correctly wherever the person looking is; without
    /// it, the time is read as local and is wrong by the offset between them.
    static func isoFromInstanceLocal(_ string: String?, timeZone: TimeZone?) -> String? {
        guard let text = string, !text.isEmpty else { return nil }
        // the first 19 characters, as JTKit reads them: fractional seconds or
        // a suffix never blank the date
        let string = String(text.prefix(19))
        let zone = timeZone ?? .current
        guard let date = parse(string, format: "yyyy-MM-dd HH:mm:ss", timeZone: zone)
            ?? parse(string, format: "yyyy-MM-dd'T'HH:mm:ss", timeZone: zone) else { return nil }
        return ISO8601DateFormatter().string(from: date)
    }

    private static func parse(_ string: String, format: String, timeZone: TimeZone?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        if let timeZone { formatter.timeZone = timeZone }
        return formatter.date(from: string)
    }

    static func short(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Jamf reports "never" as the Unix epoch, so treat anything before 1971 as no value.
    private static let earliestPlausibleDate = Date(timeIntervalSince1970: 365 * 24 * 3600)

    /// The parsed date, or nil for an absent, unparseable or epoch value —
    /// "never" must not read as "longest ago".
    static func plausibleDate(_ iso: String?) -> Date? {
        guard let iso, let date = parseISO(iso), date > earliestPlausibleDate else { return nil }
        return date
    }

    static func short(_ iso: String?) -> String {
        guard let iso, !iso.isEmpty else { return "—" }
        guard let date = parseISO(iso) else { return iso }
        guard date > earliestPlausibleDate else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func dateOnly(_ iso: String?) -> String {
        guard let iso, !iso.isEmpty else { return "—" }
        guard let date = parseISO(iso) else { return iso }
        guard date > earliestPlausibleDate else { return "—" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

// MARK: - Lookup model

@MainActor
@Observable
final class LookupModel {
    let settings: AppSettings
    let log: ActivityLog

    /// Lock Computer through Apple Business is offered: starts from
    /// `AppleBusinessCommands.offersLock`; tests of the Lock flow turn it on
    /// for their own model.
    @ObservationIgnored var offersAppleLock = AppleBusinessCommands.offersLock

    var reports: [DeviceReport] = []
    var isLoading = false
    /// Inspector actions under way (`beginAction`/`endAction`). No lookup
    /// starts while one runs: the refresh after it would run beside the
    /// lookup and end its progress line early.
    private(set) var actionsRunning = 0
    /// A lookup, a refresh or an action is running: no new lookup starts.
    var isBusy: Bool { isLoading || actionsRunning > 0 }

    func beginAction() { actionsRunning += 1 }
    func endAction() { actionsRunning = max(0, actionsRunning - 1) }
    /// An inspector action is under way (2.14.1): one at a time in the
    /// window, whichever inspector started it, so every inspector's actions
    /// are dimmed meanwhile.
    var isActing: Bool { actionsRunning > 0 }
    /// The last action's failure, shown by the window (2.14.1): kept here,
    /// not in the inspector, so selecting another device while the action
    /// runs doesn't lose it.
    var actionFailure: ActionFailure?
    /// Progress through a lookup. Zero total means no lookup is running, or
    /// one too small to be worth reporting on.
    private(set) var completedLookups = 0
    private(set) var totalLookups = 0
    /// Which Apple organizations a lookup reads.
    ///
    /// Reading all of them answers a different question — which organization
    /// owns a device — and is effectively read-only, since an Apple action
    /// needs one organization to act in. See `appleActionOrg(for:)`.
    nonisolated enum ABMScope: Hashable, Sendable {
        case organization(UUID)
        case allOrganizations
    }

    /// The organization last chosen, which is saved, or "All" for this
    /// session (JTKit's `AllConnectionsChoice`, never saved). A saved
    /// organization that no longer exists falls back to the first.
    var abmScope: ABMScope {
        get {
            if demo.isOn {
                return appleDemo.usesAll ? .allOrganizations
                    : appleDemo.selected.map { .organization($0.id) } ?? .allOrganizations
            }
            let ids = abmOrgs.map(\.id)
            if appleAll.isInEffect(connectionCount: ids.count) { return .allOrganizations }
            return ConnectionChoiceResolver.single(saved: settings.appleChoiceID, among: ids)
                .map(ABMScope.organization) ?? .allOrganizations
        }
        set {
            if demo.isOn {
                switch newValue {
                case .allOrganizations:
                    appleDemo.isAllChosen = true
                    return
                case .organization(let id) where Self.demoOrgs.contains { $0.id == id }:
                    appleDemo.isAllChosen = false
                    appleDemo.selectedID = id
                    return
                case .organization:
                    demo.isOn = false    // a saved organization leaves demo mode
                }
            }
            switch newValue {
            case .allOrganizations:
                appleAll.isChosen = true
            case .organization(let id):
                appleAll.isChosen = false
                settings.appleChoiceID = id
            }
        }
    }

    /// "All Organizations", for this session only.
    let appleAll = AllConnectionsChoice(title: "All Organizations")

    /// Which MDM connections a lookup reads. Reading all of them answers
    /// where a device's records live — including the stale ones — and is
    /// effectively read-only: an MDM action still needs one connection to
    /// act through. See `mdmActionConnection(for:)`.
    nonisolated enum MDMScope: Hashable, Sendable {
        case connection(UUID)
        case allConnections
    }

    /// The connection last chosen, which is saved, or "All" for this session
    /// only, as for `abmScope`.
    var mdmScope: MDMScope {
        get {
            if demo.isOn {
                return mdmDemo.usesAll ? .allConnections
                    : mdmDemo.selected.map { .connection($0.id) } ?? .allConnections
            }
            let ids = mdmConnections.map(\.id)
            if mdmAll.isInEffect(connectionCount: ids.count) { return .allConnections }
            return ConnectionChoiceResolver.single(saved: settings.mdmChoiceID, among: ids)
                .map(MDMScope.connection) ?? .allConnections
        }
        set {
            if demo.isOn {
                switch newValue {
                case .allConnections:
                    mdmDemo.isAllChosen = true
                    return
                case .connection(let id) where Self.demoMDMConnections.contains { $0.id == id }:
                    mdmDemo.isAllChosen = false
                    mdmDemo.selectedID = id
                    return
                case .connection:
                    demo.isOn = false    // a saved connection leaves demo mode
                }
            }
            switch newValue {
            case .allConnections:
                mdmAll.isChosen = true
            case .connection(let id):
                mdmAll.isChosen = false
                settings.mdmChoiceID = id
            }
        }
    }

    /// "All Connections", for this session only.
    let mdmAll = AllConnectionsChoice(title: "All Connections")

    // MARK: Demo mode

    /// Demo Mode (JTKit): while it's on, both roles use the demo
    /// organizations and connections of `DemoWorld` instead of the saved
    /// ones, with fake secrets and a private network inside the app. The
    /// saved connections, the choices and the Keychain are left as they are.
    var demo: DemoMode { settings.demo }

    /// The demo's choice for each role, for this session only.
    let appleDemo: DemoConnectionChoice
    let mdmDemo: DemoConnectionChoice

    /// Contoso (Apple Business) and Contoso Academy (Apple School Manager).
    static let demoOrgs: [ABMConfig] = [Connection.demoAppleBusiness, .demoAppleSchool].map { connection in
        var org = ABMConfig(id: connection.id)
        org.connection = connection
        return org
    }

    /// Contoso's Jamf Pro and Intune, Contoso Academy's Jamf School.
    static let demoMDMConnections: [MDMConnection] = [Connection.demoJamfPro, .demoIntune, .demoJamfSchool].map { connection in
        var server = MDMConnection(id: connection.id)
        server.connection = connection
        return server
    }

    /// Every demo device's serial, for "Sample Serials": Contoso's 42, and
    /// the 3 in its built-in device management (2.13.0).
    static let demoSerials = (DemoWorld.devices + DemoWorld.builtInDevices).map(\.serial)

    /// The Apple organizations in use: the saved ones, or the demo's.
    var abmOrgs: [ABMConfig] { demo.isOn ? Self.demoOrgs : settings.abmOrgs }
    /// The MDM connections in use: the saved ones, or the demo's.
    var mdmConnections: [MDMConnection] { demo.isOn ? Self.demoMDMConnections : settings.mdmConnections }

    /// A connection's secret: the demo's fake one for a demo connection, else
    /// the saved one. A demo connection never reads the Keychain.
    /// - Throws: when the Keychain can't be read, which isn't "no secret".
    func readSecret(for record: CheckpointConnection) throws -> String? {
        if record.connection.isDemo { return try demoSource(for: record)?.secret() }
        return try settings.readSecret(for: record)
    }

    /// Whether a secret is saved, asked without reading it. A Keychain that
    /// can't answer counts as yes: the client is made, and its sign-in, which
    /// reads the secret, reports the Keychain's error where the user sees it.
    func hasSavedSecret(_ record: CheckpointConnection) -> Bool {
        if record.connection.isDemo { return demoSource(for: record) != nil }
        return (try? settings.connections.hasSecret(.main, for: record.connection)) ?? true
    }

    /// Why a connection's secret couldn't be read from the Keychain, for a
    /// client that needs it when it is made (Jamf School).
    @ObservationIgnored private var secretReadFailures: [UUID: String] = [:]
    /// Activation Lock statuses read this session, by organization and
    /// serial (`activationLockKey`), with when; memory only. Nil lock: Apple
    /// didn't say.
    @ObservationIgnored var activationLockReads: [String: (lock: ABMActivationLock?, at: Date)] = [:]

    /// Apple's built-in detail of each device read in this session (Lost
    /// Mode, lock, supervision), for the commands' dimming. Memory only.
    var appleManagedStates: [RecordKey: ABMManagedDeviceDetail] = [:]
    /// Devices in Apple's built-in management whose detail Apple answered
    /// "not found" for at the last read: for a few minutes after enrolling,
    /// Apple refuses commands to them without a reason. Memory only.
    var appleDetailsMissing: Set<RecordKey> = []
    /// Macs and devices whose details Apple answered with a server error at
    /// the last read (2.14.1): it does so while a Mac is locked or being
    /// erased, so Lock Computer isn't offered for them. Memory only.
    var appleDetailsUnavailable: Set<RecordKey> = []
    /// The details read running per device, so the inspector's two readers
    /// share one request (2.13.1).
    @ObservationIgnored private var appleDetailReads: [RecordKey: Task<ABMManagedDeviceDetail?, any Error>] = [:]
    /// The last command through Apple Business per device, for Check Again
    /// (`appleCommandKey`). Memory only.
    var appleCommandRecords: [String: AppleCommandRecord] = [:]
    /// The Lock Computer sent through Apple Business per Mac in this session
    /// (2.14.0, `appleCommandKey`), apart from the last command so a later
    /// command doesn't lose it: Apple can't report a locked Mac's state.
    /// Memory only.
    var appleLockRecords: [String: AppleLockRecord] = [:]
    /// Raised after a command through Apple Business, so the inspector reads
    /// the device's detail again.
    var appleDetailRevision = 0
    /// While a command goes through Apple Business and its status is read:
    /// what the status bar says, with Stop (`stopAppleCommand`).
    var appleCommandProgress: String?
    @ObservationIgnored var appleCommandStop: (() -> Void)?
    /// Connections edited (or their key changed) since the rows were looked
    /// up: a command through Apple Business for those rows is refused until
    /// they are looked up again. Emptied by each lookup. Observed: the
    /// inspector drops what it read before the edit.
    var editedConnections: Set<UUID> = []
    /// How often each connection was edited this session (a rename not
    /// counted): lets Undo Clear tell whether rows from before a Clear were
    /// read from the connection as it is now (`clearedRows()`).
    @ObservationIgnored private(set) var editCounts: [UUID: Int] = [:]

    /// Rows removed by Clear, with what Undo Clear needs to put them back
    /// safely: the connections' edit counts then, the ones already edited,
    /// and Demo Mode's state and switch count then.
    struct ClearedRows {
        let reports: [DeviceReport]
        let editCounts: [UUID: Int]
        let edited: Set<UUID>
        let demoIsOn: Bool
        let demoSwitches: Int
    }

    /// The rows as they are now, for Undo Clear.
    func clearedRows() -> ClearedRows {
        ClearedRows(reports: reports, editCounts: editCounts, edited: editedConnections,
                    demoIsOn: demo.isOn, demoSwitches: demoSwitches)
    }

    /// How often Demo Mode was switched on or off: demo and real results
    /// never share the table, so Undo Clear doesn't cross a switch.
    @ObservationIgnored private(set) var demoSwitches = 0

    /// Whether Demo Mode was switched since these rows were cleared, also
    /// when it was switched back.
    func demoSwitchedSince(_ saved: ClearedRows) -> Bool {
        saved.demoIsOn != demo.isOn || saved.demoSwitches != demoSwitches
    }

    /// Why Undo Clear put nothing back, for the status bar.
    static let undoClearDemoRefusal = "Clear can’t be undone: Demo Mode was switched on or off since. Look the devices up again."

    /// What a demo connection's client uses instead of the Keychain and the
    /// network; nil for a saved connection, which never gets one.
    private func demoSource(for record: CheckpointConnection) -> DemoSource? {
        guard record.connection.isDemo else { return nil }
        // Contoso's built-in device management (JTKit 1.17.0, opt-in): a
        // Mac, an iPad and an iPhone that take commands through Apple
        // Business. Added once; commands change them until Checkpoint quits.
        if case .apple(let org) = record, org.kind == .business {
            demo.appleBusinessServer.addBuiltInDeviceManagement()
        }
        return demo.source(for: record.connection)
    }

    /// The guards for one connection: none for a demo connection, whose
    /// requests reach the in-app demo servers only.
    func guards(for record: CheckpointConnection) -> UnderTestGuards {
        guard demoSource(for: record) == nil else { return .off }
        // under the live switch, commands only through a connection whose role lists test devices
        guard case .mdm(let server) = record else { return underTest.forConnection(receivesCommands: false) }
        return underTest.forConnection(receivesCommands: LiveLaunch.receivesCommands(server.id))
    }

    /// Refuses a device secret read under tests, before any request.
    private func checkSecretRead(_ secret: String, for report: DeviceReport) throws {
        guard let connection = connection(for: report) else { return }
        try guards(for: .mdm(connection)).secretReads.check("\(secret) (\(connection.product.label))")
    }

    /// Called when demo mode is switched: the table is emptied, so demo and
    /// real results never mix. Clients are kept per connection ID, which never
    /// overlap between the two.
    func demoModeChanged() {
        demoSwitches += 1
        clearReports()
    }

    /// Device management services per Apple organization. A service ID means
    /// nothing outside the organization that issued it, so they are never
    /// pooled for an action — only for resolving a name.
    private(set) var mdmServersByOrg: [UUID: [MDMServer]] = [:]
    /// The name lists one connection serves, read with its lookups. Keyed per
    /// connection so one server's lists can never fill another's pickers,
    /// even when a read fails.
    struct ConnectionTaxonomy: Sendable {
        var computerPrestages: [JamfPrestage] = []
        var mobilePrestages: [JamfPrestage] = []
        var sites: [JamfSite] = []
        /// Jamf School locations, that product's equivalent of sites.
        var locations: [JamfSchoolLocation] = []
    }

    private(set) var taxonomyByConnection: [UUID: ConnectionTaxonomy] = [:]

    /// The selected connection's lists, which is what the pickers show.
    /// Empty until that connection has run a lookup.
    private var selectedTaxonomy: ConnectionTaxonomy {
        selectedConnection.flatMap { taxonomyByConnection[$0.id] } ?? ConnectionTaxonomy()
    }

    /// The lists of the connection a report's record came from, for the
    /// pickers the inspector offers on that record.
    private func taxonomy(for report: DeviceReport) -> ConnectionTaxonomy {
        connection(for: report).flatMap { taxonomyByConnection[$0.id] } ?? selectedTaxonomy
    }

    func prestages(for report: DeviceReport) -> [JamfPrestage] { taxonomy(for: report).computerPrestages }
    func mobilePrestages(for report: DeviceReport) -> [JamfPrestage] { taxonomy(for: report).mobilePrestages }
    func sites(for report: DeviceReport) -> [JamfSite] { taxonomy(for: report).sites }
    func locations(for report: DeviceReport) -> [JamfSchoolLocation] { taxonomy(for: report).locations }

    // One client per connection ID, with the connection as it was when the
    // client was made, reused across lookups and actions. Each new ABMClient
    // requests a fresh OAuth token and Apple rate-limits that endpoint hard
    // (HTTP 429 after a few sign-ins), so switching organization or server
    // must not cost a re-authentication. No secret is part of a key: when a
    // connection or its secret is saved or deleted, its client is dropped and
    // forgets its token (`forgetClients(for:)`), so the next request signs in
    // with what is saved now.
    private var abmClients: [UUID: (config: ABMConfig, client: ABMClient)] = [:]
    private var jamfClients: [UUID: (config: MDMConnection, client: JamfClient)] = [:]
    private var jamfSchoolClients: [UUID: (config: MDMConnection, client: JamfSchoolClient)] = [:]
    private var intuneClients: [UUID: (config: MDMConnection, client: Graph.Client)] = [:]
    /// Where the clients send; replaced in tests.
    let session: URLSession
    /// The Apple client's time and waits; a virtual clock in tests.
    private let abmClock: ABMClock
    /// Now, on the Apple client's clock.
    var appleNow: Date { abmClock.now() }
    /// LAPS rotation time per server, cached because it is server-wide.
    private var rotationTimes: [UUID: TimeInterval] = [:]
    /// Blueprint names per server, cached for the same reason.
    private var blueprintNames: [UUID: [String: String]] = [:]
    /// The time zone a Jamf School instance reports its timestamps in, per
    /// server. Instance-wide, and only the per-device endpoint names it, so it
    /// is read once and kept.
    private var jamfSchoolTimeZones: [UUID: TimeZone] = [:]
    /// The last organization snapshot, per Apple Business organization.
    /// Discarded whenever Checkpoint changes anything in Apple Business, and
    /// when the organization's sign-in is edited (not when it's only renamed).
    /// Not private: tests set and read it.
    var abmSnapshots: [UUID: ABMSnapshot] = [:]
    /// Whether the Device Compliance integration is on, per Jamf Pro server.
    /// Instance-wide, so read once and kept. Nil means it has not been
    /// determined, which is not the same as off.
    private var deviceComplianceEnabled: [UUID: Bool] = [:]
    /// Serial → device-enrollment (ADE) instance, per Jamf Pro server.
    private var adeInstances: [UUID: [String: String]] = [:]
    /// ADE serial membership and token identities per connection, for the
    /// combined lookup's classification. Session caches, like the above.
    private var adeSerialsCache: [UUID: Set<String>] = [:]
    private var adeServerUUIDsCache: [UUID: Set<String>] = [:]
    /// Apple's built-in device management fleet, per Business organization.
    /// Session cache like the ADE sets; nil entry means not read yet.
    private var appleManagedFleetCache: [UUID: [String: ABMManagedDevice]] = [:]
    /// One read in flight per server, so a device selection and a bulk
    /// selection arriving together do not both ask for it. Nil on failure,
    /// which is kept distinct from an instance that has no ADE devices.
    private var adeInstanceReads: [UUID: Task<[String: String]?, Never>] = [:]
    /// The connections and organizations the last lookup read, in order.
    /// Nil before the first lookup.
    private var lookupConnectionIDs: [UUID]?
    private var lookupOrgIDs: [UUID]?
    /// The organizations whose rows the last lookup took from a whole-
    /// organization read, with when that read was made.
    private(set) var snapshotReads: [(name: String, date: Date)] = []

    /// A lookup below `snapshotThreshold` reads its devices from Apple
    /// rather than from an organization read longer ago than this: a few
    /// devices cost a few requests, and an assignment changed in Apple
    /// Business since then would otherwise be shown as it was.
    static let snapshotReuseAge: TimeInterval = 5 * 60

    /// For the status bar: when the Apple side of the rows was read, if it
    /// comes from an earlier whole-organization read, e.g. "Apple read at
    /// 9:02". The oldest when several organizations were read.
    var snapshotReadSummary: (text: String, help: String)? {
        guard let oldest = snapshotReads.map(\.date).min() else { return nil }
        let sameDay = Calendar.current.isDate(oldest, inSameDayAs: appleNow)
        let time = oldest.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        let names = snapshotReads.map(\.name).formatted(.list(type: .and))
        return ("Apple read at \(time)",
                "Apple’s side of these devices comes from reading \(names) at \(time). Lookups of fewer than \(Self.snapshotThreshold) devices ask Apple again once that read is more than \(Int(Self.snapshotReuseAge / 60)) minutes old.")
    }

    /// Each connection's target from the last lookup, which the refresh
    /// after an action reuses rather than re-reading the server's lists.
    private var lookupTargets: [UUID: MDMTargetContext] = [:]

    /// From this many devices, the Apple organization is read in full, after
    /// the consent dialog, rather than device by device. Apple allows about
    /// 18 requests a minute per organization and a device costs two
    /// (assignment and AppleCare).
    static let snapshotThreshold = 15

    /// What the organization read is currently doing, for the progress text.
    private(set) var snapshotStatus: String?
    private(set) var isBuildingSnapshot = false

    /// What is refused under tests on saved (non-demo) connections.
    let underTest: UnderTestGuards

    /// Waits before a retry, shown in the window's status line with Stop
    /// while they last (every client's recorder reports here).
    let waits = RequestWaits()

    /// - Parameter underTest: `.off` only for unit tests whose requests go to
    ///   a mock server.
    init(settings: AppSettings, log: ActivityLog? = nil, session: URLSession = .shared, abmClock: ABMClock = .live,
         underTest: UnderTestGuards = .shared) {
        self.settings = settings
        self.log = log ?? ActivityLog()
        // Under tests the saved connections are never reached.
        self.session = UnderTest.isActive && settings.holdsSavedConnections ? UnderTest.refusingSession() : session
        self.abmClock = abmClock
        self.underTest = underTest
        appleDemo = DemoConnectionChoice(mode: settings.demo, connections: Self.demoOrgs.map(\.connection))
        mdmDemo = DemoConnectionChoice(mode: settings.demo, connections: Self.demoMDMConnections.map(\.connection))
        // One organization and one connection at launch: the last single
        // ones chosen. Searching them all is a choice per session rather than
        // the default: most fleets are served by one organization at a time
        // — an MSP works per customer — and a combined read should never be
        // the surprise. JTKit's "All" is never saved, which guarantees it.
        settings.edits.onChange = { [weak self] id, onlyName in self?.forgetClients(for: id, keepingReads: onlyName) }
        // Demo Mode empties the table: not while a lookup, a refresh or an
        // action uses it. The switch waits, and the window says why and
        // cancels it (`DemoSwitchRefusal`).
        settings.demo.asksBeforeSwitching = { [weak self] in self?.isBusy ?? false }
    }

    /// Why Demo Mode can't be switched now.
    static let demoSwitchBusyTitle = "Demo Mode Can’t Be Switched Now"
    static let demoSwitchBusyMessage = "Devices are being read or an action is running. Try again when it has finished."

    /// Drops the connection's client after it was edited (its secret
    /// included) or deleted. A Jamf Pro client still in use by a running
    /// lookup forgets its token too, so its next request signs in with the
    /// secret saved now.
    /// - Parameter keepingReads: only the name changed: the clients go (they
    ///   carry the name into the activity log), but what was read stays, so
    ///   a renamed organization's snapshot isn't read again.
    func forgetClients(for id: UUID, keepingReads: Bool = false) {
        hasPrivateKey[id] = nil
        keyRevision += 1
        abmClients[id] = nil
        jamfSchoolClients[id] = nil
        intuneClients[id] = nil
        guard !keepingReads else {
            if let jamf = jamfClients.removeValue(forKey: id)?.client {
                pendingForget = Task { await jamf.forgetToken() }
            }
            return
        }
        // What was read from the connection goes too: an edit can point the
        // same ID at another instance, whose lists and ADE map differ.
        taxonomyByConnection[id] = nil
        lookupTargets[id] = nil
        adeInstances[id] = nil
        adeInstanceReads[id] = nil
        adeSerialsCache[id] = nil
        adeServerUUIDsCache[id] = nil
        deviceComplianceEnabled[id] = nil
        rotationTimes[id] = nil
        blueprintNames[id] = nil
        jamfSchoolTimeZones[id] = nil
        abmSnapshots[id] = nil
        appleManagedFleetCache[id] = nil
        mdmServersByOrg[id] = nil
        // and what Checkpoint learned of its devices: the same ID may now be
        // another organization or instance
        let prefix = "\(id.uuidString)|"
        activationLockReads = activationLockReads.filter { !$0.key.hasPrefix(prefix) }
        appleCommandRecords = appleCommandRecords.filter { !$0.key.hasPrefix(prefix) }
        appleLockRecords = appleLockRecords.filter { !$0.key.hasPrefix(prefix) }
        appleManagedStates = appleManagedStates.filter { $0.key.connectionID != id }
        appleDetailsMissing = appleDetailsMissing.filter { $0.connectionID != id }
        appleDetailsUnavailable = appleDetailsUnavailable.filter { $0.connectionID != id }
        // a later read never joins one still running on the old account
        appleDetailReads = appleDetailReads.filter { $0.key.connectionID != id }
        editedConnections.insert(id)
        editCounts[id, default: 0] += 1
        guard let jamf = jamfClients.removeValue(forKey: id)?.client else { return }
        pendingForget = Task { await jamf.forgetToken() }
    }

    /// The last Jamf Pro client's forgetting, for tests to wait on.
    @ObservationIgnored private(set) var pendingForget: Task<Void, Never>?

    /// Records the outcome of a user-requested action, alongside the individual
    /// requests the clients log. This tier is what makes the log readable:
    /// it says what was asked for and what came of it, in the app's own words.
    /// `orgName` names the Apple organization an entry belongs to. With
    /// several in scope there is no selected one to fall back on, and an
    /// entry naming none would not say which organization it changed.
    private func recordAction(
        _ service: ActivityService,
        _ summary: String,
        serials: [String],
        outcome: ActivityOutcome = .succeeded,
        orgName: String? = nil,
        connectionName: String? = nil
    ) {
        log.recordAction(
            service: service,
            connection: service.isAppleOrganization
                ? (orgName ?? selectedABMOrg?.displayName)
                : (connectionName ?? selectedConnection?.displayName),
            summary: summary,
            outcome: outcome,
            serials: serials
        )
    }

    /// Runs an action and records its outcome either way, then rethrows so the
    /// view still reports the failure to the user.
    private func recording<T>(
        _ service: ActivityService,
        _ summary: String,
        serials: [String],
        orgName: String? = nil,
        connectionName: String? = nil,
        operation: () async throws -> T
    ) async throws -> T {
        do {
            let result = try await operation()
            recordAction(service, summary, serials: serials, orgName: orgName, connectionName: connectionName)
            return result
        } catch {
            recordAction(
                service,
                "\(summary) — \(describe(error))",
                serials: serials,
                outcome: .failed,
                orgName: orgName,
                connectionName: connectionName
            )
            throw error
        }
    }

    /// Runs Apple writes and logs one Action entry with what Apple made of
    /// them: done; a warning when Apple is still processing or gave no
    /// answer to follow, or when Stop ended the watching after Apple had the
    /// write; a failure, also shown, when Apple reports the job failed,
    /// partly failed or stopped.
    ///
    /// Whatever the outcome, once a write may have reached Apple the
    /// organization's snapshot is discarded and `rows` are read again, so a
    /// partial result shows in the table rather than the state from before.
    /// The action ends when Apple's part is done; the rows are read in the
    /// background, with the lookup's progress line (`refreshInBackground`).
    private func recordingActivity(
        _ org: ABMConfig,
        _ summary: String,
        serials: [String],
        refreshing rows: [String],
        operation: () async throws -> [ABM.ActivityOutcome]
    ) async throws {
        // Under tests no Apple write is ever sent.
        try guards(for: .apple(org)).appleWrites.check("\(summary) (\(org.kind.label))")
        let service = org.kind.activityService
        var failure: (any Error)?
        do {
            let outcomes = try await operation()
            failure = logActivity(org, summary, serials: serials, outcomes: outcomes)
        } catch let partial as PartialSubmission
                    where Stopping.isStop(partial.error) && !partial.outcomes.contains(where: \.isFailure) {
            // Stopped between two activities: those sent are sent, the rest
            // weren't. A stop, not a failure.
            let stopped = StoppedRun(sent: partial.sent, notSent: partial.total - partial.sent)
            log.recordAction(([summary] + Self.sentences(partial.outcomes, org: org)
                              + ["Stopped: \(partial.total - partial.sent) of \(partial.total) devices weren’t sent"]).joined(separator: " — "),
                             failed: false, isWarning: true,
                             service: service.label, connection: org.displayName, devices: serials)
            failure = stopped
        } catch let partial as PartialSubmission {
            let notSent = "\(partial.total - partial.sent) of \(partial.total) devices weren’t sent: \(describe(partial.error))"
            _ = logActivity(org, summary, serials: serials, outcomes: partial.outcomes, failedNote: notSent)
            failure = ActionError(message: ([summary + "."] + Self.sentences(partial.outcomes, org: org) + [notSent + "."])
                .joined(separator: " "))
        } catch let stopped as WatchStopped {
            // Apple has the write: it isn't a failure, only its outcome
            // wasn't followed to the end.
            let note = "Stopped before Apple finished; Apple has the request, so check the devices in \(org.kind.service.portal)."
            log.recordAction(([summary] + Self.sentences(stopped.outcomes, org: org) + [note]).joined(separator: " — "),
                             failed: false, isWarning: true,
                             service: service.label, connection: org.displayName, devices: serials)
            failure = StoppedRun(sent: stopped.sent, notSent: serials.count - stopped.sent)
        } catch {
            recordAction(service, "\(summary) — \(describe(error))", serials: serials,
                         outcome: .failed, orgName: org.displayName)
            failure = error
        }
        invalidateSnapshot(for: org)
        refreshInBackground(rows)
        if let failure { throw failure }
    }

    /// Follows submitted Apple activities, in order. Stop during a watch
    /// ends the watching, not the write: Apple already has it, so it is
    /// reported as sent (`WatchStopped`), never as failed.
    private func watch(_ activityIDs: [String?], with abm: ABMClient, sent: Int) async throws -> [ABM.ActivityOutcome] {
        var outcomes: [ABM.ActivityOutcome] = []
        for id in activityIDs {
            do {
                outcomes.append(try await abm.watch(activityID: id))
            } catch where Stopping.isStop(error) {
                throw WatchStopped(outcomes: outcomes, sent: sent)
            }
        }
        return outcomes
    }

    /// Stop ended the watching of submitted Apple activities: `sent` devices
    /// were sent, and the outcomes followed before it are kept.
    private struct WatchStopped: Error {
        let outcomes: [ABM.ActivityOutcome]
        let sent: Int
    }

    /// The refresh after an Apple write, still running. Only one runs at a
    /// time; tests wait for it.
    private(set) var backgroundRefresh: Task<Void, Never>?

    /// Reads `rows` again after the action has ended, with the lookup's
    /// progress line in the status bar. Reading only the affected devices
    /// can still take minutes at Apple's pace (two requests a device), and
    /// the inspector shouldn't keep its spinner for that. While it runs the
    /// inspectors' actions are dimmed, as during a lookup.
    private func refreshInBackground(_ rows: [String]) {
        let previous = backgroundRefresh
        // Dimmed from the moment the action ends, not when the task starts.
        isLoading = true
        backgroundRefresh = Task {
            await previous?.value
            isLoading = true
            completedLookups = 0
            totalLookups = rows.count
            await refreshRows(rows, countsProgress: true)
            totalLookups = 0
            isLoading = false
        }
    }

    /// Some of an action's Apple activities were submitted before the next
    /// one couldn't be: what was sent, and why the rest wasn't.
    private struct PartialSubmission: Error {
        let outcomes: [ABM.ActivityOutcome]
        let sent: Int
        let total: Int
        let error: any Error
    }

    private static func sentences(_ outcomes: [ABM.ActivityOutcome], org: ABMConfig) -> [String] {
        var seen = Set<String>()
        return outcomes.compactMap { $0.sentence(org.kind.service) }.filter { seen.insert($0).inserted }
    }

    /// Logs what Apple made of the activities; returns the error to show
    /// when one failed.
    private func logActivity(_ org: ABMConfig, _ summary: String, serials: [String],
                             outcomes: [ABM.ActivityOutcome], failedNote: String? = nil) -> ActionError? {
        let sentences = Self.sentences(outcomes, org: org)
        let failed = failedNote != nil || outcomes.contains(where: \.isFailure)
        let warns = outcomes.contains(where: \.isWarning)
        log.recordAction(([summary] + sentences + (failedNote.map { [$0] } ?? [])).joined(separator: " — "),
                         failed: failed, isWarning: warns && !failed,
                         service: org.kind.activityService.label, connection: org.displayName, devices: serials)
        guard failed, failedNote == nil else { return nil }
        return ActionError(message: ([summary + "."] + sentences).joined(separator: " "))
    }

    /// The one organization in scope, or nil when every organization is.
    var selectedABMOrg: ABMConfig? {
        guard case .organization(let id) = abmScope else { return nil }
        return abmOrgs.first { $0.id == id } ?? abmOrgs.first
    }

    /// The organizations a lookup will read, in configured order.
    var abmOrgsInScope: [ABMConfig] {
        switch abmScope {
        case .allOrganizations: abmOrgs.filter(\.isConfigured)
        case .organization: selectedABMOrg.map { $0.isConfigured ? [$0] : [] } ?? []
        }
    }

    /// The device management services of one organization, for its pickers.
    /// Empty for an organization that has not been read yet.
    func mdmServers(for org: ABMConfig?) -> [MDMServer] {
        org.flatMap { mdmServersByOrg[$0.id] } ?? []
    }

    /// Every service across the organizations in scope, for turning an ID
    /// into a name. Never for a picker: an ID belongs to one organization.
    private var allMDMServers: [MDMServer] {
        abmOrgsInScope.flatMap { mdmServersByOrg[$0.id] ?? [] }
    }

    /// The organization the interface takes its labels from. With every
    /// organization in scope the first configured one stands in, since every
    /// label it drives is either neutral or resolved per device.
    var referenceABMOrg: ABMConfig? {
        selectedABMOrg ?? abmOrgs.first
    }

    /// The main window's subtitle (decided by Jordy, 2026-12-12): the Apple
    /// organization and the MDM connection a lookup reads, as the toolbar
    /// chooses them ("Contoso · Lab Jamf", "All Organizations · All
    /// Connections"); empty when nothing is configured.
    var windowSubtitle: String {
        let apple = readsAllABMOrgs ? appleAll.title : (selectedABMOrg ?? abmOrgsInScope.first)?.displayName
        let mdm = readsAllConnections ? mdmAll.title : (selectedConnection ?? mdmConnections.first)?.displayName
        return [apple, mdm].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// True when a lookup is reading more than one organization, which adds
    /// the Organization column and restricts the Apple actions.
    var readsAllABMOrgs: Bool {
        abmScope == .allOrganizations && abmOrgs.count > 1
    }

    /// The one connection in scope, or nil when every connection is.
    var selectedConnection: MDMConnection? {
        guard case .connection(let id) = mdmScope else { return nil }
        return mdmConnections.first { $0.id == id } ?? mdmConnections.first
    }

    /// True when a lookup reads every configured connection, which adds the
    /// Connection column, the findings, and restricts bulk MDM actions to
    /// selections within a single connection.
    var readsAllConnections: Bool {
        mdmScope == .allConnections && mdmConnections.count > 1
    }

    /// Brings the scope back to something that exists, after connections are
    /// added or removed — the MDM side of `reconcileABMScope`.
    ///
    /// A deleted connection already falls back to the first (see
    /// `mdmScope`); this ends "All" once one connection is left, so adding a
    /// second one later doesn't bring a combined read back unasked.
    func reconcileMDMScope() {
        if mdmConnections.count < AllConnectionsChoice.minimumConnections {
            mdmAll.isChosen = false
        }
    }

    /// Two entries addressing the same instance collapse to one, or every
    /// device there would count its record twice. The direct entry wins over
    /// a Platform API one because it carries more commands.
    static func dedupedByInstance(_ connections: [MDMConnection]) -> [MDMConnection] {
        var result: [(connection: MDMConnection, keys: Set<String>)] = []
        for connection in connections {
            let keys = instanceKeys(connection)
            if let index = result.firstIndex(where: { !$0.keys.isDisjoint(with: keys) }) {
                if result[index].connection.authMethod == .platformGateway, connection.authMethod != .platformGateway {
                    result[index].connection = connection
                }
                result[index].keys.formUnion(keys)
            } else {
                result.append((connection, keys))
            }
        }
        return result.map(\.connection)
    }

    /// What identifies the instance a connection reaches. A Platform API
    /// connection is its region and environment, plus its web address when
    /// one is filled in (which is how it meets a direct connection to the
    /// same server). An entry with nothing to identify it gets no key, so it
    /// never collapses into another.
    private static func instanceKeys(_ connection: MDMConnection) -> Set<String> {
        let product = connection.product.rawValue
        var keys = Set<String>()
        func add(_ kind: String, _ value: String) {
            let value = value.trimmingCharacters(in: .whitespaces).lowercased()
            if !value.isEmpty { keys.insert("\(product)|\(kind)|\(value)") }
        }
        switch connection.product {
        case .intune:
            add("tenant", connection.tenantID)
        case .jamfPro where connection.authMethod == .platformGateway:
            if !connection.environmentID.trimmingCharacters(in: .whitespaces).isEmpty {
                add("environment", "\(connection.region.rawValue)|\(connection.environmentID)")
            }
            add("host", connection.normalizedBaseURL)
        case .jamfPro, .jamfSchool:
            add("host", connection.normalizedBaseURL)
        }
        return keys
    }

    /// Whether an organization in scope has its private key. Read in the
    /// window's body, so the Keychain answer is kept per organization until
    /// that organization or its key is saved or deleted (`forgetClients`),
    /// rather than read at every redraw.
    var isABMConfigured: Bool {
        _ = keyRevision    // redraws once a saved key changes
        return abmOrgsInScope.contains { org in
            if let known = hasPrivateKey[org.id] { return known }
            let has = hasSavedSecret(.apple(org))
            hasPrivateKey[org.id] = has
            return has
        }
    }

    /// Whether each organization has a private key, as last read. Not
    /// observed: filled while the window draws.
    @ObservationIgnored private var hasPrivateKey: [UUID: Bool] = [:]
    /// Bumped when a connection or its secret changes, so the window reads again.
    private var keyRevision = 0

    /// Brings the scope back to something that exists, after organizations
    /// are added or removed. A deleted organization already falls back to the
    /// first (see `abmScope`); searching them all makes no sense once one is
    /// left — the popup stops offering that entry — so "All" ends then.
    func reconcileABMScope() {
        if abmOrgs.count < AllConnectionsChoice.minimumConnections {
            appleAll.isChosen = false
        }
    }

    /// Empties the results table. Cached clients are deliberately kept so their
    /// access tokens survive; clearing the list must not cost a fresh sign-in.
    func clearReports() {
        reports = []
        statusMessage = nil
    }

    /// Puts back results that Clear removed (Edit › Undo Clear). Refused
    /// while a lookup or an action runs, which own the table then.
    @discardableResult
    func restoreReports(_ saved: ClearedRows) -> Bool {
        // Rows from before a Demo Mode switch never come back: they would
        // put real devices in the demo's table, or the demo's in the real one.
        guard !demoSwitchedSince(saved) else { return false }
        guard restoreReports(saved.reports) else { return false }
        // A connection edited since (or before) the Clear keeps refusing
        // actions on these rows until they are looked up again, even when a
        // lookup in between forgot the edit.
        let editedSince = Set(editCounts.keys.filter { editCounts[$0] != saved.editCounts[$0] })
        editedConnections.formUnion(saved.edited.union(editedSince))
        return true
    }

    @discardableResult
    func restoreReports(_ saved: [DeviceReport]) -> Bool {
        guard !isLoading, !isBusy, reports.isEmpty else { return false }
        reports = saved
        return true
    }

    /// The outcome of the last action that has no other place to show (a
    /// command sent), for the window's status bar. Replaced by the next one,
    /// and gone when a lookup starts. Each has its own ID, so the same text
    /// twice is still a change (and is said aloud again).
    struct StatusMessage: Equatable {
        let id = UUID()
        let text: String
        /// An action that failed (its alert shows too), or a lookup with
        /// devices that couldn't be read.
        var failed = false
        /// The server didn't confirm a command, so it may have been sent:
        /// shown with a warning symbol, never as failed or as a success.
        var unconfirmed = false
        /// Not finished, not failed: a device hasn't answered yet, or a run
        /// was stopped. Never shown as a success.
        var incomplete = false
        /// The serials of the inspector selection the action started from;
        /// nil for anything else (a lookup's count). That inspector shows it
        /// too while the same devices are selected.
        var origin: Set<String>?

        /// The symbol beside it: the failure cross only for an action that
        /// failed. A command that may have been sent, and a lookup with
        /// devices that couldn't be read, get the warning triangle.
        var indicator: StatusIndicator {
            if unconfirmed { return .warning }
            if failed { return origin == nil ? .warning : .failure }
            return incomplete ? .neutral : .success
        }
    }

    private(set) var statusMessage: StatusMessage?

    /// - Parameter serials: the selection the action started from, so its
    ///   inspector can show the outcome too.
    func report(_ message: String, failed: Bool = false, incomplete: Bool = false, for serials: [String]? = nil) {
        statusMessage = StatusMessage(text: message, failed: failed, incomplete: incomplete, origin: serials.map(Set.init))
    }

    /// An action that ended in an error: stopped by the user, a command the
    /// server didn't confirm (its title says so, on screen and to
    /// VoiceOver), or a failure.
    func report(_ error: any Error, for serials: [String]) {
        let origin = Set(serials)
        if Stopping.isStop(error) {
            statusMessage = StatusMessage(text: describe(error), incomplete: true, origin: origin)
        } else if let unconfirmed = error as? UnconfirmedCommand {
            statusMessage = StatusMessage(text: "\(unconfirmed.title). \(unconfirmed.message)", unconfirmed: true, origin: origin)
        } else {
            statusMessage = StatusMessage(text: describe(error), failed: true, origin: origin)
        }
    }

    /// The last outcome, when it came from an action on exactly these devices.
    func outcome(for serials: [String]) -> StatusMessage? {
        guard let statusMessage, let origin = statusMessage.origin, origin == Set(serials) else { return nil }
        return statusMessage
    }

    /// When an action starts: the last outcome no longer describes what's on screen.
    func clearStatus() {
        statusMessage = nil
    }

    /// Which product the selected connection talks to. Jamf Pro when nothing
    /// is selected, so a missing connection never changes what the interface
    /// offers.
    var mdmProduct: MDMProduct {
        selectedConnection?.product ?? .jamfPro
    }

    /// What the scope can report and do. Drives which columns, rows and
    /// actions exist at all: what a product cannot do is left out rather than
    /// shown disabled. With every connection in scope this is their union —
    /// a column some rows can fill is offered, and the rows whose product
    /// lacks the source stay empty.
    var mdmCapabilities: MDMCapabilities {
        if case .allConnections = mdmScope {
            let union = mdmConnectionsInScope.reduce(into: MDMCapabilities()) { $0.formUnion($1.capabilities) }
            return union.isEmpty ? MDMProduct.jamfPro.capabilities : union
        }
        return selectedConnection?.capabilities ?? MDMProduct.jamfPro.capabilities
    }

    /// What to call the MDM side in generic wording: the product when one
    /// connection is in scope, plainly "MDM" when they all are.
    var mdmScopeLabel: String {
        readsAllConnections ? "MDM" : mdmProduct.label
    }

    /// Column headers that name a product's own term in single scope and a
    /// neutral one across products.
    var enrollmentProfileColumnLabel: String {
        readsAllConnections ? "Enrollment Profile" : mdmProduct.enrollmentProfileLabel
    }

    var lastContactColumnLabel: String {
        readsAllConnections ? "Last Contact" : mdmProduct.lastContactLabel
    }

    var deviceNameColumnLabel: String {
        readsAllConnections ? "Device Name" : "\(mdmProduct.label) Device Name"
    }

    /// The connection a record came from. A record from a connection that
    /// has since been removed has none: it never falls back to the toolbar's
    /// connection, or an action on it would reach another server under the
    /// same record ID. Neither does a record from Apple's built-in management,
    /// or it would be offered another product's actions. Only without a
    /// record at all (or one that names no connection) is it the selected one.
    func connection(for info: ManagedDeviceInfo?) -> MDMConnection? {
        if info?.managedByApple == true { return nil }
        if let id = info?.connectionID {
            return mdmConnections.first { $0.id == id }
        }
        return selectedConnection
    }

    /// Whether the record names a connection that is no longer configured.
    func isFromRemovedConnection(_ info: ManagedDeviceInfo?) -> Bool {
        guard let info, !info.managedByApple, let id = info.connectionID else { return false }
        return !mdmConnections.contains { $0.id == id }
    }

    /// The refusal for an action on such a record: the same sentence everywhere.
    static let removedConnectionMessage = "The connection this record came from is no longer configured. Look the device up again."

    /// Why a connection has no client: its secret couldn’t be read, or none
    /// is saved. The same sentence everywhere.
    func noSavedSecretMessage(_ connection: MDMConnection?) -> String {
        guard let connection else { return "No MDM connection is selected or configured." }
        return secretReadFailures[connection.id] ?? "\(connection.displayName) has no saved secret."
    }

    /// The connection an action on this record acts through: the record's
    /// own, or a refusal when it has been removed.
    func actingConnection(for info: ManagedDeviceInfo) throws -> MDMConnection {
        guard let connection = connection(for: info) else {
            throw ActionError(message: isFromRemovedConnection(info)
                              ? Self.removedConnectionMessage
                              : "No MDM connection is selected or configured.")
        }
        // the record ID may be another device's on the server saved now
        if editedConnections.contains(connection.id) {
            throw ActionError(message: Self.editedConnectionMessage(connection.displayName))
        }
        return connection
    }

    /// The inspector's per-device MDM reads (compliance, declarations, local
    /// administrators, Jamf School details) address the record by its ID,
    /// which on a connection edited since the lookup may be another device's:
    /// refused until the row is looked up again.
    func refuseReadsAfterEdit(_ report: DeviceReport) throws {
        guard let info = report.mdm.value, !info.managedByApple, let connection = connection(for: info),
              editedConnections.contains(connection.id) else { return }
        throw ActionError(message: Self.editedConnectionReadMessage(connection.displayName))
    }

    /// An Apple organization edited in place since the lookup: Assign,
    /// Unassign, Release and migrations wait for a new lookup, as commands do.
    nonisolated static func editedOrganizationActionMessage(_ name: String) -> String {
        "“\(name)” has changed since the lookup. Look up again before acting on its devices."
    }

    /// The inspector's Apple reads (AppleCare, Activation Lock, history,
    /// Apple Device Management) after the device's organization was edited in
    /// place: refused until the row is looked up again, since the account
    /// saved now may be another one. Nil when they may run.
    func appleReadRefusal(for report: DeviceReport) -> String? {
        guard let info = report.abm.value, let org = readOrganization(of: info),
              editedConnections.contains(org.id) else { return nil }
        return Self.editedOrganizationReadMessage(org.displayName)
    }

    /// Whether an inspector read of this device is refused after an edit:
    /// what it loaded before the edit is dropped then.
    func readsRefusedAfterEdit(_ report: DeviceReport) -> Bool {
        if appleReadRefusal(for: report) != nil { return true }
        do { try refuseReadsAfterEdit(report) } catch { return true }
        return false
    }

    /// The organization a row's Apple reads go to: the one it was found in,
    /// or the one in scope for a row that names none.
    private func readOrganization(of info: ABMInfo) -> ABMConfig? {
        guard let id = info.orgID else { return referenceABMOrg }
        return abmOrgs.first { $0.id == id }
    }

    /// How often the organization was edited, taken before a read
    /// (`refuseAppleRead(of:since:)`).
    private func editCount(of info: ABMInfo) -> Int {
        readOrganization(of: info).flatMap { editCounts[$0.id] } ?? 0
    }

    /// Throws when the row's organization was edited since its lookup, or
    /// while the read ran: that answer is the old account's, also when a new
    /// lookup has started meanwhile.
    private func refuseAppleRead(of info: ABMInfo, since count: Int) throws {
        guard let org = readOrganization(of: info),
              editedConnections.contains(org.id) || editCounts[org.id, default: 0] != count else { return }
        throw ActionError(message: Self.editedOrganizationReadMessage(org.displayName))
    }

    nonisolated static func editedOrganizationReadMessage(_ name: String) -> String {
        "“\(name)” has changed since the lookup. Look up again to read its devices."
    }

    nonisolated static func editedConnectionReadMessage(_ name: String) -> String {
        "“\(name)” has changed since the lookup. Look up again to read its records."
    }

    /// A connection edited in place since the lookup (another server, other
    /// credentials): its rows' record IDs belong to the server they were
    /// read from, and on another one the same ID is another device.
    nonisolated static func editedConnectionMessage(_ name: String) -> String {
        "“\(name)” has changed since the lookup. Look up again before acting on its records."
    }

    /// What to call the place a record lives, for sentences and cells:
    /// the connection's name, or Apple's built-in management.
    func sourceName(for info: ManagedDeviceInfo?) -> String? {
        if info?.managedByApple == true { return "Apple Device Management" }
        return connection(for: info)?.displayName
    }

    func connection(for report: DeviceReport) -> MDMConnection? {
        connection(for: report.mdm.value)
    }

    /// The product and capabilities of one report's record. These, not the
    /// scope-wide ones, decide what the inspector offers for the record in
    /// front of it.
    func product(for report: DeviceReport) -> MDMProduct {
        connection(for: report)?.product ?? mdmProduct
    }

    func capabilities(for report: DeviceReport) -> MDMCapabilities {
        // Apple's built-in management has no MDM record to change: none of
        // the capability-gated rows, pickers or MDM commands apply to its
        // records. Its device commands go through Apple Business instead
        // (`AppleCommands`).
        if report.mdm.value?.managedByApple == true { return [] }
        // A record whose connection was removed offers nothing to act on.
        if isFromRemovedConnection(report.mdm.value) { return [] }
        return connection(for: report)?.capabilities ?? mdmCapabilities
    }

    /// The one connection an MDM action can act through for these reports, or
    /// nil when the selection gives no single answer — the MDM side of
    /// `appleActionOrg(for:)`. Actions follow the records, so a bulk action
    /// is valid exactly when every selected record is on one connection.
    func mdmActionConnection(for reports: [DeviceReport]) -> MDMConnection? {
        let ids = Set(reports.compactMap { $0.mdm.value?.connectionID })
        if ids.count == 1, let id = ids.first {
            // An identifier no configured connection matches — a record from
            // Apple's built-in management, or a connection since removed —
            // must not quietly act through the selected connection instead.
            return mdmConnections.first { $0.id == id }
        }
        return ids.isEmpty ? selectedConnection : nil
    }

    /// Why the MDM actions are unavailable for this selection, or nil.
    func mdmActionUnavailableReason(for reports: [DeviceReport]) -> String? {
        if let connection = mdmActionConnection(for: reports) {
            // rows read before the connection was edited in place: their
            // record IDs may be other devices on the server saved now
            let readThere = reports.contains { $0.mdm.value?.connectionID == connection.id }
            return readThere && editedConnections.contains(connection.id)
                ? Self.editedConnectionMessage(connection.displayName) : nil
        }
        if reports.contains(where: { isFromRemovedConnection($0.mdm.value) }) {
            return Self.removedConnectionMessage
        }
        let records = reports.compactMap(\.mdm.value)
        if records.isEmpty {
            return "None of the selected devices have an MDM record."
        }
        if records.allSatisfy(\.managedByApple) {
            return "These devices are in Apple’s built-in device management: there is no MDM record to change. Its commands go through Apple Business."
        }
        let names = Set(reports.compactMap { sourceName(for: $0.mdm.value) }).sorted()
        return "The selected records are on \(names.formatted(.list(type: .and))). "
            + "MDM actions work through one connection at a time, so narrow the selection to one of them."
    }

    /// Why the given command cannot be sent for these reports, or nil.
    func unavailabilityReason(for command: MDMCommand, reports: [DeviceReport]) -> String? {
        let connection = mdmActionConnection(for: reports) ?? selectedConnection
        guard connection?.product ?? mdmProduct == .jamfPro else { return nil }
        return command.unavailabilityReason(via: connection?.authMethod ?? .apiClient)
    }

    // MARK: Lookup

    static func parseSerials(_ text: String) -> [String] {
        var seen = Set<String>()
        return text
            .components(separatedBy: CharacterSet(charactersIn: " \n\r\t,;"))
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// How many devices are looked up at once.
    ///
    /// Each device costs several requests across both APIs, and Apple rate
    /// limits hard enough that the clients are cached to avoid re-signing in.
    /// A group or a pasted list can hold several hundred serials, so the work
    /// is fed through a fixed window rather than started all at once.
    static let maximumConcurrentLookups = 8

    func lookUp(serialsText: String) async {
        let serials = Self.parseSerials(serialsText)
        // One lookup (or refresh) at a time: a second would spend Apple
        // requests on rows the first replaces, and end the progress line early.
        guard !serials.isEmpty, !isBusy else { return }
        isLoading = true
        defer { isLoading = false }
        reports = serials.map { DeviceReport(serial: $0) }
        // every row is read again, from the connections as they are now
        editedConnections = []
        statusMessage = nil
        completedLookups = 0
        totalLookups = serials.count
        defer { totalLookups = 0 }

        // Remembered so the refresh after an action reads what this lookup
        // read, even when the toolbar's choice has changed since.
        lookupConnectionIDs = mdmConnectionsInScope.map(\.id)
        lookupOrgIDs = abmOrgsInScope.map(\.id)
        snapshotReads = []
        let context = await makeContext(serials: serials)
        // When the Apple side comes from an organization read earlier, the
        // status bar says when (`snapshotReadSummary`).
        snapshotReads = context.abmOrgs.compactMap { org in org.snapshot.map { (org.name, $0.capturedAt) } }
        let answerTimes = Self.appleAnswerTimes(context)
        let organizationReads = Self.organizationReads(context)
        typealias RowResult = (String, FetchState<ABMInfo>, FetchState<ManagedDeviceInfo>, [ManagedDeviceInfo], MDMVerdict?, [String])
        await withTaskGroup(of: RowResult.self) { group in
            var pending = serials.makeIterator()
            func addNext() {
                guard let serial = pending.next() else { return }
                group.addTask {
                    let abmState = await Self.fetchABM(context: context, serial: serial)
                    let mdmStates = Self.fetchMDMStates(context: context, serial: serial)
                    let resolved = Self.resolveRecords(serial: serial, abm: abmState, states: mdmStates, context: context)
                    return (serial, abmState, resolved.mdm, resolved.others, resolved.verdict, resolved.unread)
                }
            }
            for _ in 0..<Self.maximumConcurrentLookups { addNext() }
            for await (serial, abmState, mdmState, others, verdict, unread) in group {
                if let index = reports.firstIndex(where: { $0.serial == serial }) {
                    reports[index].abm = abmState
                    reports[index].appleAnswerTimes = Self.answerTimes(after: abmState, earlier: [:], read: answerTimes)
                    reports[index].appleReads = organizationReads
                    reports[index].mdm = mdmState
                    reports[index].otherRecords = others
                    reports[index].mdmVerdict = verdict
                    reports[index].unreadConnections = unread
                }
                completedLookups += 1
                addNext()
            }
        }
        reportFailedRows()
    }

    /// The rows Apple or the MDM couldn't read (a stopped read included).
    var failedSerials: [String] {
        reports.filter(\.readFailed).map(\.serial)
    }

    /// Says how many rows couldn't be read, so a long list doesn't hide them.
    private func reportFailedRows() {
        let failed = failedSerials.count
        guard failed > 0 else { return }
        report("\(failed == 1 ? "1 device" : "\(failed) devices") couldn’t be read.", failed: true)
    }

    /// Reads the rows that couldn't be read again, and only those: the
    /// others keep what was read, and Apple's per-minute limit isn't spent
    /// on them.
    ///
    /// Apple's side follows a lookup's rule for as many devices: fewer than
    /// `snapshotThreshold` are asked of Apple again once the organization's
    /// read is older than `snapshotReuseAge`; more may use the earlier read,
    /// and then the status bar says when it was made.
    func lookUpFailedAgain() async {
        let serials = failedSerials
        guard !serials.isEmpty, !isBusy else { return }
        isLoading = true
        statusMessage = nil
        completedLookups = 0
        totalLookups = serials.count
        await refreshRows(serials, countsProgress: true, reusesAnyRead: serials.count >= Self.snapshotThreshold)
        updateSnapshotReads()
        totalLookups = 0
        isLoading = false
        reportFailedRows()
    }

    /// The organization reads the rows now come from, the oldest of each.
    private func updateSnapshotReads() {
        var oldest: [UUID: OrganizationRead] = [:]
        for (org, read) in reports.flatMap(\.appleReads) where read.date < oldest[org]?.date ?? .distantFuture {
            oldest[org] = read
        }
        snapshotReads = oldest.values.sorted { $0.name < $1.name }.map { ($0.name, $0.date) }
    }

    /// The whole-organization reads a lookup or refresh takes rows from.
    private static func organizationReads(_ context: LookupContext) -> [UUID: OrganizationRead] {
        var reads: [UUID: OrganizationRead] = [:]
        for org in context.abmOrgs {
            if let snapshot = org.snapshot { reads[org.id] = OrganizationRead(name: org.name, date: snapshot.capturedAt) }
        }
        return reads
    }

    /// Reads the affected devices again, with Apple's serial number filter,
    /// whatever their number: reading an organization in full needs the
    /// lookup's consent, so a refresh never does.
    ///
    /// The devices' records are read again; the servers' lists are reused
    /// from the lookup, since no action changes them. The one exception is
    /// PreStage scope, which `prestageScopeChanged` re-reads.
    ///
    /// - Parameter reusesAnyRead: an organization's read is reused whatever
    ///   its age, as after an action; false reuses only a recent one.
    func refreshRows(_ serials: [String], prestageScopeChanged: Bool = false, countsProgress: Bool = false,
                     reusesAnyRead: Bool = true) async {
        // The organizations those devices were found in. A refresh after an
        // action need not search the others: nothing happened to them, and
        // each read spends that organization's per-minute limit.
        let refreshed = serials.compactMap { serial in reports.first { $0.serial == serial } }
        let affected = Set(refreshed.compactMap { $0.abm.value?.orgID })
        // A row without an organization (not found, or Apple's read failed)
        // is asked of every organization the lookup read: asked only of
        // another row's, it would come back "not in an Apple organization".
        let needsLookupOrgs = affected.isEmpty || refreshed.contains { $0.abm.value == nil }
        let lookupOrgs = lookupOrgIDs ?? abmOrgsInScope.map(\.id)
        let orgs = needsLookupOrgs
            ? abmOrgs.filter { lookupOrgs.contains($0.id) || affected.contains($0.id) }
            : abmOrgs.filter { affected.contains($0.id) }
        let connections = lookupConnectionIDs.map { ids in mdmConnections.filter { ids.contains($0.id) } }
        let context = await makeContext(
            serials: serials,
            orgs: orgs,
            connections: connections,
            refreshing: true,
            reusesAnyRead: reusesAnyRead,
            prestageScopeChanged: prestageScopeChanged
        )
        let organizationReads = Self.organizationReads(context)
        // The time of each organization's read this refresh reuses.
        let snapshotTimes = Dictionary(context.abmOrgs.compactMap { org in org.snapshot.map { (org.id, $0.capturedAt) } },
                                       uniquingKeysWith: { first, _ in first })
        let answerTimes = Self.appleAnswerTimes(context)
        for serial in serials {
            guard let row = reports.first(where: { $0.serial == serial }) else { continue }
            // A refresh reuses the organization's last read whatever its age,
            // instead of asking Apple again for every row (assignments are
            // read per device, against Apple's per-minute limit). A row read
            // from Apple after that read keeps its newer data.
            // The same goes for "not in this organization": an organization
            // whose read is older than the row's own answer from it isn't
            // asked for this row, so a device Apple no longer has (released
            // since) doesn't come back from the older read.
            let outdated = Self.outdatedOrganizations(for: row, snapshotTimes: snapshotTimes)
            let abmState: FetchState<ABMInfo>
            // an organization whose older read is passed over keeps what the
            // row already came from
            var appleReads = organizationReads.filter { !outdated.contains($0.key) }
                .merging(row.appleReads.filter { outdated.contains($0.key) }) { new, _ in new }
            if Self.keepsAppleData(row.abm, snapshotTimes: snapshotTimes) {
                abmState = row.abm
                appleReads = row.appleReads
            } else if outdated.isEmpty {
                abmState = await Self.fetchABM(context: context, serial: serial)
            } else {
                var current = context
                current.abmOrgs.removeAll { outdated.contains($0.id) }
                // every organization's read is older than the row: its answer stands
                abmState = current.abmOrgs.isEmpty ? row.abm : await Self.fetchABM(context: current, serial: serial)
            }
            let answered = Self.answerTimes(after: abmState, earlier: row.appleAnswerTimes,
                                            read: answerTimes.filter { !outdated.contains($0.key) })
            let states = Self.fetchMDMStates(context: context, serial: serial)
            let resolved = Self.resolveRecords(serial: serial, abm: abmState, states: states, context: context)
            // Looked up after the read: the table may have changed meanwhile
            // (emptied by Demo Mode), so an index from before it can be gone.
            guard let index = reports.firstIndex(where: { $0.serial == serial }) else { continue }
            reports[index].abm = abmState
            reports[index].appleAnswerTimes = answered
            reports[index].appleReads = appleReads
            reports[index].mdm = resolved.mdm
            reports[index].otherRecords = resolved.others
            reports[index].mdmVerdict = resolved.verdict
            reports[index].unreadConnections = resolved.unread
            if countsProgress { completedLookups += 1 }
        }
    }

    /// Whether a row's Apple data is newer than the organization's read a
    /// refresh would replace it with. Nothing is asked of Apple either way.
    nonisolated static func keepsAppleData(_ current: FetchState<ABMInfo>, snapshotTimes: [UUID: Date]) -> Bool {
        guard case .found(let info) = current, let org = info.orgID, let readAt = info.readAt,
              let snapshotTime = snapshotTimes[org] else { return false }
        return snapshotTime < readAt
    }

    /// The organizations whose read a refresh would reuse although the row
    /// holds a newer answer from them.
    nonisolated static func outdatedOrganizations(for row: DeviceReport, snapshotTimes: [UUID: Date]) -> Set<UUID> {
        Set(snapshotTimes.filter { org, captured in row.appleAnswerTimes[org].map { captured < $0 } ?? false }.keys)
    }

    /// When each organization of a lookup or refresh answers: the time of
    /// its read in hand, or of this lookup when it asks Apple itself. An
    /// organization that couldn't be read gives no answer.
    private static func appleAnswerTimes(_ context: LookupContext) -> [UUID: Date] {
        var times: [UUID: Date] = [:]
        for org in context.abmOrgs where !org.snapshotFailed && org.devicesFailure == nil {
            if let time = org.snapshot?.capturedAt ?? org.readAt { times[org.id] = time }
        }
        return times
    }

    /// A row's answer times after a read: the organizations just read
    /// replace their earlier time; a failed read changes nothing.
    nonisolated static func answerTimes(after state: FetchState<ABMInfo>, earlier: [UUID: Date], read: [UUID: Date]) -> [UUID: Date] {
        if case .failed = state { return earlier }
        return earlier.merging(read) { _, new in new }
    }

    // MARK: Import

    /// Extracts serial numbers from an imported text/CSV file: takes the first
    /// column of each line and keeps tokens that look like serial numbers.
    static func parseImportedList(_ text: String) -> [String] {
        parseImportedFile(text).serials
    }

    /// As `parseImportedList`, and how many lines with content gave no
    /// serial number. A first line without a digit is a header, not counted;
    /// a serial listed twice isn't either. Columns are separated by a comma,
    /// semicolon or tab, and a byte order mark (Excel's "CSV UTF-8") is
    /// ignored.
    static func parseImportedFile(_ text: String) -> (serials: [String], skippedLines: Int) {
        var seen = Set<String>()
        var serials: [String] = []
        var skipped = 0
        var isFirstLine = true
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for rawLine in body.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            guard !line.isEmpty else { continue }
            defer { isFirstLine = false }
            // whichever comes first in the line: a later column can hold another one
            let separator: Character? = line.first { "\t,;".contains($0) }
            let field = separator.map { String(line.split(separator: $0, omittingEmptySubsequences: false).first ?? "") } ?? line
            let token = field.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")).uppercased()
            guard token.count >= 6, token.count <= 20,
                  token.allSatisfy({ $0.isLetter || $0.isNumber }),
                  token.contains(where: \.isNumber) else {
                if !(isFirstLine && !token.contains(where: \.isNumber)) { skipped += 1 }
                continue
            }
            guard seen.insert(token).inserted else { continue }
            serials.append(token)
        }
        return (serials, skipped)
    }

    // MARK: Actions

    struct ActionError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Activity log phrasing

    /// "1 device" or "3 devices", so log summaries read as sentences.
    nonisolated static func deviceCount(_ count: Int) -> String {
        "\(count) device\(count == 1 ? "" : "s")"
    }

    nonisolated static func deviceCount(_ serials: [String]) -> String { deviceCount(serials.count) }

    /// "1 record" or "3 records", for what a removal did.
    nonisolated static func recordCount(_ count: Int) -> String {
        "\(count) record\(count == 1 ? "" : "s")"
    }

    /// Summarizes an action that reports per-device failures rather than
    /// throwing on the first one, so a partial result is not logged as either
    /// a clean success or a total failure.
    static func partialSummary(
        _ verb: String,
        noun: String,
        of total: Int,
        failed: Int,
        from source: String?
    ) -> String {
        let suffix = source.map { " from \($0)" } ?? ""
        guard failed > 0 else {
            return "\(verb) \(total) \(noun)\(total == 1 ? "" : "s")\(suffix)"
        }
        return "\(verb) \(total - failed) of \(total) \(noun)\(total == 1 ? "" : "s")\(suffix)"
    }

    /// Which Apple service to word things for. The interface shows
    /// `appleScopeLabel`, which stays neutral when the organizations in scope
    /// are of both kinds; this is for action wording, where one organization
    /// is always resolved first.
    var abmKind: AppleOrgKind { referenceABMOrg?.kind ?? .business }

    /// What to call the Apple side in a column header or a sentence: the one
    /// service when every organization in scope is the same kind, and plainly
    /// "Apple" when they are not.
    var appleScopeLabel: String {
        let kinds = Set(abmOrgsInScope.map(\.kind))
        guard kinds.count == 1, let kind = kinds.first else {
            return abmOrgsInScope.isEmpty ? abmKind.label : "Apple"
        }
        return kind.label
    }

    /// The one Apple organization an action can be carried out in, or nil
    /// when the selection gives no single answer.
    ///
    /// Every Apple action names a device management service, and a service ID
    /// means nothing outside the organization that issued it — so an action
    /// spanning two organizations has no valid request to make. A single
    /// device always resolves, which is why the inspector keeps working with
    /// every organization in scope and only bulk actions are restricted.
    func appleActionOrg(for reports: [DeviceReport]) -> ABMConfig? {
        let ids = Set(reports.compactMap { $0.abm.value?.orgID })
        if ids.count == 1, let id = ids.first {
            return abmOrgs.first { $0.id == id }
        }
        // Nothing looked up yet, or nothing in an organization: fall back to
        // the one in scope, which is the single-organization case.
        return ids.isEmpty ? selectedABMOrg : nil
    }

    /// Why the Apple actions are unavailable for this selection, or nil.
    func appleActionUnavailableReason(for reports: [DeviceReport]) -> String? {
        if let org = appleActionOrg(for: reports) {
            // the rows may be another organization's than the one now saved
            return editedConnections.contains(org.id) ? Self.editedOrganizationActionMessage(org.displayName) : nil
        }
        let names = Set(reports.compactMap { $0.abm.value?.orgName }).sorted()
        switch names.count {
        case 0:
            // Reachable with every organization in scope and a selection of
            // devices none of them holds.
            return "None of the selected devices are in an Apple organization."
        case 1:
            // One organization resolved by name but no longer configured,
            // which is a different problem from spanning two.
            return "\(names[0]) is no longer configured, so its devices can’t be acted on."
        default:
            return "The selected devices are in \(names.formatted(.list(type: .and))). "
                + "Apple actions work in one organization at a time, so narrow the selection to one of them."
        }
    }

    /// Why devices cannot be released from this organization, or nil.
    func releaseUnavailabilityReason(for reports: [DeviceReport]) -> String? {
        if let reason = appleActionUnavailableReason(for: reports) { return reason }
        let kind = appleActionOrg(for: reports)?.kind ?? abmKind
        guard !kind.supportsRelease else { return nil }
        return "\(kind.label) provides no way to release devices from the organization."
    }

    /// Resolves the organization an action will run in, or throws the reason
    /// it cannot. Every Apple action starts here.
    private func actingOrg(for reports: [DeviceReport]) throws -> (config: ABMConfig, client: ABMClient) {
        if let reason = appleActionUnavailableReason(for: reports) { throw ActionError(message: reason) }
        guard let org = appleActionOrg(for: reports) else {
            throw ActionError(message: "\(abmKind.label) isn’t configured.")
        }
        guard let client = makeABMClient(for: org) else {
            throw ActionError(message: "\(org.displayName) isn’t configured.")
        }
        return (org, client)
    }

    /// Permanently releases the devices from the organization.
    func releaseFromABM(reports: [DeviceReport], approval: MDMCommand.Confirmation.Approval?) async throws {
        if let reason = releaseUnavailabilityReason(for: reports) { throw ActionError(message: reason) }
        let (org, abm) = try actingOrg(for: reports)
        let serials = reports.filter { $0.abm.value.map { !$0.isReleased } ?? false }.map(\.serial)
        guard !serials.isEmpty else { throw ActionError(message: "None of the selected devices are in \(org.displayName).") }
        try await recordingActivity(
            org,
            "Released \(Self.deviceCount(serials)) from \(org.displayName)",
            serials: serials,
            refreshing: serials
        ) {
            try await watch([try await abm.submitActivity(.release, serials: serials, approval: approval)], with: abm, sent: serials.count)
        }
    }

    /// Assigns the devices to an MDM server, or unassigns them when `serverID` is nil.
    func setMDMServer(reports: [DeviceReport], to serverID: String?,
                      approval: MDMCommand.Confirmation.Approval?) async throws {
        let (org, abm) = try actingOrg(for: reports)
        let inOrg = reports.filter { $0.abm.value.map { !$0.isReleased } ?? false }
        guard !inOrg.isEmpty else { throw ActionError(message: "None of the selected devices are in \(org.displayName).") }

        // Unassigning requires naming the current server, so batch per server.
        // Devices with no current assignment have nothing to unassign, and if
        // that leaves nothing at all there is no action to take or to log.
        var unassignByServer: [String: [String]] = [:]
        if serverID == nil {
            for report in inOrg {
                if let current = report.abm.value?.mdmServerID {
                    unassignByServer[current, default: []].append(report.serial)
                }
            }
            guard !unassignByServer.isEmpty else { return }
        }

        let serials = serverID == nil ? unassignByServer.values.flatMap { $0 } : inOrg.map(\.serial)
        let serverName = serverID.flatMap { id in allMDMServers.first { $0.id == id }?.name } ?? serverID
        let summary = serverName.map { "Assigned \(Self.deviceCount(serials)) to \($0)" }
            ?? "Unassigned \(Self.deviceCount(serials)) from \(serials.count == 1 ? "its" : "their") device management service"

        try await recordingActivity(org, summary, serials: serials, refreshing: inOrg.map(\.serial)) {
            var activityIDs: [String?] = []
            var sent = 0
            var notSubmitted: (any Error)?
            if let serverID {
                activityIDs.append(try await abm.submitActivity(.assign, serials: serials, mdmServerID: serverID,
                                                                approval: approval))
                sent = serials.count
            } else {
                // One activity per current server. When one can't be
                // submitted the rest aren't tried (a write is never pushed
                // through a server error), and those already sent are still
                // followed and reported.
                for (server, batch) in unassignByServer.sorted(by: { $0.key < $1.key }) {
                    do {
                        // one confirmation for every server's batch: JTKit takes each device once
                        activityIDs.append(try await abm.submitActivity(.unassign, serials: batch, mdmServerID: server,
                                                                        approval: approval))
                        sent += batch.count
                    } catch {
                        guard !activityIDs.isEmpty else { throw error }
                        notSubmitted = error
                        break
                    }
                }
            }
            // Apple applies activities asynchronously; watch them so the
            // refresh reads the new assignment, and the log says what Apple
            // made of each.
            let outcomes = try await watch(activityIDs, with: abm, sent: sent)
            if let notSubmitted {
                throw PartialSubmission(outcomes: outcomes, sent: sent, total: serials.count, error: notSubmitted)
            }
            return outcomes
        }
    }

    /// Assigns the devices to an MDM server and schedules a migration due by
    /// `deadline`. Unlike a plain assignment they stay enrolled in their
    /// current service until they migrate, so nothing is erased.
    func scheduleMigration(reports: [DeviceReport], to serverID: String, deadline: Date,
                           approval: MDMCommand.Confirmation.Approval?) async throws {
        try await submitMigrationActivity(
            .assignWithMigrationDeadline,
            // A released device has left the organization: nothing to migrate,
            // as Assign and Unassign skip it too.
            reports: appleTargets(.scheduleMigration(server: serverID, deadline: deadline), reports: reports),
            mdmServerID: serverID,
            deadline: deadline,
            emptyMessage: "None of the selected devices can be migrated.",
            approval: approval
        )
    }

    /// Moves the deadline of a migration already under way.
    func updateMigrationDeadline(reports: [DeviceReport], deadline: Date,
                                 approval: MDMCommand.Confirmation.Approval?) async throws {
        try await submitMigrationActivity(
            .updateMigrationDeadline,
            reports: reports.filter { $0.abm.value?.device.hasActiveMigration == true },
            deadline: deadline,
            emptyMessage: "None of the selected devices have a migration in progress.",
            approval: approval
        )
    }

    func cancelMigration(reports: [DeviceReport], approval: MDMCommand.Confirmation.Approval?) async throws {
        try await submitMigrationActivity(
            .cancelMigration,
            reports: reports.filter { $0.abm.value?.device.hasActiveMigration == true },
            emptyMessage: "None of the selected devices have a migration in progress.",
            approval: approval
        )
    }

    private func submitMigrationActivity(
        _ type: ABMClient.ActivityType,
        reports: [DeviceReport],
        mdmServerID: String? = nil,
        deadline: Date? = nil,
        emptyMessage: String,
        approval: MDMCommand.Confirmation.Approval?
    ) async throws {
        let (org, abm) = try actingOrg(for: reports)
        let serials = reports.map(\.serial)
        guard !serials.isEmpty else { throw ActionError(message: emptyMessage) }

        var summary: String
        switch type {
        case .assignWithMigrationDeadline:
            let name = mdmServerID.flatMap { id in allMDMServers.first { $0.id == id }?.name } ?? "another service"
            summary = "Scheduled migration of \(Self.deviceCount(serials)) to \(name)"
        case .updateMigrationDeadline:
            summary = "Moved the migration deadline for \(Self.deviceCount(serials))"
        case .cancelMigration:
            summary = "Canceled the migration of \(Self.deviceCount(serials))"
        default:
            summary = "\(type.rawValue) for \(Self.deviceCount(serials))"
        }
        if let deadline {
            summary += ", due \(deadline.formatted(date: .abbreviated, time: .shortened))"
        }

        try await recordingActivity(org, summary, serials: serials, refreshing: serials) {
            let activityID = try await abm.submitActivity(
                type,
                serials: serials,
                mdmServerID: mdmServerID,
                migrationDeadline: deadline,
                approval: approval
            )
            // Apple applies activities asynchronously, so watch it before re-reading.
            return try await watch([activityID], with: abm, sent: serials.count)
        }
    }

    // MARK: Recovery secrets

    /// A computer's FileVault personal recovery key. Fetched only on explicit
    /// request: recovery secrets are never read during a lookup, and are not
    /// stored on the report.
    func fileVaultRecoveryKey(for report: DeviceReport) async throws -> JamfFileVaultKey {
        let id = try computerID(for: report, action: "FileVault recovery keys")
        try checkSecretRead("FileVault recovery key", for: report)
        guard let jamf = makeJamfClient(for: report) else { throw ActionError(message: noSavedSecretMessage(connection(for: report))) }
        // The activity log records that a key was read, never the key itself.
        // Jamf Pro keeps its own audit entry for this; ours makes it visible
        // without having to go and look.
        return try await recording(.jamfPro, JamfPro.Secret.fileVaultRecoveryKey.actionSummary(serial: report.serial),
                                   serials: [report.serial], connectionName: connection(for: report)?.displayName) {
            guard let key = try await jamf.fileVaultRecoveryKey(computerID: id) else {
                throw ActionError(message: "Jamf Pro holds no FileVault recovery key for \(report.serial).")
            }
            return key
        }
    }

    /// A computer's Recovery Lock password. Fetched on request only,
    /// on the same terms as the FileVault key.
    func recoveryLockPassword(for report: DeviceReport) async throws -> String {
        let id = try computerID(for: report, action: "Recovery Lock passwords")
        try checkSecretRead("Recovery Lock password", for: report)
        guard let jamf = makeJamfClient(for: report) else { throw ActionError(message: noSavedSecretMessage(connection(for: report))) }
        return try await recording(.jamfPro, JamfPro.Secret.recoveryLockPassword.actionSummary(serial: report.serial),
                                   serials: [report.serial], connectionName: connection(for: report)?.displayName) {
            guard let password = try await jamf.recoveryLockPassword(computerID: id) else {
                throw ActionError(message: "Jamf Pro holds no Recovery Lock password for \(report.serial).")
            }
            return password
        }
    }

    /// The PIN a Mac was locked with. Fetched on request, like the other
    /// recovery secrets.
    func deviceLockPIN(for report: DeviceReport) async throws -> String {
        let id = try computerID(for: report, action: "Device lock PINs")
        try checkSecretRead("Device lock PIN", for: report)
        guard let jamf = makeJamfClient(for: report) else { throw ActionError(message: noSavedSecretMessage(connection(for: report))) }
        return try await recording(.jamfPro, JamfPro.Secret.deviceLockPIN.actionSummary(serial: report.serial),
                                   serials: [report.serial], connectionName: connection(for: report)?.displayName) {
            guard let pin = try await jamf.deviceLockPIN(computerID: id) else {
                throw ActionError(message: "Jamf Pro holds no device lock PIN for \(report.serial). One exists only after the Mac has been locked through Jamf Pro.")
            }
            return pin
        }
    }

    // MARK: Organization snapshot

    /// Reads several organizations at once, returning the snapshots that
    /// succeeded.
    ///
    /// Apple's quota is per organization, so parallel reads do not contend
    /// and the wall-clock cost is the slowest organization rather than the
    /// sum. The progress text counts organizations rather than devices:
    /// several device counts arriving at once would be unreadable, and it is
    /// the number of organizations that explains the wait.
    private func readSnapshots(_ pairs: [(org: ABMConfig, client: ABMClient)]) async -> [UUID: ABMSnapshot] {
        guard !pairs.isEmpty else { return [:] }
        // One organization keeps its per-device progress, which is the
        // single-organization experience unchanged.
        if pairs.count == 1 {
            return await organizationSnapshot(for: pairs[0].org).map { [pairs[0].org.id: $0] } ?? [:]
        }
        isBuildingSnapshot = true
        snapshotStatus = "Reading \(pairs.count) organizations…"
        defer { isBuildingSnapshot = false; snapshotStatus = nil }

        var results: [UUID: ABMSnapshot] = [:]
        var done = 0
        await withTaskGroup(of: (ABMConfig, Result<ABMSnapshot, any Error>).self) { group in
            for pair in pairs {
                group.addTask {
                    // One return at the end (swiftlang/swift#93208).
                    let result: Result<ABMSnapshot, any Error>
                    do { result = .success(try await pair.client.organizationSnapshot()) }
                    catch { result = .failure(error) }
                    return (pair.org, result)
                }
            }
            for await (org, result) in group {
                done += 1
                snapshotStatus = "Read \(done) of \(pairs.count) organizations…"
                switch result {
                case .success(let snapshot):
                    abmSnapshots[org.id] = snapshot
                    results[org.id] = snapshot
                    recordAction(
                        org.kind.activityService,
                        "Read the organization: \(Self.deviceCount(snapshot.devices.count))",
                        serials: [],
                        orgName: org.displayName
                    )
                case .failure(let error):
                    recordAction(
                        org.kind.activityService,
                        "Couldn’t read the organization — \(describe(error))",
                        serials: [],
                        outcome: .failed,
                        orgName: org.displayName
                    )
                }
            }
        }
        return results
    }

    /// Reads one organization, or returns the snapshot already held for it.
    ///
    /// The progress text names the organization when several are being read,
    /// so a minute of "Reading devices…" says which one it is waiting on.
    @discardableResult
    func organizationSnapshot(for org: ABMConfig, forceRefresh: Bool = false) async -> ABMSnapshot? {
        guard let abm = makeABMClient(for: org) else { return nil }
        if !forceRefresh, let cached = abmSnapshots[org.id] { return cached }
        isBuildingSnapshot = true
        snapshotStatus = nil
        defer { isBuildingSnapshot = false; snapshotStatus = nil }
        let prefix = readsAllABMOrgs ? "\(org.displayName): " : ""
        do {
            let snapshot = try await abm.organizationSnapshot { progress in
                Task { @MainActor in self.snapshotStatus = prefix + progress.description }
            }
            abmSnapshots[org.id] = snapshot
            recordAction(
                org.kind.activityService,
                "Read the organization: \(Self.deviceCount(snapshot.devices.count))",
                serials: [],
                orgName: org.displayName
            )
            return snapshot
        } catch {
            recordAction(
                org.kind.activityService,
                "Couldn’t read the organization — \(describe(error))",
                serials: [],
                outcome: .failed,
                orgName: org.displayName
            )
            return nil
        }
    }

    /// Compliance for one device, or nil when the connection has no source
    /// for it, the integration is off, or the device is out of its scope.
    ///
    /// Read on selection rather than during a lookup: Jamf Pro serves it one
    /// device at a time, so a bulk lookup would cost a request per device for
    /// a value most rows never show. Intune reports compliance in its tenant
    /// read instead, which is why that one arrives with the lookup.
    ///
    /// - Throws: a failed read, so the inspector says so; a missing privilege
    ///   (403) isn't one: the row is left out, as without the integration.
    func deviceCompliance(for report: DeviceReport) async throws -> JamfDeviceCompliance? {
        try refuseReadsAfterEdit(report)
        guard capabilities(for: report).contains(.complianceOnDemand),
              let info = report.mdm.value,
              let server = connection(for: report),
              let jamf = makeJamfClient(for: report) else { return nil }
        // The instance-wide toggle first, so a fleet with the integration off
        // never pays a request per device. A toggle that cannot be read is
        // left undetermined and the per-device call decides.
        if deviceComplianceEnabled[server.id] == false { return nil }
        if deviceComplianceEnabled[server.id] == nil,
           let enabled = try? await jamf.deviceComplianceEnabled() {
            deviceComplianceEnabled[server.id] = enabled
            if !enabled { return nil }
        }
        let compliance: JamfDeviceCompliance?
        do {
            compliance = try await jamf.deviceCompliance(kind: info.kind, deviceID: info.recordID)
        } catch where Self.isRefused(error) {
            compliance = nil
        }
        return compliance
    }

    /// A 403 from Jamf Pro: the connection lacks the privilege, which for an
    /// optional row means "not shown" rather than a failure.
    nonisolated static func isRefused(_ error: any Error) -> Bool {
        (error as? JamfPlatform.APIError)?.status == 403
    }

    /// Which ADE token synced a serial, for filtering the PreStage pickers.
    /// Nil until the map has been read, which leaves the pickers offering
    /// every PreStage.
    func adeInstance(for report: DeviceReport) -> String? {
        guard let id = connection(for: report)?.id else { return nil }
        return adeInstances[id]?[report.serial.uppercased()]
    }

    /// Reads which ADE token synced each device in the instance.
    ///
    /// Deliberately not part of a lookup. The map covers every device the
    /// instance has ever synced through a token, so it costs the same for one
    /// device as for four hundred, and Jamf serves it 500 devices at a time —
    /// a large token takes the best part of a minute. Only the PreStage
    /// pickers read it, and both fall back to the full list without it, so it
    /// is read when a device is selected and then kept for the session.
    func loadADEInstances(for server: MDMConnection) async {
        guard server.capabilities.contains(.prestageScope),
              adeInstances[server.id] == nil else { return }
        if let inFlight = adeInstanceReads[server.id] {
            _ = await inFlight.value
            return
        }
        guard let jamf = makeJamfClient(for: server) else { return }
        let read = Task { try? await jamf.adeInstanceBySerial() }
        adeInstanceReads[server.id] = read
        // An empty map is kept: an instance may simply have no ADE devices,
        // and re-walking every token to learn that again would be the slow
        // path for nothing. A failed read is not kept, so it can be retried.
        if let map = await read.value {
            adeInstances[server.id] = map
        }
        adeInstanceReads[server.id] = nil
    }

    /// Reads every organization in scope again, for the order picker's
    /// refresh: an order added since the last read appears in none of the
    /// snapshots until they are rebuilt.
    func refreshOrganizationsInScope() async {
        for org in abmOrgsInScope { abmSnapshots[org.id] = nil }
        let pairs = abmOrgsInScope.compactMap { org in
            makeABMClient(for: org).map { (org: org, client: $0) }
        }
        _ = await readSnapshots(pairs)
    }

    /// Snapshots for every organization in scope, reading whichever are
    /// missing together rather than one after another.
    ///
    /// The order picker needs all of them before it can show anything, so
    /// reading them in sequence would cost their sum — the same trap the
    /// lookup path avoids.
    private func snapshotsInScope() async -> [ABMSnapshot] {
        let pairs = abmOrgsInScope
            .filter { cachedSnapshot(for: $0) == nil }
            .compactMap { org in makeABMClient(for: org).map { (org: org, client: $0) } }
        _ = await readSnapshots(pairs)
        return abmOrgsInScope.compactMap { abmSnapshots[$0.id] }
    }

    /// Order numbers across every organization in scope, most devices first.
    ///
    /// An order belongs to the organization that bought under it, so the same
    /// number appearing in two organizations would be two different orders —
    /// possible in principle, and the counts are summed rather than one
    /// hiding the other.
    func abmOrders() async -> [(number: String, count: Int)] {
        var counts: [String: Int] = [:]
        for snapshot in await snapshotsInScope() {
            for order in snapshot.orders { counts[order.number, default: 0] += order.count }
        }
        return counts
            .map { (number: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.number) > ($1.count, $0.number) }
    }

    /// The organizations in scope whose read failed (no snapshot after a
    /// read), by name: their orders are missing from `abmOrders()`.
    var unreadOrganizationsInScope: [String] {
        abmOrgsInScope.filter { abmSnapshots[$0.id] == nil }.map(\.displayName)
    }

    /// Every serial on that order across the organizations in scope.
    func serials(inOrder order: String) async -> [String] {
        var serials: [String] = []
        for snapshot in await snapshotsInScope() {
            serials += snapshot.serials(inOrder: order)
        }
        return serials.sorted()
    }

    /// The snapshot already held for this organization, without
    /// reading one.
    private func cachedSnapshot(for org: ABMConfig) -> ABMSnapshot? {
        abmSnapshots[org.id]
    }

    /// The organizations in scope not read yet this session: what the order
    /// picker asks before reading.
    var organizationsAwaitingRead: [ABMConfig] {
        abmOrgsInScope.filter { cachedSnapshot(for: $0) == nil && makeABMClient(for: $0) != nil }
    }

    /// Whether a lookup of this size has to read an organization first, which
    /// is what makes a lookup take a minute. True while any organization in
    /// scope still needs reading; false once every snapshot is in hand, since
    /// they are reused.
    func needsOrganizationRead(forDeviceCount count: Int) -> Bool {
        guard isABMConfigured else { return false }
        guard count >= Self.snapshotThreshold else { return false }
        return abmOrgsInScope.contains { cachedSnapshot(for: $0) == nil }
    }

    /// Discards one organization's snapshot, after a change to it, so the
    /// next bulk lookup does not report the state from before the change.
    ///
    /// Scoped deliberately: an action runs in a single organization, and
    /// dropping every snapshot would make the refresh that follows re-read
    /// organizations nothing had happened to — a minute of quota each.
    private func invalidateSnapshot(for org: ABMConfig) {
        abmSnapshots[org.id] = nil
    }

    // MARK: Groups

    /// Every computer and mobile device group on the selected server, both
    /// smart and static, sorted for display.
    /// Jamf School keeps one list of device groups rather than splitting them
    /// by device kind, so its groups come back in a single request.
    func jamfGroups() async throws -> [JamfGroup] {
        if let school = makeJamfSchoolClient() {
            return try await school.groups().sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        guard let jamf = makeJamfClient() else {
            throw ActionError(message: "No \(mdmProduct.label) server is selected or configured.")
        }
        var all: [JamfGroup] = []
        for kind in JamfGroupKind.allCases {
            all += try await jamf.groups(kind: kind)
        }
        return all.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// The serial numbers in a group.
    func serials(in group: JamfGroup) async throws -> [String] {
        if let school = makeJamfSchoolClient() {
            var seen = Set<String>()
            return try await school.devices(inGroup: group.id)
                .map { $0.serialNumber.trimmingCharacters(in: .whitespaces).uppercased() }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        guard let jamf = makeJamfClient() else {
            throw ActionError(message: "No \(mdmProduct.label) server is selected or configured.")
        }
        return try await jamf.groupSerials(group)
    }

    // MARK: Per-device detail

    // Fetched when a device is selected rather than during a lookup: each
    // costs a request per device, and a lookup of several hundred serials
    // should not pay for detail that only the inspector shows.

    /// AppleCare coverage for one device. Apple has no bulk endpoint for it,
    /// so a lookup that read the organization in bulk leaves it out and the
    /// inspector fetches it for whichever device is selected.
    /// - Throws: when Apple can't be read; the inspector shows it rather
    ///   than "No coverage found".
    func appleCareCoverage(for report: DeviceReport) async throws -> [AppleCareCoverage]? {
        guard let info = report.abm.value else { return nil }
        let edits = editCount(of: info)
        try refuseAppleRead(of: info, since: edits)
        guard !info.coverageLoaded, !info.isReleased, let abm = clientForOrg(of: info) else { return nil }
        return try await unlessEdited(info, since: edits) { try await abm.appleCareCoverage(serial: report.serial) }
    }

    /// Whether the device is Activation Locked, and by whom.
    ///
    /// Read for the selected device only: Apple serves it one device at a
    /// time, the same as AppleCare coverage. It comes from the Apple
    /// organization deliberately — the organization knows the live state and
    /// distinguishes an MDM lock from a user's, which no MDM inventory does.
    ///
    /// Nil when the organization won't say (Apple's documented server error
    /// for an internal lock state); throws when Apple can't be read.
    func activationLock(for report: DeviceReport) async throws -> ABMActivationLock? {
        guard let info = report.abm.value else { return nil }
        let edits = editCount(of: info)
        try refuseAppleRead(of: info, since: edits)
        guard !info.isReleased, let abm = clientForOrg(of: info) else { return nil }
        let lock = try await unlessEdited(info, since: edits) { try await abm.activationLock(serial: report.serial) }
        // kept a few minutes for a Wipe confirmation (`recentActivationLock`)
        activationLockReads[Self.activationLockKey(report)] = (lock, Date())
        return lock
    }

    /// Whether the device's organization serves audit events: Apple Business
    /// does, Apple School Manager's API has no audit endpoint at all, so the
    /// history is absent there rather than empty.
    func supportsDeviceHistory(for report: DeviceReport) -> Bool {
        guard let id = report.abm.value?.orgID else { return false }
        return abmOrgs.first { $0.id == id }?.kind == .business
    }

    /// One page of the device's history, newest first. Nil when the
    /// organization has no audit endpoint or will not answer. Fetched when
    /// the inspector's History disclosure opens, never during a lookup: it
    /// costs one request against the same per-minute budget the coverage and
    /// Activation Lock reads already draw on.
    func deviceHistory(for report: DeviceReport, cursor: String? = nil) async throws -> ABMAuditPage? {
        guard let info = report.abm.value else { return nil }
        let edits = editCount(of: info)
        try refuseAppleRead(of: info, since: edits)
        guard supportsDeviceHistory(for: report), let abm = clientForOrg(of: info) else { return nil }
        // From the day the device joined the organization; a device whose
        // added date is unknown still gets a year of history.
        let start = info.device.addedToOrgDateTime.flatMap(DateFormatting.parseISO)
            ?? Date().addingTimeInterval(-365 * 24 * 3600)
        return try await unlessEdited(info, since: edits) {
            try await abm.auditEvents(serial: report.serial, start: start, end: Date(), cursor: cursor)
        }
    }

    /// The management state of a device under Apple's built-in management,
    /// read on selection — the per-device detail is where check-in, FileVault
    /// and the lock, Lost Mode and erase statuses live.
    ///
    /// One read per device at a time: a second caller while one runs waits
    /// for that read instead of sending its own. Apple's server error (2.13.1:
    /// it answers so while a Mac is locked or being erased) makes the state
    /// unknown and reads `appleDetailUnavailableMessage(for:)`.
    func appleManagementDetail(for report: DeviceReport) async throws -> ABMManagedDeviceDetail? {
        guard let info = report.mdm.value, info.managedByApple,
              let abmInfo = report.abm.value else { return nil }
        let edits = editCount(of: abmInfo)
        try refuseAppleRead(of: abmInfo, since: edits)
        guard let abm = clientForOrg(of: abmInfo) else { return nil }
        let key = info.key
        let read: Task<ABMManagedDeviceDetail?, any Error>
        if let running = appleDetailReads[key] {
            read = running
        } else {
            let recordID = info.recordID
            read = Task { try await abm.appleManagedDeviceDetails(id: recordID) }
            appleDetailReads[key] = read
        }
        let detail: ABMManagedDeviceDetail?
        do {
            detail = try await read.value
        } catch is ABM.ManagedDetailsUnavailable {
            if appleDetailReads[key] == read { appleDetailReads[key] = nil }
            try refuseAppleRead(of: abmInfo, since: edits)
            appleManagedStates[key] = nil
            appleDetailsMissing.remove(key)
            appleDetailsUnavailable.insert(key)
            throw AppleDetailUnavailable(message: Self.appleDetailUnavailableMessage(for: info.kind))
        } catch {
            if appleDetailReads[key] == read { appleDetailReads[key] = nil }
            try refuseAppleRead(of: abmInfo, since: edits)
            throw error
        }
        if appleDetailReads[key] == read { appleDetailReads[key] = nil }
        try refuseAppleRead(of: abmInfo, since: edits)
        appleManagedStates[key] = detail
        appleDetailsUnavailable.remove(key)
        if let detail, let orgID = info.connectionID { settleAppleLock(detail, orgID: orgID, serial: report.serial) }
        if detail == nil { appleDetailsMissing.insert(key) } else { appleDetailsMissing.remove(key) }
        return detail
    }

    /// The inspector's text when Apple answers a server error for a built-in
    /// managed device's details.
    nonisolated static func appleDetailUnavailableMessage(for kind: DeviceKind) -> String {
        switch kind {
        case .computer:
            "Apple Business can’t report this Mac’s state right now. It does this while a Mac is locked or being erased, and until its next check-in after an unlock."
        case .mobileDevice:
            "Apple Business can’t report this device’s state right now."
        }
    }

    /// Apple answered a server error for a built-in managed device's details.
    struct AppleDetailUnavailable: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Runs an Apple read, and refuses its answer or its error when the
    /// organization was edited meanwhile.
    private func unlessEdited<Value>(_ info: ABMInfo, since count: Int, _ read: () async throws -> Value) async throws -> Value {
        let value: Value
        do {
            value = try await read()
        } catch {
            try refuseAppleRead(of: info, since: count)
            throw error
        }
        try refuseAppleRead(of: info, since: count)
        return value
    }

    /// The client for the organization a device was found in, falling back to
    /// the one in scope for a record from before organizations were recorded.
    private func clientForOrg(of info: ABMInfo) -> ABMClient? {
        // Only a row without an organization falls back to the toolbar's: a
        // device whose organization was removed since isn't asked of another.
        guard let id = info.orgID else { return makeABMClient() }
        guard let org = abmOrgs.first(where: { $0.id == id }) else { return nil }
        return makeABMClient(for: org)
    }

    /// Passcode state for one device on Jamf School.
    ///
    /// Its list endpoint omits `hasPasscode` entirely; only the per-device
    /// record carries it. So this is read for whichever device is selected,
    /// rather than making every lookup pay a request per device for a value
    /// the table does not show.
    /// - Throws: a failed read, so the Passcode row says so instead of loading forever.
    func jamfSchoolDetails(for report: DeviceReport) async throws -> JamfSchoolDeviceDetails? {
        try refuseReadsAfterEdit(report)
        guard let info = report.mdm.value, let school = makeJamfSchoolClient(for: report),
              let udid = info.udid, !udid.isEmpty else { return nil }
        return try await school.deviceDetails(udid: udid)
    }

    /// What the device last reported about itself declaratively: its software
    /// update state and the declarations it has processed. One request serves
    /// both. Nil when it has reported nothing.
    ///
    /// - Throws: a failed status read, so "Not reported" is never shown for it.
    func ddmStatus(for report: DeviceReport) async throws -> JamfDDMStatus? {
        try refuseReadsAfterEdit(report)
        guard let info = report.mdm.value, let jamf = makeJamfClient(for: report),
              let managementID = info.managementID, !managementID.isEmpty else { return nil }
        guard let status = try await jamf.ddmStatus(managementID: managementID, kind: info.kind) else { return nil }
        // The status report is still the only source for the software update
        // half, so it is always read. On a gateway connection the platform
        // will also report the declarations as typed JSON, which is worth
        // preferring over parsing them out of a flattened status item — but
        // only if it answers, since losing the row would be worse than a
        // fragile parse.
        guard let typed = try? await jamf.platformDeclarations(serial: report.serial), !typed.isEmpty else {
            return status
        }
        return JamfDDMStatus(
            softwareUpdate: status.softwareUpdate,
            declarations: typed,
            reportedAt: status.reportedAt
        )
    }

    /// The software update target the device is being held to.
    ///
    /// The status report names the device's declarations but not what they
    /// contain, so the enforced version is read back from the server. Worth
    /// the extra requests only for the device being looked at, which is why
    /// this is separate from the status fetch.
    func updateEnforcement(in status: JamfDDMStatus, for report: DeviceReport) async -> JamfUpdateEnforcement? {
        guard let jamf = makeJamfClient(for: report) else { return nil }
        let candidates = status.declarationsWorthResolving()
        guard !candidates.isEmpty else { return nil }
        return await jamf.updateEnforcement(among: candidates, kind: report.mdm.value?.kind ?? .computer)
    }

    /// The name of a Blueprint, when the connection can resolve one.
    ///
    /// Read once per server and kept: the list is server-wide and small, and
    /// several devices in a selection usually share a Blueprint. A direct
    /// Jamf Pro connection has no Blueprints endpoint, so this stays nil and
    /// callers fall back to the identifier.
    func blueprintName(for id: String, report: DeviceReport) async -> String? {
        guard let server = connection(for: report),
              server.capabilities.contains(.blueprintNames),
              let jamf = makeJamfClient(for: report) else { return nil }
        if let cached = blueprintNames[server.id] { return cached[id] }
        // Only a list that was read is kept: a failed read is tried again
        // with the next device rather than showing identifiers all session.
        guard let names = try? await jamf.blueprintNames() else { return nil }
        blueprintNames[server.id] = names
        return names[id]
    }

    /// The Blueprint's page in the web interface of the connection the
    /// record came from (never the toolbar's), or nil without a web address.
    func blueprintURL(_ id: String, for report: DeviceReport) -> URL? {
        guard let base = connection(for: report)?.normalizedBaseURL, !base.isEmpty else { return nil }
        return JamfWebLink.blueprint(id: id, base: base)
    }

    /// The managed local administrator accounts for a Mac, or an empty list
    /// when there are none, the device is not a Mac, or the connection lacks
    /// the privilege (403).
    ///
    /// - Throws: any other failed read, so the inspector says it couldn't load.
    func localAdminAccounts(for report: DeviceReport) async throws -> [JamfLocalAdminAccount] {
        try refuseReadsAfterEdit(report)
        guard let info = report.mdm.value, info.kind == .computer,
              let managementID = info.managementID, !managementID.isEmpty,
              let jamf = makeJamfClient(for: report) else { return [] }
        let accounts: [JamfLocalAdminAccount]
        do {
            accounts = try await jamf.localAdminAccounts(managementID: managementID)
        } catch where Self.isRefused(error) {
            accounts = []
        }
        return accounts
    }

    /// How long after being viewed Jamf Pro rotates a local administrator
    /// password. Nil when the setting cannot be read.
    ///
    /// This is a server-wide setting, so it is read once per server rather
    /// than each time a device is selected.
    func localAdminRotationTime(for report: DeviceReport) async -> TimeInterval? {
        guard let serverID = connection(for: report)?.id else { return nil }
        if let cached = rotationTimes[serverID] { return cached }
        guard let jamf = makeJamfClient(for: report),
              let seconds = try? await jamf.localAdminRotationTime(), seconds > 0 else { return nil }
        let interval = TimeInterval(seconds)
        rotationTimes[serverID] = interval
        return interval
    }

    /// Reads a managed local administrator password. Recorded as a change
    /// rather than a read, because viewing queues a rotation.
    func localAdminPassword(for report: DeviceReport, account: JamfLocalAdminAccount) async throws -> String {
        guard let info = report.mdm.value else {
            throw ActionError(message: "\(report.serial) has no Jamf Pro record.")
        }
        guard info.kind == .computer else {
            throw ActionError(message: "Local administrator passwords apply to Macs only.")
        }
        guard let managementID = info.managementID, !managementID.isEmpty else {
            throw ActionError(message: "\(report.serial) has no management ID. Run a fresh lookup first.")
        }
        _ = try actingConnection(for: info)
        try checkSecretRead("Local administrator password", for: report)
        guard let jamf = makeJamfClient(for: report) else {
            throw ActionError(message: noSavedSecretMessage(connection(for: report)))
        }
        let summary = JamfPro.Secret.localAdminPassword.actionSummary(serial: report.serial, account: account.username)
        return try await recording(.jamfPro, summary, serials: [report.serial], connectionName: connection(for: report)?.displayName) {
            guard let password = try await jamf.localAdminPassword(managementID: managementID, account: account) else {
                throw ActionError(message: "Jamf Pro holds no password for \(account.username) on \(report.serial).")
            }
            return password
        }
    }

    private func computerID(for report: DeviceReport, action: String) throws -> String {
        guard let info = report.mdm.value else {
            throw ActionError(message: "\(report.serial) has no Jamf Pro record.")
        }
        _ = try actingConnection(for: info)
        guard info.kind == .computer else {
            throw ActionError(message: "\(action) apply to Macs only.")
        }
        return info.recordID
    }

    /// Removes the devices' records. Jamf Pro and Intune delete them; Jamf
    /// School moves them to its trash, from where they can be restored.
    ///
    /// Deleting an Intune record does nothing to the device: it stays enrolled
    /// and reappears at its next check-in. Retiring it, which is what Remove
    /// MDM Profile sends there, is the one that unmanages it.
    ///
    /// - Parameter approval: the answered `deleteConfirmation(reports:)`;
    ///   Intune deletes nothing without it.
    func deleteMDMRecord(reports: [DeviceReport], approval: MDMCommand.Confirmation.Approval?) async throws {
        if let reason = mdmActionUnavailableReason(for: reports) {
            throw ActionError(message: reason)
        }
        guard let connection = mdmActionConnection(for: reports) else {
            throw ActionError(message: "No MDM connection is selected or configured.")
        }
        let withRecords = reports.compactMap { report in
            report.mdm.value.map { (serial: report.serial, info: $0) }
        }
        guard !withRecords.isEmpty else {
            throw ActionError(message: "None of the selected devices have a \(connection.product.label) record.")
        }
        try Self.checkRemovalApproval(approval, count: withRecords.count, action: connection.product.removeRecordAction)
        let run = await removeRecords(withRecords, connection: connection, approval: approval)
        await refreshRows(withRecords.map(\.serial))
        try run.check("removed")
    }

    /// Removes one record wherever it lives — the inspector's path for a
    /// stale record found beside the working one. Routed by the record.
    ///
    /// - Parameter approval: the answered `recordRemovalConfirmation(_:serial:)`.
    func removeRecord(_ info: ManagedDeviceInfo, serial: String,
                      approval: MDMCommand.Confirmation.Approval?) async throws {
        let connection = try actingConnection(for: info)
        try Self.checkRemovalApproval(approval, count: 1, action: connection.product.removeRecordAction)
        let run = await removeRecords([(serial, info)], connection: connection, approval: approval)
        await refreshRows([serial])
        try run.check("removed")
    }

    /// The stale records in a selection: every record beside the working one
    /// on devices whose verdict settled as stale. Unverified rows are left to
    /// the inspector, where the records can be weighed one by one, and a
    /// mismatch is not a removal candidate at all — its one record is where
    /// the device actually lives.
    func staleRecords(in reports: [DeviceReport]) -> [(serial: String, info: ManagedDeviceInfo)] {
        reports.flatMap { report -> [(String, ManagedDeviceInfo)] in
            guard case .staleElsewhere = report.mdmVerdict else { return [] }
            // A record in Apple's built-in management cannot be removed by
            // API, so it is never a cleanup candidate. Nor is a second record
            // on the working record's own connection: it is removed one at a
            // time from the inspector ("Another Record on …").
            let working = report.mdm.value?.connectionID
            return report.otherRecords
                .filter { !$0.managedByApple && $0.connectionID != working }
                .map { (report.serial, $0) }
        }
    }

    /// Removes every settled stale record in the selection, grouped per
    /// connection so each product's removal is sent where it belongs. The
    /// working records are never touched. Failures are collected per device
    /// and thrown together once every connection has been tried.
    ///
    /// - Parameter approval: the answered `staleRemovalConfirmation(reports:)`.
    func removeStaleRecords(reports: [DeviceReport], approval: MDMCommand.Confirmation.Approval?) async throws {
        let entries = staleRecords(in: reports)
        guard !entries.isEmpty else {
            throw ActionError(message: "The selection has no stale records to remove.")
        }
        try Self.checkRemovalApproval(approval, count: entries.count, action: "Remove Stale Records")
        var run = RecordRun()
        let byConnection = Dictionary(grouping: entries) { $0.info.connectionID }
        for (id, group) in byConnection.sorted(by: { ($0.key?.uuidString ?? "") < ($1.key?.uuidString ?? "") }) {
            // After a stop the other connections aren't tried either.
            if run.notDone > 0 {
                run.notDone += group.count
                continue
            }
            guard let connection = id.flatMap({ id in mdmConnections.first { $0.id == id } }) else {
                run.failures += group.map { "\($0.serial): \(Self.removedConnectionMessage)" }
                continue
            }
            if editedConnections.contains(connection.id) {
                run.failures += group.map { "\($0.serial): \(Self.editedConnectionMessage(connection.displayName))" }
                continue
            }
            // the one confirmation named every connection; each connection's
            // part is tied to it here, for exactly its records (JTKit 2.0.0)
            let part: MDMCommand.Confirmation.Approval
            do {
                part = try connectionApproval(for: group.map(\.serial), on: connection)
            } catch {
                run.failures += group.map { "\($0.serial): \(describe(error))" }
                continue
            }
            run += await removeRecords(group, connection: connection, approval: part)
        }
        await refreshRows(Array(Set(entries.map(\.serial))))
        try run.check("removed")
    }

    /// Refuses a record removal without the approval of its confirmation,
    /// for exactly these records: every product's removal, Move to Trash
    /// included, is sent only once it was confirmed, as commands are.
    nonisolated static func checkRemovalApproval(_ approval: MDMCommand.Confirmation.Approval?,
                                                 count: Int, action: String) throws {
        guard let approval else {
            throw ActionError(message: "\(action) needs a confirmation first. Nothing was removed.")
        }
        guard approval.command == nil || approval.command == .deleteRecord else {
            throw ActionError(message: "The confirmation was for another action. Nothing was removed.")
        }
        guard approval.deviceCount == count else {
            func records(_ n: Int) -> String { n == 1 ? "1 record" : "\(n) records" }
            throw ActionError(message: "The confirmation was for \(records(approval.deviceCount)), not \(records(count)). Nothing was removed.")
        }
    }

    /// How the stale records distribute over connections, for the
    /// confirmation: "2 on Jamf School and 1 on Example Intune".
    func staleRecordSummary(in reports: [DeviceReport]) -> String {
        let entries = staleRecords(in: reports)
        let counts = Dictionary(grouping: entries) { entry in
            connection(for: entry.info)?.displayName ?? "an unconfigured connection"
        }
        return counts
            .map { "\($0.value.count) on \($0.key)" }
            .sorted()
            .formatted(.list(type: .and))
    }

    /// What a run over several records did: per-record failures, and how
    /// many weren't tried because Stop ended the run.
    struct RecordRun {
        var failures: [String] = []
        var done = 0
        var notDone = 0

        static func += (lhs: inout RecordRun, rhs: RecordRun) {
            lhs.failures += rhs.failures
            lhs.done += rhs.done
            lhs.notDone += rhs.notDone
        }

        /// The Action entry: failed when a record failed, a warning when
        /// Stop left some untried, done otherwise.
        var outcome: ActivityOutcome {
            if !failures.isEmpty { return .failed }
            return notDone > 0 ? .warning : .succeeded
        }

        /// Throws what the run ends with: "Stopped: 3 removed, 37 not
        /// removed." for a stopped run (a stop, not a failure, unless a
        /// record also failed, which is then named), else the failures.
        func check(_ pastTense: String) throws {
            if notDone > 0 {
                let stopped = StoppedRun(sent: done, notSent: notDone, pastTense: pastTense)
                guard failures.isEmpty else {
                    throw ActionError(message: ([stopped.errorDescription ?? ""] + failures).joined(separator: "\n"))
                }
                throw stopped
            }
            if !failures.isEmpty { throw ActionError(message: failures.joined(separator: "\n")) }
        }
    }

    /// Deletes or trashes records on one connection, per that product's
    /// meaning of removal, returning per-device failures rather than
    /// stopping at the first. Stop ends it: the records after it aren't
    /// removed. The shared engine for Delete Record and the stale-record
    /// cleanup. Intune's Delete Record is JTKit's command, sent only with the
    /// confirmation's approval.
    private func removeRecords(
        _ entries: [(serial: String, info: ManagedDeviceInfo)],
        connection: MDMConnection,
        approval: MDMCommand.Confirmation.Approval?
    ) async -> RecordRun {
        // Defense in depth: nothing routes these here, and nothing may.
        if let appleManaged = entries.first(where: { $0.info.managedByApple }) {
            return RecordRun(failures: ["\(appleManaged.serial): records in Apple’s built-in device management can’t be removed by API."])
        }
        let product = connection.product
        // Under tests no record is removed from a tenant.
        do {
            try guards(for: .mdm(connection)).recordWrites.check(
                "\(product.removeRecordAction) (\(product.label)), \(Self.deviceCount(entries.count))")
        } catch {
            return RecordRun(failures: entries.map { "\($0.serial): \(describe(error))" })
        }
        let school = makeJamfSchoolClient(for: connection)
        let intune = makeIntuneClient(for: connection)
        let jamf = (school == nil && intune == nil) ? makeJamfClient(for: connection) : nil
        guard school != nil || intune != nil || jamf != nil else {
            return RecordRun(failures: entries.map { "\($0.serial): \(noSavedSecretMessage(connection))" })
        }
        var run = RecordRun()
        for (index, entry) in entries.enumerated() {
            do {
                if let school {
                    try await school.trash(udid: entry.info.recordID, approval: approval)
                } else if let intune {
                    try await intune.perform(.deleteRecord, intuneDeviceID: entry.info.recordID, approval: approval)
                } else if let jamf {
                    switch entry.info.kind {
                    case .computer:
                        try await jamf.deleteComputer(id: entry.info.recordID, approval: approval)
                    case .mobileDevice:
                        try await jamf.deleteMobileDevice(id: entry.info.recordID, approval: approval)
                    }
                }
                run.done += 1
            } catch where Stopping.isStop(error) {
                // Stop ends the run here: this record and the rest aren't removed.
                run.notDone = entries.count - index
                break
            } catch {
                run.failures.append("\(entry.serial): \(describe(error))")
            }
        }
        recordAction(
            product.activityService,
            Self.partialSummary(
                product.removeRecordPastTense,
                noun: "record",
                of: entries.count,
                failed: run.failures.count + run.notDone,
                from: connection.displayName
            ) + (run.notDone > 0 ? " — Stopped: \(run.notDone) not removed" : ""),
            serials: entries.map(\.serial),
            outcome: run.outcome,
            connectionName: connection.displayName
        )
        return run
    }

    // The devices a move would change, which is both what its confirmation
    // counts and what the move sends: devices already there are skipped.

    func locationMoves(_ reports: [DeviceReport], to locationID: String) -> [(serial: String, info: ManagedDeviceInfo)] {
        reports.compactMap { report in
            report.mdm.value.map { (serial: report.serial, info: $0) }
        }.filter { $0.info.locationID != locationID }
    }

    func siteMoves(_ reports: [DeviceReport], to siteID: String) -> [(serial: String, info: ManagedDeviceInfo)] {
        reports.compactMap { report in
            report.mdm.value.map { (serial: report.serial, info: $0) }
        }.filter { ($0.info.siteID ?? "-1") != siteID }
    }

    /// Devices of `kind` not in PreStage `newID` already. A serial needs no
    /// record to be scoped, so devices without one count too.
    func prestageMoves(_ reports: [DeviceReport], to newID: String?, kind: DeviceKind) -> [DeviceReport] {
        reports.filter { $0.deviceKind == kind && $0.mdm.value?.prestageID != newID }
    }

    /// Moves the devices to another Jamf School location, that product's
    /// equivalent of a site.
    ///
    /// Sent through the bulk endpoint in chunks, which is also what makes a
    /// single-device move safe: the per-device path takes an identifier that
    /// is documented nowhere, while the bulk one takes UDIDs explicitly.
    func setLocation(reports: [DeviceReport], to locationID: String) async throws {
        if let reason = mdmActionUnavailableReason(for: reports) { throw ActionError(message: reason) }
        guard let connection = mdmActionConnection(for: reports),
              let school = makeJamfSchoolClient(for: connection) else {
            throw ActionError(message: noSavedSecretMessage(mdmActionConnection(for: reports)))
        }
        let moving = locationMoves(reports, to: locationID)
        guard !moving.isEmpty else { return }
        try guards(for: .mdm(connection)).recordWrites.check("Change Location (Jamf School), \(Self.deviceCount(moving.count))")
        let locations = taxonomyByConnection[connection.id]?.locations ?? []
        let name = locations.first { $0.id == locationID }?.name ?? locationID
        // Sent twenty at a time, as JTKit batches them, so a request that
        // fails part-way still says which devices moved before it.
        var unmoved: [String] = []
        var notSent: [String] = []
        var failure: (any Error)?
        for start in stride(from: 0, to: moving.count, by: Self.locationMoveBatchSize) {
            let batch = Array(moving[start..<min(start + Self.locationMoveBatchSize, moving.count)])
            guard failure == nil else {
                notSent += batch.map(\.serial)
                continue
            }
            do {
                let outcome = try await school.move(udids: batch.map(\.info.recordID), toLocation: locationID)
                // The endpoint reports per device inside a success, so a
                // device that never moved has to be named here or the action
                // would claim to have moved it.
                let refused = Set(outcome.unmoved)
                unmoved += batch.filter { refused.contains($0.info.recordID) }.map(\.serial)
            } catch {
                failure = error
                notSent += batch.map(\.serial)
            }
        }
        let serials = moving.map(\.serial)
        let failed = unmoved.count + notSent.count
        recordAction(
            .jamfSchool,
            Self.partialSummary("Moved", noun: "device", of: moving.count, failed: failed, from: nil) + " to \(name)"
                + (failure.map { " — \(describe($0))" } ?? ""),
            serials: serials,
            outcome: failed == 0 ? .succeeded : .failed,
            connectionName: connection.displayName
        )
        await refreshRows(serials)
        var problems: [String] = []
        if !unmoved.isEmpty {
            // Nearly always the owner: Jamf School refuses to move a device
            // away from the location its assigned user is in.
            problems.append("""
                Jamf School didn’t move: \(unmoved.joined(separator: ", ")).
                A device with an assigned owner can only change location if the owner is in the district, or if Cross Location Enrollment is enabled.
                """)
        }
        if let failure {
            problems.append("Moved \(moving.count - failed) of \(Self.deviceCount(moving.count)). Not sent: \(notSent.joined(separator: ", ")) — \(describe(failure))")
        }
        if !problems.isEmpty { throw ActionError(message: problems.joined(separator: "\n\n")) }
    }

    /// Devices per Jamf School location move, as JTKit sends them.
    static let locationMoveBatchSize = JamfSchool.moveBatchSize

    /// Moves the devices of the given kind between PreStage scopes. Pass nil
    /// to remove them from their current PreStage without adding them to
    /// another. Devices of the other kind in `reports` are skipped.
    func setPrestage(reports: [DeviceReport], to newID: String?, kind: DeviceKind) async throws {
        if let reason = mdmActionUnavailableReason(for: reports) { throw ActionError(message: reason) }
        guard let connection = mdmActionConnection(for: reports),
              let jamf = makeJamfClient(for: connection) else {
            throw ActionError(message: noSavedSecretMessage(mdmActionConnection(for: reports)))
        }
        let family: JamfPrestageFamily = kind == .computer ? .computer : .mobileDevice
        var removeByPrestage: [String: [String]] = [:]
        let moving = prestageMoves(reports, to: newID, kind: kind)
        for report in moving {
            if let current = report.mdm.value?.prestageID { removeByPrestage[current, default: []].append(report.serial) }
        }
        let affected = moving.map(\.serial)
        guard !affected.isEmpty else { return }
        try guards(for: .mdm(connection)).recordWrites.check("Change PreStage (Jamf Pro), \(Self.deviceCount(affected))")
        let taxonomy = taxonomyByConnection[connection.id] ?? ConnectionTaxonomy()
        let all = kind == .computer ? taxonomy.computerPrestages : taxonomy.mobilePrestages
        // The PreStage's name, or its ID when the list doesn't hold it.
        let name = newID.map { id in all.first { $0.id == id }?.displayName ?? id }
        let summary = name.map { "Added \(Self.deviceCount(affected)) to PreStage \($0)" }
            ?? "Removed \(Self.deviceCount(affected)) from their PreStage"
        // Removed from the current PreStage first: Jamf Pro won't add a
        // device another PreStage still scopes. When a step fails, the log
        // and the message say what was done before it, and the rows are read
        // again either way.
        var removed: [String] = []
        var failure: (any Error)?
        var removalFailed = false
        for (prestage, serials) in removeByPrestage.sorted(by: { $0.key < $1.key }) {
            do {
                try await jamf.removeFromPrestage(family: family, prestageID: prestage, serials: serials)
                removed += serials
            } catch {
                failure = error
                removalFailed = true
                break
            }
        }
        if failure == nil, let newID {
            do {
                try await jamf.addToPrestage(family: family, prestageID: newID, serials: affected)
            } catch {
                failure = error
            }
        }
        var outcome = summary
        if let failure {
            let target = "PreStage \(name ?? "")"
            let reason = describe(failure)
            if removed.isEmpty {
                outcome = "\(summary) — \(reason)"
            } else if removalFailed {
                // The add was never tried: the rest are still where they were.
                outcome = "Removed \(removed.count) of \(Self.deviceCount(affected)) from their PreStage; the rest weren’t changed"
                    + (newID == nil ? "" : " and none were added to \(target)") + " — \(reason)"
            } else {
                outcome = "Removed \(Self.deviceCount(removed)) from their PreStage but couldn’t add them to \(target), so they’re in no PreStage now — \(reason)"
            }
        }
        recordAction(.jamfPro, outcome, serials: affected, outcome: failure == nil ? .succeeded : .failed,
                     connectionName: connection.displayName)
        await refreshRows(affected, prestageScopeChanged: true)
        if failure != nil { throw ActionError(message: outcome) }
    }

    /// Sets or clears one device's asset tag, on whichever Jamf product holds
    /// the record. A single-device action: tags identify devices one by one,
    /// so writing one tag across a selection would answer no real question.
    func setAssetTag(_ assetTag: String, for report: DeviceReport) async throws {
        guard let info = report.mdm.value else {
            throw ActionError(message: "\(report.serial) has no MDM record.")
        }
        let connection = try actingConnection(for: info)
        try guards(for: .mdm(connection)).recordWrites.check("Set Asset Tag (\(connection.product.label))")
        let tag = assetTag.trimmingCharacters(in: .whitespaces)
        let summary = tag.isEmpty
            ? "Cleared the asset tag on \(report.serial)"
            : "Set the asset tag on \(report.serial) to \(tag)"
        try await recording(
            connection.product.activityService,
            summary,
            serials: [report.serial],
            connectionName: connection.displayName
        ) {
            switch connection.product {
            case .jamfPro:
                guard let jamf = makeJamfClient(for: connection) else {
                    throw ActionError(message: noSavedSecretMessage(connection))
                }
                switch info.kind {
                case .computer:
                    try await jamf.setComputerAssetTag(computerID: info.recordID, assetTag: tag)
                case .mobileDevice:
                    try await jamf.setMobileDeviceAssetTag(deviceID: info.recordID, assetTag: tag)
                }
            case .jamfSchool:
                guard let school = makeJamfSchoolClient(for: connection) else {
                    throw ActionError(message: noSavedSecretMessage(connection))
                }
                try await school.setAssetTag(udid: info.recordID, assetTag: tag)
            case .intune:
                throw ActionError(message: "Intune’s API carries no asset tag.")
            }
        }
        await refreshRows([report.serial])
    }

    /// Moves the devices' Jamf Pro records to another site ("-1" for none).
    /// Note this does not change which PreStages a device can join. That is
    /// determined by the ADE token that synced it, not by the record's site.
    func setSite(reports: [DeviceReport], to siteID: String) async throws {
        if let reason = mdmActionUnavailableReason(for: reports) { throw ActionError(message: reason) }
        guard let connection = mdmActionConnection(for: reports),
              let jamf = makeJamfClient(for: connection) else {
            throw ActionError(message: noSavedSecretMessage(mdmActionConnection(for: reports)))
        }
        let withRecords = siteMoves(reports, to: siteID)
        guard !withRecords.isEmpty else { return }
        try guards(for: .mdm(connection)).recordWrites.check("Change Site (Jamf Pro), \(Self.deviceCount(withRecords.count))")
        var run = RecordRun()
        for (index, entry) in withRecords.enumerated() {
            do {
                switch entry.info.kind {
                case .computer:
                    try await jamf.setComputerSite(computerID: entry.info.recordID, siteID: siteID)
                case .mobileDevice:
                    try await jamf.setMobileDeviceSite(deviceID: entry.info.recordID, siteID: siteID)
                }
                run.done += 1
            } catch where Stopping.isStop(error) {
                // Stop ends the move here: this device and the rest stay.
                run.notDone = withRecords.count - index
                break
            } catch {
                run.failures.append("\(entry.serial): \(describe(error))")
            }
        }
        let allSites = taxonomyByConnection[connection.id]?.sites ?? []
        let siteName = siteID == "-1" ? "no site" : (allSites.first { $0.id == siteID }?.name ?? siteID)
        recordAction(
            .jamfPro,
            Self.partialSummary("Moved", noun: "device", of: withRecords.count, failed: run.failures.count + run.notDone, from: nil)
                + " to \(siteName)" + (run.notDone > 0 ? " — Stopped: \(run.notDone) not moved" : ""),
            serials: withRecords.map(\.serial),
            outcome: run.outcome,
            connectionName: connection.displayName
        )
        await refreshRows(withRecords.map(\.serial))
        try run.check("moved")
    }

    // MARK: MDM commands

    /// The devices a command would go to, as JTKit plans them: which
    /// receive it, which don't and why. What the confirmation shows
    /// before anything is sent, and what the Action entry names afterwards.
    struct CommandPlan {
        /// The MDM connection it goes through; nil when it goes through
        /// Apple Business (`org`).
        let connection: MDMConnection?
        /// The Apple Business organization of built-in managed records.
        var org: ABMConfig? = nil
        let targets: [MDMCommand.Target]
        let plan: MDMCommand.Plan
        /// Selected devices with no record on the connection.
        let withoutRecord: Int

        var product: MDMCommand.Product {
            connection?.product.commandProduct ?? .appleBusiness
        }

        /// What the confirmation names: the connection or the organization.
        var placeName: String? {
            connection?.displayName ?? org?.displayName
        }
    }

    /// The selection as command targets: every device with a record.
    private func commandTargets(_ reports: [DeviceReport]) -> [MDMCommand.Target] {
        reports.compactMap { report in
            report.mdm.value.map {
                MDMCommand.Target(serial: report.serial, recordID: $0.recordID, kind: $0.kind.commandKind,
                                  udid: $0.udid, managementID: $0.managementID, supervised: $0.isSupervised)
            }
        }
    }

    /// Nil when the selection gives no single connection or organization
    /// to send through.
    func commandPlan(_ command: MDMCommand, reports: [DeviceReport]) -> CommandPlan? {
        if isAppleManagedSelection(reports) {
            guard let org = appleCommandOrg(for: reports) else { return nil }
            // only the devices the command is offered for, as the button counts
            let targets = appleCommandTargets(reports, for: command)
            let withRecord = appleCommandTargets(reports).count
            return CommandPlan(connection: nil, org: org, targets: targets,
                               plan: command.plan(for: targets, on: .appleBusiness),
                               withoutRecord: reports.count - withRecord)
        }
        guard mdmActionUnavailableReason(for: reports) == nil,
              let connection = mdmActionConnection(for: reports) else { return nil }
        let targets = commandTargets(reports)
        let plan = command.plan(for: targets, on: connection.product.commandProduct,
                                overPlatformAPI: connection.isUsingPlatformGateway)
        return CommandPlan(connection: connection, targets: targets, plan: plan,
                           withoutRecord: reports.count - targets.count)
    }

    /// The confirmation for a command, by JTKit's rules: the connection or
    /// organization named when it can't be undone (and for Apple Business's
    /// Lock and Enable Lost Mode), the number typed from two devices, a PIN
    /// twice, and why fewer devices than selected receive it. Tied to its
    /// destination when JTKit asks for one, so it can't be used elsewhere or twice.
    ///
    /// - Parameter notifyingUser: Restart Computer asks the Mac's user
    ///   instead of restarting at once; the message says so.
    func commandConfirmation(_ command: MDMCommand, reports: [DeviceReport],
                             notifyingUser: Bool = false) -> MDMCommand.Confirmation? {
        guard let planned = commandPlan(command, reports: reports) else { return nil }
        var confirmation = MDMCommand.Confirmation(
            command, plan: planned.plan, on: planned.product,
            connectionName: planned.placeName,
            extra: planned.withoutRecord > 0 ? [.noRecord: planned.withoutRecord] : [:],
            notifyingUser: notifyingUser,
            destination: commandDestination(command, reports: reports))
        if let product = planned.connection?.product {
            confirmation.message = command.message(for: product, notifyingUser: confirmation.notifiesUser)
            confirmation.asksPINTwice = command.needsPIN(product: product)
        }
        return confirmation
    }

    /// Sends an MDM command to every selected device it applies to, through
    /// JTKit (Jamf Pro, Jamf School, Intune). Returns the number of devices
    /// it was sent to. One Action entry says how many it reached and names
    /// every other device with the reason.
    ///
    /// - Parameter approval: the answered `commandConfirmation(_:reports:)`,
    ///   which carries the PIN. A command that can't be undone or takes a PIN
    ///   isn't sent without it.
    /// - Parameter notifyingUser: Restart Computer only, as its confirmation
    ///   was answered: the Mac's user is asked to restart. Off by default.
    @discardableResult
    func sendCommand(_ command: MDMCommand, reports: [DeviceReport],
                     approval: MDMCommand.Confirmation.Approval?, notifyingUser: Bool = false) async throws -> Int {
        try await runCommand(command, reports: reports, approval: approval, notifyingUser: notifyingUser).sent
    }

    /// As `sendCommand`, with Apple Business's status for the status bar.
    /// Records in Apple's built-in device management go through Apple
    /// Business (`sendAppleCommand`); every other record through its MDM
    /// connection.
    func runCommand(_ command: MDMCommand, reports: [DeviceReport],
                    approval: MDMCommand.Confirmation.Approval?, notifyingUser: Bool = false) async throws -> CommandReport {
        if isAppleManagedSelection(reports) {
            return try await sendAppleCommand(command, reports: reports, approval: approval)
        }
        let sent = try await sendMDMCommand(command, reports: reports, approval: approval, notifyingUser: notifyingUser)
        return CommandReport(sent: sent, message: nil)
    }

    /// After a Lost Mode command the record's Lost Mode value is out of date:
    /// unknown until the device is looked up again, so no Lost Mode command
    /// is dimmed by it.
    private func forgetLostModeState(of sentTo: [DeviceReport]) {
        let keys = Set(sentTo.compactMap { $0.mdm.value?.key })
        for index in reports.indices {
            guard case .found(var info) = reports[index].mdm, keys.contains(info.key) else { continue }
            info.lostModeEnabled = nil
            reports[index].mdm = .found(info)
        }
    }

    private func sendMDMCommand(_ command: MDMCommand, reports: [DeviceReport],
                                approval: MDMCommand.Confirmation.Approval?, notifyingUser: Bool) async throws -> Int {
        // The connection the records are on, not the one the toolbar shows:
        // actions follow the records.
        if let reason = mdmActionUnavailableReason(for: reports) {
            throw ActionError(message: reason)
        }
        guard let connection = mdmActionConnection(for: reports) else {
            throw ActionError(message: "No MDM connection is selected or configured.")
        }
        let product = connection.product
        // Under tests no command reaches a tenant, test records included.
        try guards(for: .mdm(connection)).commands.check(command,
            "\(command.title(for: product)) (\(product.label)), \(Self.deviceCount(reports.map(\.serial)))")
        let school = makeJamfSchoolClient(for: connection)
        let intune = makeIntuneClient(for: connection)
        let jamf = (school == nil && intune == nil) ? makeJamfClient(for: connection) : nil
        guard school != nil || intune != nil || jamf != nil else {
            throw ActionError(message: noSavedSecretMessage(connection))
        }
        // Fail before doing any work, so a command the connection cannot carry
        // never gets as far as a confirmation prompt.
        if let reason = commandUnavailableReason(command, reports: reports) {
            throw ActionError(message: reason)
        }
        let targets = commandTargets(reports)
        // The Action entry says whether Restart Computer asked the user or restarted at once.
        let notifying = notifyingUser && command.canNotifyUser
        let logTitle = command.title(for: product) + (notifying ? " (asking the user)" : "")
        guard targets.contains(where: { command.applies(to: DeviceKind($0.kind), product: product) }) else {
            throw ActionError(message: "\(command.title(for: product)) doesn’t apply to any of the selected devices.")
        }

        // From here the command may reach a device, also when the send ends
        // in an error or isn't confirmed: the rows' Lost Mode value is
        // unknown either way.
        defer { if command.isLostMode { forgetLostModeState(of: reports) } }
        let result: MDMCommand.Result
        do {
            if let school {
                result = try await school.send(command, to: targets, approval: approval)
            } else if let intune {
                result = try await intune.send(command, to: targets, approval: approval)
            } else if let jamf {
                result = try await jamf.send(command, to: targets, approval: approval, notifyingUser: notifying)
            } else {
                result = MDMCommand.Result(command: command.title, outcomes: [])
            }
        } catch where Stopping.isStop(error) {
            // Stopped before anything was sent (e.g. during the sign-in's
            // wait): nothing failed, nothing reached a device.
            let outcomes = targets.map { target in
                MDMCommand.DeviceOutcome(target: target, outcome: command.applies(to: DeviceKind(target.kind), product: product)
                                         ? .skipped(.stopped) : .skipped(.notApplicable(target.kind)))
            }
            log.recordCommand(logTitle, outcomes: outcomes,
                              service: product.activityService.label, connection: connection.displayName)
            throw StoppedRun(sent: 0, notSent: outcomes.filter { $0.outcome == .skipped(.stopped) }.count)
        } catch {
            // With `failure` set, JTKit writes one "<title> failed — …" entry
            // and uses the outcomes only to list the devices.
            log.recordCommand(logTitle, outcomes: targets.map { .init(target: $0, outcome: .failed(describe(error))) },
                              failure: describe(error),
                              service: product.activityService.label, connection: connection.displayName)
            throw error
        }
        log.recordCommand(logTitle, outcomes: result.outcomes, warning: result.warning,
                          service: product.activityService.label, connection: connection.displayName)
        // Stopped during a wait (JTKit 1.3.2): the devices sent to received it.
        // Said as "Stopped: n sent, m not sent", never as a failure, unless a
        // device also failed, which is then named.
        if result.wasStopped {
            let stopped = StoppedRun(sent: result.sent.count, notSent: result.stopped.count)
            let failures = result.outcomes.compactMap { item -> String? in
                switch item.outcome {
                case .failed(let message): "\(item.target.serial): \(message)"
                case .notProcessed: "\(item.target.serial): accepted, but not processed."
                case .unconfirmed: "\(item.target.serial): \(item.line ?? "")"
                default: nil
                }
            }
            guard failures.isEmpty else {
                let message = ([stopped.errorDescription ?? ""] + failures).joined(separator: "\n")
                throw Self.commandError(title: command.title(for: product), message: message, result)
            }
            throw stopped
        }
        if let problems = result.problems {
            // What reached its devices is said too, not only what didn't.
            let reached = result.sent.isEmpty ? []
                : ["Sent to \(result.sent.count) of \(Self.deviceCount(result.outcomes.count))."]
            throw Self.commandError(title: command.title(for: product),
                                    message: (reached + [problems]).joined(separator: "\n"), result)
        }
        return result.sent.count
    }

    /// The error for a command that didn't reach every device. When the
    /// server didn't confirm a send (a server error, a timeout or a lost
    /// connection after the request left), the command may have been sent:
    /// shown as "… Not Confirmed", as for Apple Business, never as
    /// "Couldn't Send", also when another device in the same send failed.
    nonisolated static func commandError(title: String, message: String, _ result: MDMCommand.Result) -> any Error {
        result.outcomes.contains { $0.outcome == .unconfirmed }
            ? UnconfirmedCommand(title: "\(title) Not Confirmed", message: message)
            : ActionError(message: message)
    }

    // MARK: Clients & shared context

    private func makeABMClient() -> ABMClient? {
        referenceABMOrg.flatMap { makeABMClient(for: $0) }
    }

    /// JTKit's own refusal under tests of Apple Business commands and Apple
    /// writes, and (JTKit 2.0.0) of record deletes and Move to Trash:
    /// `.allowed` only when a unit test on a mock server passed
    /// `UnderTestGuards.off`; otherwise JTKit detects tests itself (a demo
    /// network is exempt there).
    nonisolated static func appleCommandPolicy(for guards: UnderTestGuards) -> TestRun.CommandPolicy {
        guards.isOffForMockServer ? .allowed : .refusedUnderTests(log: .commands)
    }

    /// JTKit's own refusal under tests of Delete Record and Move to Trash
    /// (2.0.0): as `appleCommandPolicy`, and also `.allowed` for the release
    /// check's fenced delete of its own test record.
    nonisolated static func recordDeletePolicy(for guards: UnderTestGuards) -> TestRun.CommandPolicy {
        guards.isOffForFencedRecordWrites ? .allowed : appleCommandPolicy(for: guards)
    }

    func makeABMClient(for config: ABMConfig) -> ABMClient? {
        // A kept client first: it is dropped whenever the organization or its
        // key changes (`forgetClients`), so the Keychain is read only when a
        // client has to be made.
        if let kept = abmClients[config.id], kept.config == config { return kept.client }
        guard config.isConfigured, hasSavedSecret(.apple(config)) else { return nil }
        // Read from the Keychain at each sign-in, so a new key is used at the
        // next one, and the key isn't kept in the client.
        let store = settings.secretStore
        let connection = CheckpointConnection.apple(config).connection
        let account = CheckpointSecrets.account(for: connection)
        let name = config.displayName
        let demoSource = demoSource(for: .apple(config))
        let client = ABMClient(
            clientID: config.clientID,
            keyID: config.keyID,
            privateKey: demoSource?.secret ?? { @Sendable in
                guard let pem = try store.readSecret(for: account), !pem.isEmpty else {
                    throw ActionError(message: "No private key is saved for “\(name)”.")
                }
                return pem
            },
            kind: config.kind,
            connectionName: config.displayName,
            log: log,
            session: demoSource?.session ?? session,
            clock: abmClock,
            // Apple's limit for every real organization; only a demo one goes without.
            rateLimit: ABM.rateLimit(for: connection),
            writeGuard: guards(for: .apple(config)).appleWrites,
            commandGuard: guards(for: .apple(config)).commands,
            commandsUnderTests: Self.appleCommandPolicy(for: underTest),
            waits: waits
        )
        abmClients[config.id] = (config, client)
        return client
    }


    /// The Jamf Pro client for the connection a report's record came from.
    private func makeJamfClient(for report: DeviceReport) -> JamfClient? {
        connection(for: report).flatMap { makeJamfClient(for: $0) }
    }

    /// The Jamf School client for the connection a report's record came from.
    private func makeJamfSchoolClient(for report: DeviceReport) -> JamfSchoolClient? {
        connection(for: report).flatMap { makeJamfSchoolClient(for: $0) }
    }

    /// The Jamf Pro client, or nil when the selected server is not a Jamf Pro
    /// one. The product guard matters: without it a Jamf Pro request would be
    /// sent to a Jamf School host, which answers something unrecognizable
    /// rather than refusing.
    private func makeJamfClient() -> JamfClient? {
        selectedConnection.flatMap { makeJamfClient(for: $0) }
    }

    func makeJamfClient(for config: MDMConnection) -> JamfClient? {
        guard config.product == .jamfPro else { return nil }
        if let kept = jamfClients[config.id], kept.config == config { return kept.client }
        guard hasSavedSecret(.mdm(config)) else { return nil }
        // Read from the Keychain at each sign-in, so a changed secret is used
        // at the next one.
        let store = settings.secretStore
        let account = CheckpointSecrets.account(for: CheckpointConnection.mdm(config).connection)
        let name = config.displayName
        let demoSource = demoSource(for: .mdm(config))
        guard let client = JamfClient(config: config, secret: demoSource?.secret ?? { @Sendable in
            guard let secret = try store.readSecret(for: account), !secret.isEmpty else {
                throw JamfClient.APIError(message: "\(name) has no saved secret.")
            }
            return secret
        }, log: log, session: demoSource?.session ?? session,
           commandGuard: guards(for: .mdm(config)).commands,
           recordWritesUnderTests: Self.recordDeletePolicy(for: underTest), waits: waits) else { return nil }
        jamfClients[config.id] = (config, client)
        return client
    }

    /// JTKit's Graph client for an Intune tenant, signing in with the app
    /// registration's client secret (JTKit's `Graph.TokenProvider`).
    func makeIntuneClient(for config: MDMConnection) -> Graph.Client? {
        guard config.product == .intune else { return nil }
        if let kept = intuneClients[config.id], kept.config == config { return kept.client }
        guard hasSavedSecret(.mdm(config)) else { return nil }
        // Read from the Keychain at each sign-in, so a changed secret is used
        // at the next one.
        let store = settings.secretStore
        let account = CheckpointSecrets.account(for: CheckpointConnection.mdm(config).connection)
        let name = config.displayName
        let demoSource = demoSource(for: .mdm(config))
        guard let client = Self.intuneClient(for: config, secret: demoSource?.secret ?? { @Sendable in
            guard let secret = try store.readSecret(for: account), !secret.isEmpty else {
                throw ActionError(message: "\(name) has no saved secret.")
            }
            return secret
        }, log: log, session: demoSource?.session ?? session, waits: waits) else { return nil }
        intuneClients[config.id] = (config, client)
        return client
    }

    /// A Graph client for an Intune connection; nil when its tenant or
    /// client ID can't be used. Also for Test Connection, with the typed secret.
    nonisolated static func intuneClient(for config: MDMConnection, secret: @escaping @Sendable () throws -> String,
                                         log: ActivityLog?, session: URLSession = .shared,
                                         waits: RequestWaits? = nil) -> Graph.Client? {
        var recorder = Graph.recorder(session: session, log: log, connection: config.displayName)
        recorder.waits = waits
        guard let tokens = try? Graph.TokenProvider(connection: config.connection, secret: secret, recorder: recorder) else {
            return nil
        }
        return Graph.Client(tokens: tokens, access: .application, recorder: recorder)
    }

    private func makeJamfSchoolClient() -> JamfSchoolClient? {
        selectedConnection.flatMap { makeJamfSchoolClient(for: $0) }
    }

    func makeJamfSchoolClient(for config: MDMConnection) -> JamfSchoolClient? {
        guard config.product == .jamfSchool else { return nil }
        if let kept = jamfSchoolClients[config.id], kept.config == config { return kept.client }
        let secret: String?
        do {
            secret = try readSecret(for: .mdm(config))
            secretReadFailures[config.id] = nil
        } catch {
            secretReadFailures[config.id] = describe(error)
            return nil
        }
        guard let secret, !secret.isEmpty else { return nil }
        let session = demoSource(for: .mdm(config))?.session ?? session
        guard let client = JamfSchoolClient(config: config, secret: secret, log: log, session: session,
                                            commandGuard: guards(for: .mdm(config)).commands,
                                            recordWritesUnderTests: Self.recordDeletePolicy(for: underTest),
                                            waits: waits) else { return nil }
        jamfSchoolClients[config.id] = (config, client)
        return client
    }

    /// One Apple organization as a lookup sees it: its client, its snapshot
    /// if one was read, and the names its device management services go by.
    private struct ABMOrgContext: Sendable {
        let id: UUID
        let name: String
        let kind: AppleOrgKind
        let client: ABMClient
        var snapshot: ABMSnapshot?
        /// True when a snapshot was wanted and could not be read. The
        /// per-device path is not a substitute for it: at two requests per
        /// device against Apple's per-minute limit, a large lookup would crawl instead
        /// of saying plainly that the organization could not be read.
        var snapshotFailed = false
        /// Without a snapshot: the lookup's devices, read together with
        /// Apple's serial number filter (keyed by the serial uppercased), or
        /// why that read failed.
        var devices: [String: ABMDevice]?
        var devicesFailure: String?
        var mdmServerNames: [String: String] = [:]
        /// When this lookup or refresh started asking Apple: the time on a
        /// device it reads itself, without a snapshot.
        var readAt: Date?
    }

    /// One MDM connection as a lookup sees it: its client, and the per-server
    /// data read once before the devices, so the per-device work only ever
    /// consults what is already in hand. Exactly one of the three clients is
    /// set, matching the product.
    private struct MDMTargetContext: Sendable {
        let connectionID: UUID
        let connectionName: String
        let product: MDMProduct
        /// For links into the product's web interface.
        let consoleBaseURL: String?
        var proClient: JamfClient?
        var schoolClient: JamfSchoolClient?
        var intuneClient: Graph.Client?
        // Jamf Pro: PreStage scope, and the name lists that resolve the
        // identifiers inventory reports. The name maps are empty when the
        // account cannot read the lists, which leaves the rows out rather
        // than showing an identifier.
        var computerPrestageBySerial: [String: String] = [:]
        var computerPrestageNames: [String: String] = [:]
        var mobilePrestageBySerial: [String: String] = [:]
        /// Why a PreStage scope read failed, per kind: the records then say
        /// their PreStage is unknown, never "None".
        var computerScopeError: String?
        var mobileScopeError: String?
        var mobilePrestageNames: [String: String] = [:]
        var departmentNames: [String: String] = [:]
        var buildingNames: [String: String] = [:]
        var siteNames: [String: String] = [:]
        /// The lookup's serials, read from Jamf Pro in chunks before the
        /// rows rather than a request or three per device.
        var proComputers = JamfBatch<JamfComputerRecord>()
        var proMobileDevices = JamfBatch<JamfMobileDeviceRecord>()
        /// Every device in the Jamf School instance, keyed by serial. Read in
        /// one request whatever the size of the lookup, because Jamf School
        /// serves the whole fleet at once and per-device lookups would only
        /// be slower.
        var schoolFleet: [String: JamfSchoolDevice] = [:]
        /// Why the device list couldn't be read; every row then shows it
        /// rather than "not found", as Intune's do.
        var schoolFailure: String?
        var schoolLocationNames: [String: String] = [:]
        /// The zone the instance reports its timestamps in. Its check-in times
        /// carry no offset, so without this they would be read in whatever
        /// zone the Mac happens to be in.
        var schoolTimeZone: TimeZone?
        /// Every managed device in the Intune tenant, keyed by serial. Read in
        /// pages rather than per device because Graph documents no $filter on
        /// serialNumber, so there is no per-serial query to make.
        var intuneFleet: [String: Graph.ManagedDevice] = [:]
        /// Further records per serial (the same hardware enrolled again,
        /// before Intune's cleanup removes the old one), beside the one that
        /// synced last in `intuneFleet`.
        var intuneOtherRecords: [String: [Graph.ManagedDevice]] = [:]
        /// Why the tenant couldn't be read; every row then shows it rather
        /// than "not found".
        var intuneFailure: String?

        /// Reads Jamf School's device list, keeping the error when it fails.
        mutating func readSchoolFleet() async {
            guard let schoolClient else { return }
            do {
                schoolFleet = try await schoolClient.fleet()
                schoolFailure = nil
            } catch {
                schoolFleet = [:]
                schoolFailure = describe(error)
            }
        }

        /// Reads the tenant, keeping the error when it fails, so a failed read
        /// isn't every device "not found".
        mutating func readIntuneFleet() async {
            guard let intuneClient else { return }
            do {
                // the one that synced last first (JTKit 2.1.0)
                let records = try await intuneClient.intuneDeviceRecordsBySerial()
                intuneFleet = records.compactMapValues(\.first)
                intuneOtherRecords = records.mapValues { Array($0.dropFirst()) }.filter { !$0.value.isEmpty }
                intuneFailure = nil
            } catch {
                intuneFleet = [:]
                intuneOtherRecords = [:]
                intuneFailure = describe(error)
            }
        }
    }

    private struct LookupContext: Sendable {
        /// Every organization in scope, in configured order. A device belongs
        /// to at most one, so the first that reports it wins — except that a
        /// device released from one and re-added to another appears in both,
        /// which is why an active record is preferred over a released one.
        var abmOrgs: [ABMOrgContext] = []
        /// The MDM connections a lookup reads, in configured order. One per
        /// connection in scope, each carrying its own prologue data.
        var mdmTargets: [MDMTargetContext] = []
        /// A refresh after an action: AppleCare coverage isn't read again
        /// (the inspector reads it on demand), so a refresh costs one request
        /// per device, its assignment.
        var skipsCoverage = false
        /// True when the lookup spans several connections, which is what
        /// turns on record aggregation and the verdicts.
        var readsAllConnections = false
        /// Which serials each connection's ADE tokens hold. Apple assigns a
        /// device to one service, and the token syncing that service holds
        /// exactly the assigned devices, so membership identifies the
        /// assigned connection — allowing for sync lag after a reassignment.
        var adeSerialsByConnection: [UUID: Set<String>] = [:]
        /// Apple service ID → the connection whose token carries it. Jamf Pro
        /// publishes the ID on its tokens; the other products do not. Apple's
        /// built-in service maps to its organization's ID, exactly.
        var connectionIDByServerUUID: [String: UUID] = [:]
        /// Each Jamf Pro connection's token identities, where they were read.
        /// A connection whose tokens don't carry Apple's assigned service is
        /// known not to be the assigned one, whatever its membership says.
        var serverUUIDsByConnection: [UUID: Set<String>] = [:]
        var connectionNames: [UUID: String] = [:]
        /// Devices enrolled in Apple's built-in device management, per
        /// Business organization that has the service. Read once per session;
        /// contributes records in combined lookups only.
        var appleManagedByOrg: [UUID: [String: ABMManagedDevice]] = [:]
        /// Where the evidence behind the findings couldn't be read (ADE
        /// tokens, Apple Device Management), by name. While any is missing,
        /// a mismatch or stale finding is unverified, never acted on.
        var unreadEvidence: [String] = []
    }

    /// Builds the clients and snapshots a lookup reads from.
    ///
    /// `orgs` narrows the Apple side to particular organizations, which is
    /// what a refresh after an action passes: the devices it is refreshing
    /// are known to belong to one organization, and the others have not
    /// changed. `refreshing` reuses the last lookup's per-connection lists
    /// for the same reason.
    private func makeContext(
        serials: [String],
        orgs: [ABMConfig]? = nil,
        connections: [MDMConnection]? = nil,
        refreshing: Bool = false,
        reusesAnyRead: Bool = false,
        prestageScopeChanged: Bool = false
    ) async -> LookupContext {
        let deviceCount = serials.count
        var context = LookupContext()
        context.skipsCoverage = refreshing
        // One entry per organization being read. A snapshot already in hand
        // answers instantly, so a bulk lookup and the refresh after an action
        // (`reusesAnyRead`) use it whatever its age; a smaller lookup only
        // while it is recent (`snapshotReuseAge`).
        // Reading one is worth it when asking per device would be slower, or
        // when several organizations are in play, where asking per device
        // would mean asking each of them in turn.
        let orgsToRead = orgs ?? abmOrgsInScope
        // The threshold alone decides, however many organizations are in
        // scope. Below it, each organization is asked for the lookup's
        // devices together (Apple's serial number filter, 50 to a request),
        // so an organization that doesn't hold a serial costs one request per
        // fifty serials, plus one check when some aren't found (JTKit's
        // `devices(serials:)`), and the one that does costs two more (its
        // assignment and AppleCare). Reading an organization in full costs a request per thousand
        // devices plus one per device management service, which on a real
        // tenant is a few dozen and can cross Apple's per-minute quota on
        // its own.
        // A refresh after an action reads only the affected devices, however
        // many: reading an organization in full needs the lookup's consent.
        let readInBulk = !refreshing && deviceCount >= Self.snapshotThreshold
        let pairs = orgsToRead.compactMap { org in
            makeABMClient(for: org).map { (org: org, client: $0) }
        }
        // A small lookup asks Apple rather than trust an older read; a bulk
        // lookup and the refresh after an action keep using it (a refresh after an Apple write
        // has none: the write discards it).
        let now = appleNow
        let usableSnapshot = { (org: ABMConfig) -> ABMSnapshot? in
            guard let snapshot = self.cachedSnapshot(for: org) else { return nil }
            if !readInBulk, !reusesAnyRead, now.timeIntervalSince(snapshot.capturedAt) > Self.snapshotReuseAge { return nil }
            return snapshot
        }
        let needSnapshots = readInBulk
            ? pairs.filter { cachedSnapshot(for: $0.org) == nil }
            : []
        let fresh = await readSnapshots(needSnapshots)
        // A snapshot already carries the organization's services, so only
        // the organizations without one need asking. Those are read together
        // rather than one after another.
        let needServices = pairs.filter { pair in
            (usableSnapshot(pair.org) ?? fresh[pair.org.id]) == nil
        }
        let servers = await withTaskGroup(of: (UUID, [MDMServer]?).self) { group in
            for pair in needServices {
                group.addTask { (pair.org.id, try? await pair.client.mdmServers()) }
            }
            var byOrg: [UUID: [MDMServer]?] = [:]
            for await (id, list) in group { byOrg[id] = list }
            return byOrg
        }
        // The devices of a lookup without a snapshot, per organization, together.
        let filtered = await withTaskGroup(of: (UUID, Result<[String: ABMDevice], any Error>).self) { group in
            for pair in needServices where !readInBulk {
                group.addTask {
                    // One return at the end (swiftlang/swift#93208).
                    let result: Result<[String: ABMDevice], any Error>
                    do { result = .success(try await pair.client.devices(serials: serials)) }
                    catch { result = .failure(error) }
                    return (pair.org.id, result)
                }
            }
            var byOrg: [UUID: Result<[String: ABMDevice], any Error>] = [:]
            for await (id, result) in group { byOrg[id] = result }
            return byOrg
        }
        for pair in pairs {
            let org = pair.org
            var entry = ABMOrgContext(id: org.id, name: org.displayName, kind: org.kind, client: pair.client)
            entry.snapshot = usableSnapshot(org) ?? fresh[org.id]
            entry.readAt = now
            entry.snapshotFailed = readInBulk && entry.snapshot == nil
            if entry.snapshot == nil, let result = filtered[org.id] {
                switch result {
                case .success(let devices): entry.devices = devices
                case .failure(let error): entry.devicesFailure = describe(error)
                }
            }
            if let list = entry.snapshot?.servers ?? (servers[org.id] ?? nil) {
                mdmServersByOrg[org.id] = list
            }
            entry.mdmServerNames = Dictionary(
                (mdmServersByOrg[org.id] ?? []).map { ($0.id, $0.name) }
            ) { first, _ in first }
            context.abmOrgs.append(entry)
        }
        let connectionsToRead = connections ?? mdmConnectionsInScope
        for connection in connectionsToRead {
            var target = refreshing
                ? await refreshedMDMTarget(for: connection, serials: serials, prestageScopeChanged: prestageScopeChanged)
                : nil
            if target == nil { target = await makeMDMTarget(for: connection, serials: serials) }
            if let target {
                lookupTargets[connection.id] = target
                context.mdmTargets.append(target)
                context.connectionNames[connection.id] = connection.displayName
            }
        }
        // The classification layer, read only when connections are compared.
        // The ADE walks are cached per connection for the session, so the
        // cost is paid by the first combined lookup alone.
        if context.mdmTargets.count > 1 {
            context.readsAllConnections = true
            for connection in connectionsToRead {
                let serials = await adeSerials(for: connection)
                let uuids = await adeServerUUIDs(for: connection)
                context.adeSerialsByConnection[connection.id] = serials ?? []
                for uuid in uuids ?? [] {
                    context.connectionIDByServerUUID[uuid] = connection.id
                }
                if let uuids { context.serverUUIDsByConnection[connection.id] = uuids }
                if serials == nil || uuids == nil { context.unreadEvidence.append(connection.displayName) }
            }
        }
        // Apple's built-in device management joins as a source of its own
        // wherever a Business organization in scope carries the service —
        // automatically, because the service's existence is the whole
        // answer, and in every scope, because it belongs to the Apple
        // organization rather than to the connection picker. The service ID
        // maps to the organization exactly, so classification needs no
        // inference here.
        for org in context.abmOrgs where org.kind == .business {
            guard let service = (mdmServersByOrg[org.id] ?? []).first(where: \.isAppleManagement) else { continue }
            guard let fleet = await appleManagedFleet(for: org) else {
                context.unreadEvidence.append("Apple Device Management in \(org.name)")
                continue
            }
            context.appleManagedByOrg[org.id] = fleet
            context.connectionNames[org.id] = "Apple Device Management"
            context.connectionIDByServerUUID[Self.normalizedServiceID(service.id)] = org.id
            context.adeSerialsByConnection[org.id] = Set(fleet.keys)
        }
        return context
    }

    /// The built-in management fleet of one organization, read once per
    /// session. Empty both for an organization without the service and for
    /// one whose service has no enrolled devices.
    /// Nil when the read failed: not kept, so the next lookup tries again.
    private func appleManagedFleet(for org: ABMOrgContext) async -> [String: ABMManagedDevice]? {
        if let cached = appleManagedFleetCache[org.id] { return cached }
        guard let fleet = try? await org.client.appleManagedDevices() else { return nil }
        appleManagedFleetCache[org.id] = fleet
        return fleet
    }

    /// ADE serial membership for one connection, read once per session. The
    /// Jamf Pro walk doubles as the PreStage pickers' token map.
    /// Nil when the read failed: not kept, so the next lookup tries again.
    private func adeSerials(for connection: MDMConnection) async -> Set<String>? {
        if let cached = adeSerialsCache[connection.id] { return cached }
        var serials = Set<String>()
        switch connection.product {
        case .jamfPro:
            await loadADEInstances(for: connection)
            // loadADEInstances keeps only a read that succeeded
            guard let map = adeInstances[connection.id] else { return nil }
            serials = Set(map.keys)
        case .jamfSchool:
            if let school = makeJamfSchoolClient(for: connection) {
                guard let read = try? await school.adeSerials() else { return nil }
                serials = read
            }
        case .intune:
            // Graph v1.0 publishes no per-token device list, so Intune
            // contributes no membership; classification falls back to the
            // per-record enrollment inference there.
            break
        }
        adeSerialsCache[connection.id] = serials
        return serials
    }

    /// The Apple service IDs a Jamf Pro connection's ADE tokens carry, read
    /// once per session. Empty for the other products, which publish none.
    /// Nil when the read failed: not kept, so the next lookup tries again.
    private func adeServerUUIDs(for connection: MDMConnection) async -> Set<String>? {
        guard connection.product == .jamfPro else { return [] }
        if let cached = adeServerUUIDsCache[connection.id] { return cached }
        guard let client = makeJamfClient(for: connection) else { return [] }
        guard let raw = try? await client.adeServerUUIDs() else { return nil }
        let uuids = Set(raw.map(Self.normalizedServiceID))
        adeServerUUIDsCache[connection.id] = uuids
        return uuids
    }

    /// Apple and Jamf write the same service ID with and without dashes.
    nonisolated static func normalizedServiceID(_ id: String) -> String {
        id.uppercased().replacingOccurrences(of: "-", with: "")
    }

    /// The MDM connections a lookup reads, in configured order.
    private var mdmConnectionsInScope: [MDMConnection] {
        switch mdmScope {
        case .connection: selectedConnection.map { [$0] } ?? []
        case .allConnections: Self.dedupedByInstance(mdmConnections)
        }
    }

    /// Builds one connection's target: its client plus the per-server data a
    /// lookup consults per device, and on Jamf Pro the records for `serials`.
    /// Nil when the connection has no usable credentials, which reads as not
    /// configured.
    /// A read's result or its error, for a lookup's `async let` children.
    /// One return at the end (swiftlang/swift#93208).
    nonisolated private static func attempt<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async -> Result<Value, any Error> {
        let result: Result<Value, any Error>
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        return result
    }

    private func makeMDMTarget(for connection: MDMConnection, serials: [String]) async -> MDMTargetContext? {
        var target = MDMTargetContext(
            connectionID: connection.id,
            connectionName: connection.displayName,
            product: connection.product,
            consoleBaseURL: connection.normalizedBaseURL.isEmpty ? nil : connection.normalizedBaseURL
        )
        switch connection.product {
        case .jamfPro:
            guard let jamf = makeJamfClient(for: connection) else { return nil }
            target.proClient = jamf
            // Started together rather than one after another. All are
            // independent, and every one has to finish before the first row
            // is filled; one after another, each would add a round trip at
            // the head of every lookup.
            async let computerPrestages = try? jamf.prestages(family: .computer)
            async let mobileDevicePrestages = try? jamf.prestages(family: .mobileDevice)
            async let siteList = try? jamf.sites()
            async let computerScope = Self.attempt { try await jamf.prestageAssignments(family: .computer) }
            async let mobileScope = Self.attempt { try await jamf.prestageAssignments(family: .mobileDevice) }
            async let departmentList = try? jamf.departmentNames()
            async let buildingList = try? jamf.buildingNames()
            async let computers = jamf.computers(serials: serials)
            async let mobileDevices = jamf.mobileDevices(serials: serials)
            // Stored even when a read fails: an empty entry for this server
            // beats keeping an older one, and the keying per connection is
            // what stops one server's taxonomy from serving another's pickers.
            var taxonomy = ConnectionTaxonomy()
            taxonomy.computerPrestages = await computerPrestages ?? []
            taxonomy.mobilePrestages = await mobileDevicePrestages ?? []
            taxonomy.sites = await siteList ?? []
            taxonomyByConnection[connection.id] = taxonomy
            target.computerPrestageNames = Dictionary(taxonomy.computerPrestages.map { ($0.id, $0.displayName) }) { first, _ in first }
            target.mobilePrestageNames = Dictionary(taxonomy.mobilePrestages.map { ($0.id, $0.displayName) }) { first, _ in first }
            switch await computerScope {
            case .success(let scope): target.computerPrestageBySerial = scope
            case .failure(let error): target.computerScopeError = describe(error)
            }
            switch await mobileScope {
            case .success(let scope): target.mobilePrestageBySerial = scope
            case .failure(let error): target.mobileScopeError = describe(error)
            }
            target.departmentNames = await departmentList ?? [:]
            target.buildingNames = await buildingList ?? [:]
            target.siteNames = Dictionary(taxonomy.sites.map { ($0.id, $0.name) }) { first, _ in first }
            target.proComputers = await computers
            target.proMobileDevices = await mobileDevices
        case .jamfSchool:
            guard let school = makeJamfSchoolClient(for: connection) else {
                // A Keychain that couldn't be read shows in every row, not as "not configured".
                guard let failure = secretReadFailures[connection.id] else { return nil }
                target.schoolFailure = failure
                return target
            }
            target.schoolClient = school
            // The whole fleet in one request. Jamf School offers no
            // pagination and no per-device serial route worth using, and has
            // no request quota, so this is both simpler and cheaper than
            // asking device by device.
            async let locationList = try? school.locations()
            await target.readSchoolFleet()
            var taxonomy = ConnectionTaxonomy()
            taxonomy.locations = await locationList ?? []
            taxonomyByConnection[connection.id] = taxonomy
            target.schoolLocationNames = Dictionary(taxonomy.locations.map { ($0.id, $0.name) }) { first, _ in first }
            // Left until last: it reads one device out of the fleet above.
            target.schoolTimeZone = await jamfSchoolTimeZone(
                school: school,
                connectionID: connection.id,
                fleet: target.schoolFleet
            )
        case .intune:
            guard let intune = makeIntuneClient(for: connection) else { return nil }
            target.intuneClient = intune
            // One read for the tenant, however many serials are being looked
            // up. Graph pages at a thousand, so a few thousand devices cost a
            // handful of requests against a per-device cost of one each.
            await target.readIntuneFleet()
            taxonomyByConnection[connection.id] = ConnectionTaxonomy()
        }
        return target
    }

    /// The last lookup's target for a connection with its records read
    /// again, or nil when there is none to reuse — including when the
    /// connection's credentials changed since, which gives it a new client.
    /// Jamf School and Intune records come from the fleet read, so the
    /// fleet is what is read again there.
    private func refreshedMDMTarget(
        for connection: MDMConnection,
        serials: [String],
        prestageScopeChanged: Bool
    ) async -> MDMTargetContext? {
        guard var target = lookupTargets[connection.id] else { return nil }
        switch connection.product {
        case .jamfPro:
            guard let jamf = makeJamfClient(for: connection), jamf === target.proClient else { return nil }
            async let computers = jamf.computers(serials: serials)
            async let mobileDevices = jamf.mobileDevices(serials: serials)
            // Read again after a PreStage change, or when the lookup's read
            // failed. As in the lookup, a failed read is kept as the error:
            // the PreStage is unknown, never "None" (2.14.1).
            if prestageScopeChanged || target.computerScopeError != nil || target.mobileScopeError != nil {
                async let computerScope = Self.attempt { try await jamf.prestageAssignments(family: .computer) }
                async let mobileScope = Self.attempt { try await jamf.prestageAssignments(family: .mobileDevice) }
                switch await computerScope {
                case .success(let scope):
                    target.computerPrestageBySerial = scope
                    target.computerScopeError = nil
                case .failure(let error):
                    target.computerPrestageBySerial = [:]
                    target.computerScopeError = describe(error)
                }
                switch await mobileScope {
                case .success(let scope):
                    target.mobilePrestageBySerial = scope
                    target.mobileScopeError = nil
                case .failure(let error):
                    target.mobilePrestageBySerial = [:]
                    target.mobileScopeError = describe(error)
                }
            }
            target.proComputers = await computers
            target.proMobileDevices = await mobileDevices
        case .jamfSchool:
            guard let school = makeJamfSchoolClient(for: connection), school === target.schoolClient else { return nil }
            await target.readSchoolFleet()
        case .intune:
            guard let intune = makeIntuneClient(for: connection), intune === target.intuneClient else { return nil }
            await target.readIntuneFleet()
        }
        return target
    }

    /// The zone a Jamf School instance stamps its times in.
    ///
    /// Only the per-device endpoint names it, and it is the same for the whole
    /// instance, so it is read from one arbitrary device and then kept for the
    /// session. Nil leaves times to be read as local, which is right often
    /// enough and wrong only by an offset.
    private func jamfSchoolTimeZone(
        school: JamfSchoolClient,
        connectionID: UUID,
        fleet: [String: JamfSchoolDevice]
    ) async -> TimeZone? {
        if let cached = jamfSchoolTimeZones[connectionID] { return cached }
        guard let udid = fleet.values.first?.udid,
              let details = try? await school.deviceDetails(udid: udid),
              let zone = details.timeZone else { return nil }
        jamfSchoolTimeZones[connectionID] = zone
        return zone
    }

    /// Finds the device in whichever organization in scope holds it.
    ///
    /// A device belongs to one organization at a time, so the search stops at
    /// the first that reports it — with one exception: a device released from
    /// one organization and re-added to another is reported by both, so an
    /// active record is preferred over a released one. A failure is only
    /// reported when no organization found the device, since one unreachable
    /// organization should not hide a device another one holds.
    nonisolated private static func fetchABM(context: LookupContext, serial: String) async -> FetchState<ABMInfo> {
        guard !context.abmOrgs.isEmpty else { return .notConfigured }
        var released: ABMInfo?
        var failure: String?
        for org in context.abmOrgs {
            switch await fetchABM(org: org, serial: serial, readsCoverage: !context.skipsCoverage) {
            case .found(let info) where info.isReleased:
                // Kept in case no organization has it as an active device.
                if released == nil { released = info }
            case .found(let info):
                return .found(info)
            case .failed(let message):
                if failure == nil { failure = message }
            case .notFound, .pending, .notConfigured:
                continue
            }
        }
        if let released { return .found(released) }
        if let failure { return .failed(failure) }
        return .notFound
    }

    /// Reads one organization for one serial.
    nonisolated private static func fetchABM(org: ABMOrgContext, serial: String, readsCoverage: Bool = true) async -> FetchState<ABMInfo> {
        // A wanted snapshot that failed is reported as a failure rather than
        // worked around per device: two requests per serial against Apple's
        // per-minute limit turns a large lookup into a crawl, and the real
        // answer is that the organization could not be read.
        if org.snapshotFailed {
            return .failed("\(org.name) couldn’t be read.")
        }
        // With a snapshot in hand there is nothing to ask Apple: everything
        // except AppleCare coverage is already known, and that is read on
        // demand from the inspector.
        if let snapshot = org.snapshot {
            guard let device = snapshot.devices[serial.uppercased()] else { return .notFound }
            let serverID = snapshot.serverIDBySerial[serial.uppercased()]
            return .found(ABMInfo(
                device: device,
                orgID: org.id,
                orgName: org.name,
                mdmServerID: serverID,
                mdmServerName: serverID.map { org.mdmServerNames[$0] ?? $0 },
                coverage: [],
                coverageLoaded: false,
                assignmentUnknown: snapshot.unknownAssignments.contains(serial.uppercased()),
                readAt: snapshot.capturedAt
            ))
        }
        if let failure = org.devicesFailure { return .failed(failure) }
        // Each result is kept in a local and returned once, after the reads
        // (swiftlang/swift#93208: this runs in a task-group child).
        let found: ABMDevice?
        var failure: String?
        if let devices = org.devices {
            found = devices[serial.uppercased()]
        } else {
            do {
                found = try await org.client.device(serial: serial)
            } catch {
                found = nil
                failure = describe(error)
            }
        }
        var state: FetchState<ABMInfo> = .notFound
        if let failure {
            state = .failed(failure)
        } else if let device = found {
            // A failed coverage read is left for the inspector, which reads
            // it again and shows the error; a failed server read is an
            // unknown assignment, never "unassigned".
            let coverage = readsCoverage ? try? await org.client.appleCareCoverage(serial: serial) : nil
            var serverID: String?
            var assignmentUnknown = false
            do {
                serverID = try await org.client.assignedServerID(serial: serial)
            } catch {
                assignmentUnknown = true
            }
            state = .found(ABMInfo(
                device: device,
                orgID: org.id,
                orgName: org.name,
                mdmServerID: serverID,
                mdmServerName: serverID.map { org.mdmServerNames[$0] ?? $0 },
                coverage: coverage ?? [],
                coverageLoaded: coverage != nil,
                assignmentUnknown: assignmentUnknown,
                readAt: org.readAt
            ))
        }
        return state
    }

    /// Builds the Jamf side of a report from the Jamf School fleet already in
    /// hand. Nothing is requested here: the whole instance was read once when
    /// the context was made.
    ///
    /// Passcode state is absent, because it is not on the list endpoint. It is
    /// read per device when one is selected, the same way AppleCare coverage
    /// is on the Apple side.
    nonisolated private static func fetchJamfSchool(target: MDMTargetContext, serial: String) -> FetchState<ManagedDeviceInfo> {
        if let failure = target.schoolFailure { return .failed(failure) }
        guard let device = target.schoolFleet[serial.uppercased()] else { return .notFound }
        return .found(ManagedDeviceInfo(
            recordID: device.udid,
            connectionID: target.connectionID,
            kind: device.kind,
            udid: device.udid,
            name: device.name,
            assetTag: device.assetTag?.isEmpty == false ? device.assetTag : nil,
            enrolledViaADE: device.enrollType.map { $0 == "dep" },
            enrollmentMethod: device.enrollType?.isEmpty == false ? device.enrollType : nil,
            osVersion: device.osVersion?.isEmpty == false ? device.osVersion : nil,
            osName: device.osPrefix?.isEmpty == false ? device.osPrefix : nil,
            lastContact: DateFormatting.isoFromInstanceLocal(
                device.lastCheckin,
                timeZone: target.schoolTimeZone
            ),
            // Jamf School reports the Apple ADE profile rather than a Jamf
            // PreStage. It fills the same column, under its own name. The
            // profile has no identifier, so its name serves as one; that is
            // only used to group the filter menu, never sent anywhere.
            prestageID: device.depProfile?.isEmpty == false ? device.depProfile : nil,
            prestageName: device.depProfile?.isEmpty == false ? device.depProfile : nil,
            // The console addresses a device by its UDID, which is also what
            // its API keys on, so the link needs nothing the lookup does not
            // already have.
            webURL: target.consoleBaseURL.flatMap { JamfWebLink.schoolDevice(udid: device.udid, base: $0) },
            locationID: device.locationID,
            locationName: device.locationID.map { target.schoolLocationNames[$0] ?? "Location \($0)" },
            isManaged: device.isManaged,
            isSupervised: device.isSupervised
        ))
    }

    /// Builds the MDM side of a report from the Intune fleet already in hand.
    /// Nothing is requested here: the tenant was read once when the context
    /// was made.
    ///
    /// No UDID and no management ID: Graph populates `udid` only on a
    /// single-device request, and every Intune action is addressed by the
    /// managed device ID instead, so neither is needed.
    nonisolated private static func fetchIntune(target: MDMTargetContext, serial: String) -> FetchState<ManagedDeviceInfo> {
        if let failure = target.intuneFailure { return .failed(failure) }
        guard let device = target.intuneFleet[serial.uppercased()] else { return .notFound }
        return .found(intuneInfo(device, target: target))
    }

    /// One Intune record as Checkpoint shows it.
    nonisolated private static func intuneInfo(_ device: Graph.ManagedDevice, target: MDMTargetContext) -> ManagedDeviceInfo {
        let kind = DeviceKind(device.kind)
        return ManagedDeviceInfo(
            recordID: device.id,
            connectionID: target.connectionID,
            kind: kind,
            name: device.deviceName,
            enrolledViaADE: device.enrolledViaADE,
            enrollmentMethod: device.deviceEnrollmentType,
            // One flag, three meanings, so it is routed to the row that
            // says what it actually measures. On a computer it is FileVault
            // (or BitLocker), as a bare boolean the encryption state reads as
            // its fallback. On an iPhone or iPad it is data protection, which
            // iOS enables exactly when a passcode is set, so it fills the
            // same Passcode row the Jamf products fill. On any other mobile
            // platform it is storage encryption and is shown as that.
            encryption: kind == .mobileDevice && device.isApplePlatform ? nil : device.isEncrypted.map {
                DiskEncryptionState(
                    fileVaultEnabled: $0,
                    bootPartitionState: nil,
                    bootPartitionPercent: nil,
                    recoveryKeyValidity: nil
                )
            },
            security: kind == .mobileDevice && device.isApplePlatform ? device.isEncrypted.map {
                MobileSecurityState(
                    passcodePresent: $0,
                    passcodeCompliant: nil,
                    passcodeCompliantWithProfile: nil
                )
            } : nil,
            osVersion: device.osVersion?.isEmpty == false ? device.osVersion : nil,
            osName: device.operatingSystem?.isEmpty == false ? device.operatingSystem : nil,
            lastEnrolledDate: device.enrolledDateTime,
            // Intune reports one sync time and nothing that separates a
            // check-in from an inventory report, so it fills the contact
            // column and the other two are hidden by capability.
            lastContact: device.lastSyncDateTime,
            mdmProfileExpiration: device.managementCertificateExpirationDate,
            // The Intune console addresses a device by the same managed device
            // ID every action uses, so the link needs nothing extra.
            webURL: device.consoleURL,
            isManaged: device.isManaged,
            isSupervised: device.isSupervised,
            complianceSummary: device.complianceSummary
        )
    }

    /// Every connection in scope's record for one serial, in configured
    /// order. Nothing is requested here: each connection's records were read
    /// when the context was made.
    nonisolated private static func fetchMDMStates(
        context: LookupContext,
        serial: String
    ) -> [(connectionID: UUID, state: FetchState<ManagedDeviceInfo>)] {
        // Each connection's record, then its further records with the
        // serial, if any (JTKit 2.1.0).
        var states = context.mdmTargets.flatMap { target in
            [(connectionID: target.connectionID, state: fetchMDM(target: target, serial: serial))]
                + fetchOtherRecords(target: target, serial: serial).map {
                    (connectionID: target.connectionID, state: FetchState<ManagedDeviceInfo>.found($0))
                }
        }
        // Apple's built-in management contributes a record like any other
        // source, in every scope. It has no MDM record to act on: its
        // commands go through Apple Business (`AppleCommands`).
        for (orgID, fleet) in context.appleManagedByOrg {
            guard let device = fleet[serial.uppercased()] else { continue }
            states.append((orgID, .found(ManagedDeviceInfo(
                recordID: device.id,
                connectionID: orgID,
                managedByApple: true,
                kind: device.kind,
                name: device.deviceName,
                // Enrollment into the built-in service only happens through
                // Apple's own assignment, so membership is the method.
                enrolledViaADE: true,
                isManaged: true
            ))))
        }
        return states
    }

    /// Chooses a device's working record and classifies the rest.
    ///
    /// The assigned connection is identified without configuration: Apple
    /// assigns a device to one service, and the token syncing that service
    /// holds exactly the assigned devices, so ADE membership names it — with
    /// Jamf Pro's token identities as a second witness. Enrollment method
    /// says how a record got there, never whether the device is still there:
    /// a stale record keeps the method it enrolled with, which is why
    /// activity breaks the ties and an unsettled case says so instead of
    /// guessing.
    nonisolated private static func resolveRecords(
        serial: String,
        abm: FetchState<ABMInfo>,
        states: [(connectionID: UUID, state: FetchState<ManagedDeviceInfo>)],
        context: LookupContext
    ) -> (mdm: FetchState<ManagedDeviceInfo>, others: [ManagedDeviceInfo], verdict: MDMVerdict?, unread: [String]) {
        let records = states.compactMap(\.state.value)
        guard !records.isEmpty else {
            // No record anywhere. A failure outranks not-found, because "no
            // record" must not be claimed while a connection went unread.
            let unread = context.readsAllConnections
                ? states.filter { if case .failed = $0.state { true } else { false } }
                    .map { context.connectionNames[$0.connectionID] ?? "another connection" }
                : []
            for (_, state) in states { if case .failed = state { return (state, [], nil, unread) } }
            for (_, state) in states { if case .notFound = state { return (state, [], nil, []) } }
            return (states.first?.state ?? .notConfigured, [], nil, [])
        }
        // The connections whose read failed for this device: a record there
        // may exist, so what the others hold is no complete answer.
        let failed = states.filter { if case .failed = $0.state { return true } else { return false } }
        guard context.readsAllConnections else {
            // One connection in scope: its record stays the row's record, and
            // Apple's built-in management fills in only where the connection
            // has none — it belongs to the organization, so hiding it behind
            // a connection choice would misreport a managed device as
            // recordless. No verdicts here; findings are the combined
            // lookup's job.
            // A failed read of the connection itself is shown as the failure,
            // never answered by Apple's record in its place.
            if let failure = failed.first { return (failure.state, [], nil, []) }
            // Several records on the connection: the one heard from last is
            // the row's, the others are listed beside it.
            let own = records.filter { !$0.managedByApple }.sorted {
                (recency($0) ?? .distantPast) > (recency($1) ?? .distantPast)
            }
            let primary = own.first ?? records[0]
            return (.found(primary), own.filter { $0.key != primary.key }, nil, [])
        }

        let name = { (id: UUID?) in id.flatMap { context.connectionNames[$0] } ?? "another connection" }
        let upper = serial.uppercased()
        // The connection Apple's assignment points at. The assigned service's
        // identity is current and exact where a token publishes it, so it is
        // consulted first; token membership can lag a reassignment, so it is
        // the fallback, walked in configured order to stay deterministic.
        let expectedID = expectedConnection(
            serial: upper,
            assignedServerID: abm.value?.mdmServerID,
            connections: context.mdmTargets.map(\.connectionID),
            adeSerials: context.adeSerialsByConnection,
            serverUUIDs: context.serverUUIDsByConnection,
            connectionByServerUUID: context.connectionIDByServerUUID
        )

        let resolved = resolve(records, abm: abm.value, expectedID: expectedID, name: name)
        let unread = failed.map { name($0.connectionID) }
        return (.found(resolved.primary), resolved.others,
                settled(resolved.verdict, unreadEvidence: context.unreadEvidence, unreadRecords: unread), unread)
    }

    /// The connection Apple's assignment points at: the one whose token
    /// carries the assigned service, else the first (in configured order)
    /// whose ADE list holds the serial. A connection whose token identities
    /// were read and don't include the assigned service is skipped in that
    /// fallback: it is known not to be the assigned one, and its list can
    /// still hold the serial after a move to another service (Jamf School,
    /// Intune or one outside Checkpoint), which would read as a mismatch.
    nonisolated static func expectedConnection(
        serial upper: String,
        assignedServerID: String?,
        connections: [UUID],
        adeSerials: [UUID: Set<String>],
        serverUUIDs: [UUID: Set<String>],
        connectionByServerUUID: [String: UUID]
    ) -> UUID? {
        let assigned = assignedServerID.map(normalizedServiceID)
        if let assigned, let id = connectionByServerUUID[assigned] { return id }
        return connections.first { id in
            guard adeSerials[id]?.contains(upper) == true else { return false }
            if let assigned, let tokens = serverUUIDs[id], !tokens.isEmpty, !tokens.contains(assigned) {
                return false
            }
            return true
        }
    }

    /// A mismatch or stale finding rests on the ADE tokens and Apple's
    /// built-in management. When one of those couldn't be read, it is
    /// unverified instead, so Remove Stale Records never acts on it.
    ///
    /// `unreadRecords` names the connections whose read of the device itself
    /// failed: a record there may exist, so "consistent" is unverified too.
    nonisolated static func settled(_ verdict: MDMVerdict?, unreadEvidence: [String],
                                    unreadRecords: [String] = []) -> MDMVerdict? {
        let unread = unreadRecords + unreadEvidence.filter { !unreadRecords.contains($0) }
        guard !unread.isEmpty else { return verdict }
        let reason = "Couldn’t read \(unread.formatted(.list(type: .and))), so this can’t be settled"
        switch verdict {
        case .assignedElsewhere, .staleElsewhere:
            return .unverified(reason)
        case .consistent where !unreadRecords.isEmpty:
            return .unverified(reason)
        case .waitingInSetup where !unreadRecords.isEmpty:
            // Jamf Pro says so itself, so the finding stands; that the rest
            // is consistent isn't known.
            return .waitingInSetupUnverified(reason)
        default:
            return verdict
        }
    }

    /// Picks the working record among a device's records and classifies the
    /// rest. `others` is exactly what a stale finding names and what Remove
    /// Stale Records removes.
    nonisolated static func resolve(
        _ records: [ManagedDeviceInfo],
        abm: ABMInfo?,
        expectedID: UUID?,
        name: (UUID?) -> String
    ) -> (primary: ManagedDeviceInfo, others: [ManagedDeviceInfo], verdict: MDMVerdict?) {
        let live = records.filter { $0.isManaged != false }
        let mostRecentFirst = records.sorted {
            (recency($0) ?? .distantPast) > (recency($1) ?? .distantPast)
        }

        // The working record: the assigned connection's most recent, else
        // the most recent live one, else the most recently heard from.
        let primary = mostRecentFirst.first { $0.connectionID == expectedID }
            ?? mostRecentFirst.first { $0.isManaged != false }
            ?? mostRecentFirst[0]
        let others = mostRecentFirst.filter { $0.key != primary.key }

        var verdict = classify(
            abm: abm,
            primary: primary,
            others: others,
            live: live,
            expectedID: expectedID,
            name: name
        )
        // Apple and the MDM agree, yet the device hasn't left Setup
        // Assistant. Unknown (nil) is no finding.
        if verdict == .consistent && primary.awaitingConfiguration == true {
            verdict = .waitingInSetup
        }
        return (primary, others, verdict)
    }

    /// When a record was last heard from: its last contact, check-in or
    /// inventory report, whichever is known. Nil for "never" (the epoch).
    nonisolated static func recency(_ record: ManagedDeviceInfo) -> Date? {
        DateFormatting.plausibleDate(record.lastContact)
            ?? DateFormatting.plausibleDate(record.lastContactTime)
            ?? DateFormatting.plausibleDate(record.reportDate)
    }

    /// Whether a record beside the working one is shown to be stale: its
    /// device is no longer managed there, or it was last heard from before
    /// the working record. Enrollment method is no evidence either way, and
    /// a record without a known date can't be compared, so it isn't stale.
    nonisolated static func isStale(_ record: ManagedDeviceInfo, beside primary: ManagedDeviceInfo) -> Bool {
        // Apple's built-in management can't be removed by API, so it is
        // never called stale.
        if record.managedByApple { return false }
        if record.isManaged == false { return true }
        guard primary.isManaged != false,
              let seen = recency(record), let primarySeen = recency(primary) else { return false }
        return seen < primarySeen
    }

    /// The verdict for one device. A stale finding names exactly the records
    /// beside the working one (`others`), which is what Remove Stale Records
    /// removes, and only when every one of them is shown to be stale.
    nonisolated static func classify(
        abm: ABMInfo?,
        primary: ManagedDeviceInfo,
        others: [ManagedDeviceInfo],
        live: [ManagedDeviceInfo],
        expectedID: UUID?,
        name: (UUID?) -> String
    ) -> MDMVerdict? {
        let records = [primary] + others
        // Records on the working record's own connection are a fact about
        // that connection, never stale: the stale rule weighs only the
        // records on other connections.
        let elsewhere = others.filter { $0.connectionID != primary.connectionID }
        let sameConnection = others.count - elsewhere.count
        // Outside every configured Apple organization: neutral, not a
        // finding. The Apple column and its filter already make it visible.
        guard let abm, !abm.isReleased else {
            return abm == nil ? nil : .unassignedWithRecords
        }
        // A failed server read is never "unassigned".
        if abm.assignmentUnknown { return .unverified("Apple’s assignment couldn’t be read") }
        guard abm.mdmServerID != nil else { return .unassignedWithRecords }

        // Connection names, each once, in the records' order.
        func names(_ list: [ManagedDeviceInfo]) -> [String] {
            var seen = Set<String>()
            return list.map { name($0.connectionID) }.filter { seen.insert($0).inserted }
        }
        if let expectedID {
            guard primary.connectionID == expectedID else {
                return .assignedElsewhere(
                    expected: name(expectedID),
                    actual: names(records)
                )
            }
            guard !elsewhere.isEmpty else {
                return sameConnection > 0 ? .moreThanOneRecord(on: name(primary.connectionID)) : .consistent
            }
            if elsewhere.allSatisfy({ isStale($0, beside: primary) }) {
                return .staleElsewhere(stale: names(elsewhere))
            }
            // A record over there was heard from more recently than the
            // assigned one: the device may genuinely live there.
            if elsewhere.contains(where: { record in
                record.isManaged != false
                    && (Self.recency(record) ?? .distantPast) > (Self.recency(primary) ?? .distantFuture)
            }) {
                return .unverified("Records on \(name(expectedID)) and elsewhere both look active")
            }
            return .unverified("Records on \(names(records).formatted(.list(type: .and))); their activity can’t settle which is current")
        }

        // Assigned, but to a service no configured connection's tokens
        // cover — an Intune tenant, or a server outside Checkpoint. An
        // active ADE-enrolled record can only exist on the assigned service,
        // so a sole one vouches for itself. Beside other records it is the
        // working one only if it is also the most recent, and they are stale
        // only on the evidence of activity or managed state.
        // The working record's own connection counts once: its further
        // records are a duplicate there, not a second service.
        let adeLive = live.filter { record in
            record.enrolledViaADE == true
                && (record.key == primary.key || record.connectionID != primary.connectionID)
        }
        // Only the working record's connection holds records: whatever the
        // assignment can confirm, the finding is its duplicate.
        if elsewhere.isEmpty, sameConnection > 0 { return .moreThanOneRecord(on: name(primary.connectionID)) }
        if others.isEmpty, adeLive.count == 1 { return .consistent }
        if adeLive.count == 1, adeLive[0].key == primary.key,
           !elsewhere.isEmpty, elsewhere.allSatisfy({ isStale($0, beside: primary) }) {
            return .staleElsewhere(stale: names(elsewhere))
        }
        let service = abm.mdmServerName ?? "a device management service"
        if others.isEmpty {
            return .unverified("Assigned to \(service); the record’s enrollment can’t confirm it")
        }
        return .unverified("Records on \(names(records).formatted(.list(type: .and))); the assignment can’t settle which is current")
    }

    /// One connection's record for one serial, from what the context read.
    nonisolated private static func fetchMDM(target: MDMTargetContext, serial: String) -> FetchState<ManagedDeviceInfo> {
        if target.schoolClient != nil || target.schoolFailure != nil {
            return fetchJamfSchool(target: target, serial: serial)
        }
        if target.intuneClient != nil {
            return fetchIntune(target: target, serial: serial)
        }
        guard target.proClient != nil else { return .notConfigured }
        let upper = serial.uppercased()
        // A computer record wins. A failed read is reported rather than
        // passed over, so a serial is only called absent once both reads
        // have answered.
        if let failure = target.proComputers.failures[upper] { return .failed(failure) }
        if let record = target.proComputers.records[upper] {
            return .found(proComputerInfo(record, target: target, serial: serial))
        }
        if let failure = target.proMobileDevices.failures[upper] { return .failed(failure) }
        if let record = target.proMobileDevices.records[upper] {
            return .found(proMobileDeviceInfo(record, target: target, serial: serial))
        }
        return .notFound
    }

    /// Further records with the serial on the same connection, beside the
    /// one `fetchMDM` returns: Jamf Pro's other records with the serial
    /// (a replaced logic board) and Intune's older enrollments. Jamf School
    /// keys its devices by UDID and reports one per serial.
    nonisolated private static func fetchOtherRecords(target: MDMTargetContext, serial: String) -> [ManagedDeviceInfo] {
        let upper = serial.uppercased()
        if target.intuneClient != nil, target.intuneFailure == nil {
            return (target.intuneOtherRecords[upper] ?? []).map { intuneInfo($0, target: target) }
        }
        guard target.proClient != nil else { return [] }
        return (target.proComputers.otherRecords[upper] ?? []).map { proComputerInfo($0, target: target, serial: serial) }
            + (target.proMobileDevices.otherRecords[upper] ?? []).map { proMobileDeviceInfo($0, target: target, serial: serial) }
    }

    /// One Jamf Pro computer record as Checkpoint shows it.
    nonisolated private static func proComputerInfo(_ record: JamfComputerRecord, target: MDMTargetContext,
                                                    serial: String) -> ManagedDeviceInfo {
        let prestageID = target.computerPrestageBySerial[serial]
        let webURL = target.consoleBaseURL.flatMap { JamfWebLink.computer(id: record.id, base: $0) }
        return ManagedDeviceInfo(
            recordID: record.id,
            connectionID: target.connectionID,
            kind: .computer,
            udid: record.udid,
            managementID: record.managementID,
            name: record.name,
            siteID: record.siteID,
            siteName: record.siteName,
            department: record.departmentID.flatMap { target.departmentNames[$0] },
            building: record.buildingID.flatMap { target.buildingNames[$0] },
            room: record.room,
            assetTag: record.assetTag?.isEmpty == false ? record.assetTag : nil,
            enrolledViaADE: record.enrolledViaADE,
            enrollmentMethod: record.enrollmentMethod,
            encryption: record.encryption,
            osVersion: record.osVersion,
            osBuild: record.osBuild,
            lastEnrolledDate: record.lastEnrolledDate,
            reportDate: record.reportDate,
            lastContactTime: record.lastContactTime,
            lastContact: record.lastContact,
            mdmProfileExpiration: record.mdmProfileExpiration,
            prestageID: prestageID,
            prestageName: prestageID.map { target.computerPrestageNames[$0] ?? "PreStage \($0)" },
            webURL: webURL,
            isManaged: record.isManaged,
            isSupervised: record.isSupervised,
            awaitingConfiguration: record.awaitingConfiguration,
            lockdownModeEnabled: record.lockdownModeEnabled,
            prestageReadError: target.computerScopeError
        )
    }

    /// One Jamf Pro mobile device record as Checkpoint shows it.
    nonisolated private static func proMobileDeviceInfo(_ record: JamfMobileDeviceRecord, target: MDMTargetContext,
                                                        serial: String) -> ManagedDeviceInfo {
        let prestageID = target.mobilePrestageBySerial[serial]
        let webURL = target.consoleBaseURL.flatMap { JamfWebLink.mobileDevice(id: record.id, base: $0) }
        return ManagedDeviceInfo(
            recordID: record.id,
            connectionID: target.connectionID,
            kind: .mobileDevice,
            udid: record.udid,
            managementID: record.managementID,
            name: record.name,
            siteID: record.siteID,
            siteName: record.siteID.flatMap { $0 == "-1" ? nil : target.siteNames[$0] ?? "Site \($0)" },
            department: record.departmentID.flatMap { target.departmentNames[$0] },
            building: record.buildingID.flatMap { target.buildingNames[$0] },
            room: record.room,
            assetTag: record.assetTag?.isEmpty == false ? record.assetTag : nil,
            enrolledViaADE: record.enrolledViaADE,
            enrollmentMethod: record.enrollmentMethod,
            security: record.security,
            osVersion: record.osVersion,
            osBuild: record.osBuild,
            lastEnrolledDate: record.lastEnrolledDate,
            reportDate: record.lastInventoryDate,
            lastContactTime: nil,
            lastContact: record.lastContactTime,
            mdmProfileExpiration: record.mdmProfileExpiration,
            prestageID: prestageID,
            prestageName: prestageID.map { target.mobilePrestageNames[$0] ?? "PreStage \($0)" },
            webURL: webURL,
            isManaged: record.isManaged,
            isSupervised: record.isSupervised,
            awaitingConfiguration: record.awaitingConfiguration,
            lockdownModeEnabled: record.lockdownModeEnabled,
            returnToServiceEnabled: record.returnToServiceEnabled,
            lostModeEnabled: record.lostModeEnabled,
            prestageReadError: target.mobileScopeError
        )
    }

}
