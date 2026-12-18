import Foundation
import JTKit

// Apple Business and Apple School Manager on JTKit: the
// sign-in, client, limit, paging, errors, records and writes are JTKit's
// `ABM`. What stays here is Checkpoint's wording of the records (summaries,
// statuses, the Activation Lock lines) and a thin client with the calls the
// app already makes.

typealias ABMDevice = ABM.OrgDevice
typealias AppleCareCoverage = ABM.AppleCareCoverage
typealias ABMActivationLock = ABM.ActivationLock
typealias MDMServer = ABM.MDMServer
typealias ABMManagedDevice = ABM.ManagedDevice
typealias ABMManagedDeviceDetail = ABM.ManagedDeviceDetail
typealias ABMAuditEvent = ABM.AuditEvent
typealias ABMAuditPage = ABM.AuditPage
typealias ABMSnapshot = ABM.Snapshot
typealias ABMSnapshotProgress = ABM.SnapshotProgress

extension ABM.OrgDevice {
    /// The IMEI list as one value, nil when Apple sends none — it sends an
    /// empty array rather than omitting the field.
    nonisolated var imeiDisplay: String? {
        guard let imei, !imei.isEmpty else { return nil }
        return imei.joined(separator: ", ")
    }

    /// How a finished migration should be described, or nil when none has been
    /// requested. Apple reports a canceled migration with the same FAILED
    /// status as an unsuccessful one, so neither is called a failure here.
    nonisolated var migrationOutcome: String? {
        switch mdmMigrationStatus?.uppercased() {
        case "SUCCESS": "Migrated"
        case "FAILED": "Not migrated"
        case .some(let status) where !status.isEmpty: status.capitalized
        default: nil
        }
    }
}

extension ABM.ManagedDevice {
    nonisolated var kind: DeviceKind { isMac ? .computer : .mobileDevice }
}

extension ABM.AppleCareCoverage {
    /// Apple reports non-active coverage as INACTIVE; show "Expired" once the
    /// end date has passed, which is what that almost always means.
    nonisolated var displayStatus: String {
        if isActive { return "Active" }
        if hasExpired() { return "Expired" }
        return status?.capitalized ?? "—"
    }
}

extension ABM.ActivationLock {
    /// Enabled or disabled, as the FileVault and passcode rows word an
    /// on-or-off state. The kind of lock goes in `detail`, so the first word
    /// is always the answer.
    nonisolated var summary: String {
        isLocked ? "Enabled" : "Disabled"
    }

    /// The lock type and what it means for clearing the lock. Worded so that
    /// neither line suggests Checkpoint holds the bypass code: it is escrowed
    /// with Apple and the MDM, and Checkpoint neither reads nor stores it.
    nonisolated var detail: String? {
        guard isLocked else { return nil }
        switch lockType?.uppercased() {
        case "MDM": return "MDM lock. A bypass code is escrowed, so clearing it doesn’t need the owner."
        case "USER": return "User lock. Clearing it needs the owner’s Apple Account."
        default: return nil
        }
    }
}

extension ABM.AuditEvent {
    /// One sentence, in the app's own voice. The payload names the server or
    /// source where the event carries one; the type alone still reads as a
    /// sentence when it does not.
    nonisolated var summary: String {
        switch type?.uppercased() {
        case "DEVICE_ADDED_TO_ORG":
            switch purchaseSourceType?.uppercased() {
            case "RESELLER": "Added from a reseller"
            case "APPLE": "Added from Apple"
            case "MANUALLY_ADDED": "Added manually"
            default: "Added to the organization"
            }
        case "DEVICE_ASSIGNED_TO_SERVER":
            targetServerName.map { "Assigned to \($0)" } ?? "Assigned to a device management service"
        case "DEVICE_UNASSIGNED_FROM_SERVER":
            sourceServerName.map { "Unassigned from \($0)" } ?? "Unassigned from its device management service"
        case "DEVICE_REMOVED_FROM_ORG":
            releaseEntityType?.uppercased() == "RESELLER"
                ? "Released by the reseller" : "Released from the organization"
        case "DEVICE_IS_ERASED": "Erased"
        case "SUBJECT_HAS_APPLECARE_PURCHASE_ADDED": "AppleCare coverage added"
        case "SUBJECT_HAS_APPLECARE_PURCHASE_REMOVED": "AppleCare coverage removed"
        case "SUBJECT_HAS_ICLOUD_STORAGE_PURCHASE_ADDED": "iCloud storage added"
        case "SUBJECT_HAS_ICLOUD_STORAGE_PURCHASE_REMOVED": "iCloud storage removed"
        case "WEBHOOK_CREATED": "Webhook created"
        case "WEBHOOK_UPDATED": "Webhook updated"
        case "WEBHOOK_DELETED": "Webhook deleted"
        case "ROLE_CREATED": "Role created"
        case "ROLE_UPDATED": "Role updated"
        case "IDP_CREATED": "Identity provider created"
        case "IDP_UPDATED": "Identity provider updated"
        case "IDP_DELETED": "Identity provider deleted"
        case "EXTERNAL_ACCOUNT_INVITED": "External account invited"
        default:
            // a type Checkpoint doesn't know yet still reads as words
            Self.readable(type) ?? "Event"
        }
    }

    /// Apple's category in words, e.g. "Access management"; nil when Apple
    /// sent none. Categories from Apple Business API 2.7 and 2.8 included;
    /// one added later reads as its words.
    nonisolated var categoryName: String? {
        switch category?.uppercased() {
        case nil, "": nil
        case "ORGANIZATION": "Organization"
        case "ACCOUNT_ACTIVITY": "Account activity"
        case "DEVICE_INVENTORY": "Device inventory"
        case "PURCHASING": "Purchasing"
        case "DEVICE_MANAGEMENT": "Device management"
        case "ACCESS_MANAGEMENT": "Access management"
        case "WEBHOOK_ACTIVITY": "Webhook activity"
        default: Self.readable(category)
        }
    }

    /// What the event changed, in words, e.g. "Identity provider"; nil when
    /// Apple sent none.
    nonisolated var subjectTypeName: String? {
        switch subjectType?.uppercased() {
        case nil, "": nil
        case "ORGANIZATION": "Organization"
        case "USER": "User"
        case "LOCATION": "Location"
        case "DEVICE": "Device"
        case "COLLECTION": "Collection"
        case "DEVICE_MANAGEMENT_SETTING": "Device management setting"
        case "SUBSCRIPTION": "Subscription"
        case "DOMAIN": "Domain"
        case "API_USER": "API account"
        case "ROLE": "Role"
        case "IDP": "Identity provider"
        case "INVITATION": "Invitation"
        case "WEBHOOK": "Webhook"
        default: Self.readable(subjectType)
        }
    }

    /// The category, and the subject type when it isn't the device itself,
    /// for the history row: "Access management · Role".
    nonisolated var context: String? {
        let subject = subjectType?.uppercased() == "DEVICE" ? nil : subjectTypeName
        let parts = [categoryName, subject].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// An uppercase identifier as a sentence: "ROLE_UPDATED" → "Role
    /// updated", keeping the abbreviations Apple uses ("API", "MDM",
    /// "iCloud", "identity provider" for IDP). Nil for nothing.
    nonisolated static func readable(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let words = raw.split(whereSeparator: { $0 == "_" || $0 == " " }).map { word -> String in
            switch word.uppercased() {
            case "API", "MDM", "DEP", "OS": word.uppercased()
            case "ICLOUD": "iCloud"
            case "IDP": "identity provider"
            default: word.lowercased()
            }
        }
        let text = words.joined(separator: " ")
        // "iCloud" keeps its lowercase i at the start of a sentence, as Apple writes it
        guard !text.hasPrefix("iCloud") else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension ABM.Snapshot {
    /// Order numbers present in the organization, most devices first.
    nonisolated var orders: [(number: String, count: Int)] {
        var counts: [String: Int] = [:]
        for device in devices.values {
            guard let order = device.orderNumber?.trimmingCharacters(in: .whitespaces), !order.isEmpty else { continue }
            counts[order, default: 0] += 1
        }
        return counts
            .map { (number: $0.key, count: $0.value) }
            // Count descending, then number ascending: the swapped members in
            // the right-hand tuple are what flip the second comparison.
            .sorted { ($0.count, $1.number) > ($1.count, $0.number) }
    }

    /// Trimmed comparison, matching how `orders` counts them.
    nonisolated func serials(inOrder order: String) -> [String] {
        devices.values
            .filter { $0.orderNumber?.trimmingCharacters(in: .whitespaces) == order }
            .map(\.serialNumber)
            .sorted()
    }
}

extension AppleOrgKind {
    nonisolated var service: ABM.Service {
        switch self {
        case .business: .business
        case .school: .school
        }
    }
}

/// Where the Apple client gets the time and how it waits. Tests pass a
/// virtual clock, so the 60 s window and the 5, 15 and 45 s waits take no
/// real time.
nonisolated struct ABMClock: Sendable {
    var now: @Sendable () -> Date
    var sleep: @Sendable (Double) async throws -> Void

    static let live = ABMClock(now: { Date() }, sleep: { try await Task.sleep(for: .seconds($0)) })
}

/// Checkpoint's calls on JTKit's Apple client, one per organization.
nonisolated final class ABMClient: Sendable {
    typealias ActivityType = ABM.ActivityType

    static let maximumMigrationDeadline = ABM.maximumMigrationDeadline

    let client: ABM.Client
    /// Refuses every write under tests (a second check after the model's).
    let writeGuard: ActionGuard
    /// Refuses every device command under tests (a second check after the
    /// model's; JTKit refuses it a third time).
    let commandGuard: ActionGuard

    /// - Parameter privateKey: read at each sign-in, so a new key is used at once.
    init(
        clientID: String,
        keyID: String,
        privateKey: @escaping @Sendable () throws -> String,
        kind: AppleOrgKind = .business,
        connectionName: String = "",
        log: ActivityLog? = nil,
        session: URLSession = .shared,
        clock: ABMClock = .live,
        rateLimit: RateLimit? = ABM.rateLimit,
        writeGuard: ActionGuard = .off,
        commandGuard: ActionGuard = .off,
        commandsUnderTests: TestRun.CommandPolicy = .refusedUnderTests(log: .commands),
        waits: RequestWaits? = nil
    ) {
        self.writeGuard = writeGuard
        self.commandGuard = commandGuard
        var recorder = ABM.recorder(kind.service, session: session, log: log, connection: connectionName)
        recorder.waits = waits
        let tokens = ABM.TokenProvider(service: kind.service, clientID: clientID, keyID: keyID, privateKey: privateKey,
                                   recorder: recorder, now: clock.now)
        let sleep = clock.sleep
        client = ABM.Client(service: kind.service, tokens: tokens, recorder: recorder, rateLimit: rateLimit,
                            sleep: { try await sleep(Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
                            now: clock.now,
                            // JTKit's own refusal under tests, independent of
                            // `commandGuard`: it detects tests itself, exempts
                            // only a demo network's session, and is `.allowed`
                            // only when a unit test on a mock server says so
                            commandsUnderTests: commandsUnderTests)
    }

    convenience init(clientID: String, keyID: String, privateKeyPEM: String, kind: AppleOrgKind = .business,
                     connectionName: String = "", log: ActivityLog? = nil, session: URLSession = .shared,
                     clock: ABMClock = .live) {
        self.init(clientID: clientID, keyID: keyID, privateKey: { privateKeyPEM }, kind: kind,
                  connectionName: connectionName, log: log, session: session, clock: clock)
    }

    func device(serial: String) async throws -> ABMDevice? { try await client.device(serial: serial) }
    /// Several devices by serial, 50 to a request (Apple's serial number
    /// filter); keyed by the serial uppercased, absent when not in the organization.
    func devices(serials: [String]) async throws -> [String: ABMDevice] { try await client.devices(serials: serials) }
    func appleCareCoverage(serial: String) async throws -> [AppleCareCoverage] { try await client.appleCareCoverage(serial: serial) }
    func activationLock(serial: String) async throws -> ABMActivationLock? { try await client.activationLock(serial: serial) }
    func assignedServerID(serial: String) async throws -> String? { try await client.assignedServerID(serial: serial) }
    func mdmServers() async throws -> [MDMServer] { try await client.mdmServers() }
    func verify() async throws -> Int { try await client.testConnection() }
    func appleManagedDevices() async throws -> [String: ABMManagedDevice] { try await client.appleManagedDevices() }
    func appleManagedDeviceDetails(id: String) async throws -> ABMManagedDeviceDetail? {
        try await client.appleManagedDeviceDetails(id: id)
    }

    func auditEvents(serial: String, start: Date, end: Date, cursor: String? = nil, limit: Int = 100) async throws -> ABMAuditPage {
        try await client.auditEvents(serial: serial, start: start, end: end, cursor: cursor, limit: limit)
    }

    func organizationSnapshot(progress: (@Sendable (ABMSnapshotProgress) -> Void)? = nil) async throws -> ABMSnapshot {
        try await client.organizationSnapshot(progress: progress)
    }

    /// Sends a write; Apple's activity ID, nil when it returned none.
    ///
    /// - Parameter approval: the answered confirmation of the write, tied to
    ///   this organization (JTKit 2.0.0): JTKit sends nothing without it, and
    ///   each of its devices only once.
    @discardableResult
    func submitActivity(_ type: ActivityType, serials: [String], mdmServerID: String? = nil,
                        migrationDeadline: Date? = nil,
                        approval: MDMCommand.Confirmation.Approval?) async throws -> String? {
        try writeGuard.check("Apple \(type.rawValue), \(LookupModel.deviceCount(serials.count))")
        return try await client.submit(try ABM.Activity(type, serials: serials, serverID: mdmServerID, deadline: migrationDeadline),
                                       approval: approval)
    }

    /// Sends a device command through Apple Business's built-in device
    /// management and reads its status for up to 30 seconds (JTKit 1.17.0).
    func sendCommand(_ command: MDMCommand, to targets: [MDMCommand.Target],
                     approval: MDMCommand.Confirmation.Approval?) async throws -> MDMCommand.Result {
        try commandGuard.check(command, "\(command.title) (Apple Business client), \(LookupModel.deviceCount(targets.count))")
        return try await client.send(command, to: targets, approval: approval)
    }

    /// One more status read of a command sent before; nothing is sent.
    func checkAgain(_ result: MDMCommand.Result) async throws -> MDMCommand.Result {
        try await client.checkAgain(result)
    }

    /// This organization, for a command's confirmation.
    var commandDestination: MDMCommand.Destination { client.commandDestination }

    /// Watches a write until Apple has finished with it (2 minutes at most).
    func watch(activityID: String?) async throws -> ABM.ActivityOutcome {
        try await client.watch(activityID: activityID)
    }
}
