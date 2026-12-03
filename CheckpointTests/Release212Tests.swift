import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// 2.12.0: Restart and Shut Down for Macs on Jamf Pro, Jamf Pro 11.32's
// Setup Assistant, Lockdown Mode and Return to Service states, the FileVault
// fallback, and Apple's newer audit categories and subject types.

private let connectionA = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000C21A")!

@MainActor
private func temporaryLog() -> TestRun.AttemptLog {
    TestRun.AttemptLog(fileURL: TestSettings.folder.appending(path: "attempts-\(UUID().uuidString).jsonl"))
}

/// A Jamf Pro whose computer and mobile device lists answer `computers` and `mobiles`.
private func inventoryServer(computers: String = #"{"totalCount":0,"results":[]}"#,
                             mobiles: String = #"{"totalCount":0,"results":[]}"#) -> MockServer {
    MockServer { request in
        let path = request.path
        if path.hasSuffix("/oauth/token") { return .json(200, #"{"access_token":"t","expires_in":1200}"#) }
        if path.hasSuffix("/computers-inventory") { return .json(200, computers) }
        if path.hasSuffix("/mobile-devices/detail") { return .json(200, mobiles) }
        return .json(404, "{}")
    }
}

@MainActor
private func jamf(_ server: MockServer) throws -> JamfClient {
    try #require(JamfClient(config: proConnection(), secret: { "s" }, log: nil, session: server.session))
}

// MARK: - Restart and Shut Down for Macs

@Suite("Restart and Shut Down Computer")
@MainActor
struct ComputerPowerTests {

    @Test("Offered for Macs on Jamf Pro only; Jamf School and Intune keep Restart Device")
    func offered() {
        let jamfPro = MDMCommand.commands(for: .computer, product: .jamfPro)
        #expect(jamfPro.contains(.restartComputer) && jamfPro.contains(.shutDownComputer))
        for product in [MDMProduct.jamfSchool, .intune] {
            for kind in [DeviceKind.computer, .mobileDevice] {
                let list = MDMCommand.commands(for: kind, product: product)
                #expect(!list.contains(.restartComputer) && !list.contains(.shutDownComputer))
            }
        }
        #expect(!MDMCommand.commands(for: .mobileDevice, product: .jamfPro).contains(.restartComputer))
    }

    @Test("Restart: RESTART_DEVICE to v2/mdm/commands, notifyUser only when chosen",
          arguments: [false, true])
    func restart(notifyingUser: Bool) async throws {
        let harness = CommandHarness()
        let approval = try harness.model.commandConfirmation(.restartComputer, reports: [Devices.mac()])
            .map { try CommandHarness.approve($0) }
        try await harness.model.sendCommand(.restartComputer, reports: [Devices.mac()], approval: approval,
                                            notifyingUser: notifyingUser)
        let request = try #require(harness.sent.only)
        #expect(request.path == "/api/v2/mdm/commands")
        let expected = notifyingUser
            ? #"{"clientData":[{"managementId":"M-7"}],"commandData":{"commandType":"RESTART_DEVICE","notifyUser":true}}"#
            : #"{"clientData":[{"managementId":"M-7"}],"commandData":{"commandType":"RESTART_DEVICE"}}"#
        #expect(body(request) == dictionary(expected))
    }

    @Test("The Action entry says whether the user was asked")
    func logged() async throws {
        let harness = CommandHarness()
        try await harness.model.sendCommand(.restartComputer, reports: [Devices.mac()], approval: nil, notifyingUser: true)
        try await harness.model.sendCommand(.restartComputer, reports: [Devices.mac()], approval: nil)
        let summaries = harness.actions.map(\.detail)
        #expect(summaries.contains { $0.contains("Restart Computer (asking the user)") })
        #expect(summaries.contains { $0.contains("Restart Computer") && !$0.contains("asking") })
    }

    @Test("Shut Down: SHUT_DOWN_DEVICE, never with notifyUser")
    func shutDown() async throws {
        let harness = CommandHarness()
        try await harness.model.sendCommand(.shutDownComputer, reports: [Devices.mac()], approval: nil, notifyingUser: true)
        let request = try #require(harness.sent.only)
        #expect(body(request) == dictionary(#"{"clientData":[{"managementId":"M-7"}],"commandData":{"commandType":"SHUT_DOWN_DEVICE"}}"#))
    }

    @Test("Over the Platform API: the gateway's pro/v2/mdm/commands, not the device actions",
          arguments: [MDMCommand.restartComputer, .shutDownComputer])
    func platform(command: MDMCommand) async throws {
        let harness = CommandHarness()
        #expect(await harness.send(command, [Devices.mac(on: SavedData.platformID)]) == nil)
        let request = try #require(harness.sent.only)
        #expect(request.path == "/pro/v2/mdm/commands")
    }

    @Test("A bulk selection: only the Macs, all in one request; the iPad is said, not failed")
    func bulk() async throws {
        let harness = CommandHarness()
        let macs = [Devices.mac(), Devices.mac("TESTMAC0002", id: "8", managementID: "M-8")]
        let confirmation = try #require(harness.model.commandConfirmation(.restartComputer, reports: macs + [Devices.mobile()]))
        #expect(confirmation.title == "Restart Computer — 2 Devices")
        #expect(confirmation.explanation == "3 selected, 2 will receive the command; 1 is a mobile device.")
        #expect(await harness.send(.restartComputer, macs + [Devices.mobile()]) == nil)
        let request = try #require(harness.sent.only)
        #expect(body(request) == dictionary(#"{"clientData":[{"managementId":"M-7"},{"managementId":"M-8"}],"commandData":{"commandType":"RESTART_DEVICE"}}"#))
    }

    @Test("Like the mobile ones: no number to type, no connection named, not destructive")
    func confirmationRules() throws {
        let harness = CommandHarness()
        let macs = (1...3).map { Devices.mac("TESTMAC000\($0)", id: "\($0)", managementID: "M-\($0)") }
        let mobiles = (1...3).map { Devices.mobile("TESTIPAD00\($0)", id: "\($0)", managementID: "M-\($0)") }
        for (mac, mobile) in [(MDMCommand.restartComputer, MDMCommand.restartMobile), (.shutDownComputer, .shutDownMobile)] {
            let forMacs = try #require(harness.model.commandConfirmation(mac, reports: macs))
            let forMobiles = try #require(harness.model.commandConfirmation(mobile, reports: mobiles))
            #expect(forMacs.typedCount == forMobiles.typedCount)
            #expect(forMacs.connectionLine == forMobiles.connectionLine)
            #expect(forMacs.isDestructive == forMobiles.isDestructive)
            #expect(!forMacs.needsTyping)
        }
    }

    @Test("Restart opens the sheet for its choice, off by default; Shut Down stays a dialog")
    func sheet() throws {
        let harness = CommandHarness()
        let restart = try #require(harness.model.commandConfirmation(.restartComputer, reports: [Devices.mac()]))
        #expect(restart.opensSheet)
        #expect(!restart.notifiesUser)
        #expect(restart.message == "The Mac will restart immediately. Unsaved work in open apps may be lost.")
        let asking = try #require(harness.model.commandConfirmation(.restartComputer, reports: [Devices.mac()], notifyingUser: true))
        #expect(asking.notifiesUser)
        #expect(asking.message.contains("asked to restart"))
        let shutDown = try #require(harness.model.commandConfirmation(.shutDownComputer, reports: [Devices.mac()]))
        #expect(!shutDown.opensSheet)
        #expect(try #require(harness.model.commandConfirmation(.restartMobile, reports: [Devices.mobile()])).opensSheet == false)
    }

    @Test("A Mac without a management ID is left out and said")
    func noManagementID() async throws {
        let harness = CommandHarness()
        let message = await harness.send(.shutDownComputer, [Devices.mac(managementID: nil)])
        #expect(message != nil)
        #expect(harness.sent.isEmpty)
    }

    @Test("Under tests both are refused before anything is sent, with or without notifying",
          arguments: [MDMCommand.restartComputer, .shutDownComputer])
    func underTests(command: MDMCommand) async throws {
        let on = ActionGuard(isActive: true, log: temporaryLog())
        let harness = CommandHarness(underTest: UnderTestGuards(commands: on, appleWrites: on, secretReads: on, recordWrites: on))
        await #expect(throws: (any Error).self) {
            try await harness.model.sendCommand(command, reports: [Devices.mac()], approval: nil, notifyingUser: true)
        }
        #expect(harness.server.requests.isEmpty)
        // Not through UnderTestGuards.shared: it writes to the log the release check reads.
        let live = UnderTestGuards(commands: on, appleWrites: on, secretReads: on, recordWrites: on)
            .forConnection(receivesCommands: true)
        #expect(throws: TestRun.Refusal.self) { try live.commands.check(command, "\(command)") }
        #expect(!UnderTest.liveCommands.contains(command))
    }
}

// MARK: - Jamf Pro 11.32 states

@Suite("Setup Assistant, Lockdown Mode, Return to Service")
@MainActor
struct SetupStateTests {

    @Test("Read from the sections already asked for; the Mac request adds SECURITY, no extra request")
    func read() async throws {
        let server = inventoryServer(
            computers: #"{"totalCount":1,"results":[{"id":"7","general":{"awaitingConfiguration":true},"hardware":{"serialNumber":"TESTMAC0001"},"security":{"lockdownModeEnabled":false}}]}"#,
            mobiles: #"{"totalCount":1,"results":[{"mobileDeviceId":"12","deviceType":"iOS","general":{"awaitingConfiguration":false,"returnToServiceEnabled":true},"hardware":{"serialNumber":"TESTIPAD001"},"security":{"lockdownModeEnabled":true}}]}"#)
        let client = try jamf(server)
        let mac = try #require(await client.computers(serials: ["TESTMAC0001"]).records["TESTMAC0001"])
        #expect(mac.awaitingConfiguration == true)
        #expect(mac.lockdownModeEnabled == false)
        let iPad = try #require(await client.mobileDevices(serials: ["TESTIPAD001"]).records["TESTIPAD001"])
        #expect(iPad.awaitingConfiguration == false)
        #expect(iPad.lockdownModeEnabled == true)
        #expect(iPad.returnToServiceEnabled == true)
        let reads = server.requests.filter { !$0.path.hasSuffix("/token") && !$0.path.hasSuffix("/jamf-pro-version") }
        #expect(reads.count == 2)
        let macSections = Set(reads.first { $0.path.hasSuffix("/computers-inventory") }?.queryValues("section") ?? [])
        #expect(macSections == ["GENERAL", "HARDWARE", "DISK_ENCRYPTION", "OPERATING_SYSTEM", "SECURITY", "USER_AND_LOCATION"])
        let mobileSections = Set(reads.first { $0.path.hasSuffix("/mobile-devices/detail") }?.queryValues("section") ?? [])
        #expect(mobileSections == ["GENERAL", "HARDWARE", "SECURITY", "USER_AND_LOCATION"])
    }

    @Test("Null or missing is unknown, never false")
    func unknown() async throws {
        let server = inventoryServer(
            computers: #"{"totalCount":1,"results":[{"id":"7","general":{"awaitingConfiguration":null},"hardware":{"serialNumber":"TESTMAC0001"}}]}"#)
        let mac = try #require(await jamf(server).computers(serials: ["TESTMAC0001"]).records["TESTMAC0001"])
        #expect(mac.awaitingConfiguration == nil)
        #expect(mac.lockdownModeEnabled == nil)
    }

    @Test("Jamf Pro only: Jamf School and Intune don't report them, so their rows, columns and filters are hidden")
    func capabilities() {
        for capability in [MDMCapabilities.setupState, .lockdownMode, .returnToService] {
            #expect(MDMProduct.jamfPro.capabilities.contains(capability))
            #expect(!MDMProduct.jamfSchool.capabilities.contains(capability))
            #expect(!MDMProduct.intune.capabilities.contains(capability))
        }
    }

    private func report(awaiting: Bool?, lockdown: Bool? = nil) -> DeviceReport {
        var info = ManagedDeviceInfo(recordID: "7", connectionID: connectionA, kind: .computer)
        info.awaitingConfiguration = awaiting
        info.lockdownModeEnabled = lockdown
        return Devices.report("TESTMAC0001", info)
    }

    @Test("The filters match true only: unknown isn't counted either way")
    func filters() {
        #expect(DeviceFilters.Issue.awaitingConfiguration.matches(report(awaiting: true)))
        #expect(!DeviceFilters.Issue.awaitingConfiguration.matches(report(awaiting: false)))
        #expect(!DeviceFilters.Issue.awaitingConfiguration.matches(report(awaiting: nil)))
        #expect(DeviceFilters.Issue.lockdownMode.matches(report(awaiting: nil, lockdown: true)))
        #expect(!DeviceFilters.Issue.lockdownMode.matches(report(awaiting: nil, lockdown: nil)))
    }

    @Test("The filters are offered only where a connection reports the state")
    func offered() {
        let reports = [report(awaiting: true)]
        let jamfPro = FilterOptions(reports: reports, capabilities: MDMProduct.jamfPro.capabilities, combinedLookup: false)
        #expect(jamfPro.issues.contains { $0.issue == .awaitingConfiguration && $0.count == 1 })
        #expect(jamfPro.issues.contains { $0.issue == .lockdownMode })
        let school = FilterOptions(reports: reports, capabilities: MDMProduct.jamfSchool.capabilities, combinedLookup: false)
        #expect(!school.issues.contains { $0.issue == .awaitingConfiguration || $0.issue == .lockdownMode })
    }
}

// MARK: - The Setup Assistant finding

@Suite("Finding: waiting in Setup Assistant")
@MainActor
struct SetupAssistantFindingTests {

    private func record(_ id: String, awaiting: Bool?, daysAgo: Double = 1) -> ManagedDeviceInfo {
        var info = ManagedDeviceInfo(recordID: id, connectionID: connectionA, kind: .computer)
        info.lastContact = Date().addingTimeInterval(-daysAgo * 24 * 3600).ISO8601Format()
        info.enrolledViaADE = true
        info.isManaged = true
        info.awaitingConfiguration = awaiting
        return info
    }

    private func apple() throws -> ABMInfo {
        try #require(AppleHarness.device("TESTSERIAL01", server: "S1").abm.value)
    }

    @Test("Apple and the MDM agree, the device waits in Setup Assistant: a finding")
    func finding() throws {
        let resolved = LookupModel.resolve([record("1", awaiting: true)], abm: try apple(), expectedID: connectionA, name: { _ in "Jamf A" })
        #expect(resolved.verdict == .waitingInSetup)
        #expect(resolved.verdict?.isFinding == true)
        #expect(resolved.verdict?.summary == "Waiting in Setup Assistant")
        #expect(DeviceFilters.Issue.awaitingConfiguration.label() == resolved.verdict?.summary)
        #expect(resolved.others.isEmpty)
    }

    @Test("Not waiting, or unknown: consistent, no finding", arguments: [false, nil] as [Bool?])
    func noFinding(awaiting: Bool?) throws {
        let resolved = LookupModel.resolve([record("1", awaiting: awaiting)], abm: try apple(), expectedID: connectionA, name: { _ in "Jamf A" })
        #expect(resolved.verdict == .consistent)
    }

    @Test("Never a stale-cleanup candidate: another finding wins, and the waiting record stays the working one")
    func neverStale() throws {
        let other = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000C21B")!
        var old = record("2", awaiting: nil, daysAgo: 400)
        old.connectionID = other
        let resolved = LookupModel.resolve([record("1", awaiting: true), old], abm: try apple(), expectedID: connectionA,
                                           name: { $0 == connectionA ? "Jamf A" : "Jamf B" })
        #expect(resolved.primary.recordID == "1")
        #expect(resolved.verdict == .staleElsewhere(stale: ["Jamf B"]))
        #expect(!resolved.others.contains { $0.recordID == "1" })
    }
}

// MARK: - FileVault

@Suite("FileVault: the OS section's status before the flag")
struct FileVaultFallbackTests {

    private func state(partition: String?, status: String?, flag: Bool?) -> DiskEncryptionState {
        DiskEncryptionState(fileVaultEnabled: flag, bootPartitionState: partition, bootPartitionPercent: nil,
                            recoveryKeyValidity: nil, fileVault2Status: status)
    }

    @Test("Partition state missing or unknown: FileVault 2 Status decides, also against the flag",
          arguments: [nil, "UNKNOWN"] as [String?])
    func status(partition: String?) {
        #expect(state(partition: partition, status: "ALL_ENCRYPTED", flag: false).status == .enabled)
        #expect(state(partition: partition, status: "BOOT_ENCRYPTED", flag: false).status == .enabled)
        #expect(state(partition: partition, status: "NOT_ENCRYPTED", flag: true).status == .notEnabled)
        #expect(state(partition: partition, status: "NOT_APPLICABLE", flag: nil).status == .ineligible)
    }

    @Test("A status that settles nothing falls back to the flag, then unknown")
    func flag() {
        #expect(state(partition: nil, status: "SOME_ENCRYPTED", flag: true).status == .enabled)
        #expect(state(partition: nil, status: nil, flag: false).status == .notEnabled)
        #expect(state(partition: nil, status: nil, flag: nil).status == .unknown)
    }

    @Test("A known partition state still comes first")
    func partitionFirst() {
        #expect(state(partition: "ENCRYPTING", status: "NOT_ENCRYPTED", flag: nil).status == .inProgress)
        #expect(state(partition: "UNENCRYPTED", status: "ALL_ENCRYPTED", flag: nil).status == .notEnabled)
    }

    @Test("Read from the OPERATING_SYSTEM section, also without a DISK_ENCRYPTION section")
    @MainActor
    func read() async throws {
        let server = inventoryServer(computers: #"{"totalCount":1,"results":[{"id":"7","hardware":{"serialNumber":"TESTMAC0001"},"operatingSystem":{"fileVault2Status":"ALL_ENCRYPTED"},"diskEncryption":{"fileVault2Enabled":false,"bootPartitionEncryptionDetails":{"partitionFileVault2State":"UNKNOWN"}}}]}"#)
        let mac = try #require(await jamf(server).computers(serials: ["TESTMAC0001"]).records["TESTMAC0001"])
        #expect(mac.encryption?.status == .enabled)
        let onlyOS = inventoryServer(computers: #"{"totalCount":1,"results":[{"id":"7","hardware":{"serialNumber":"TESTMAC0001"},"operatingSystem":{"fileVault2Status":"NOT_ENCRYPTED"}}]}"#)
        let other = try #require(await jamf(onlyOS).computers(serials: ["TESTMAC0001"]).records["TESTMAC0001"])
        #expect(other.encryption?.status == .notEnabled)
    }
}

// MARK: - Apple audit events

@Suite("Apple history: categories and subject types in words")
struct AuditNamesTests {

    private func event(type: String? = nil, category: String? = nil, subject: String? = nil) -> ABMAuditEvent {
        ABMAuditEvent(id: "1", type: type, category: category, subjectType: subject)
    }

    @Test("Apple Business API 2.7 and 2.8 categories", arguments: [
        ("ACCESS_MANAGEMENT", "Access management"), ("WEBHOOK_ACTIVITY", "Webhook activity"),
        ("DEVICE_INVENTORY", "Device inventory"),
    ])
    func categories(raw: String, name: String) {
        #expect(event(category: raw).categoryName == name)
    }

    @Test("Apple Business API 2.7 and 2.8 subject types", arguments: [
        ("ROLE", "Role"), ("IDP", "Identity provider"), ("INVITATION", "Invitation"), ("WEBHOOK", "Webhook"),
    ])
    func subjects(raw: String, name: String) {
        #expect(event(subject: raw).subjectTypeName == name)
    }

    @Test("Webhook events", arguments: [
        ("WEBHOOK_CREATED", "Webhook created"), ("WEBHOOK_UPDATED", "Webhook updated"), ("WEBHOOK_DELETED", "Webhook deleted"),
    ])
    func webhooks(raw: String, summary: String) {
        #expect(event(type: raw).summary == summary)
    }

    @Test("A value Checkpoint doesn't know reads as words")
    func unknown() {
        #expect(event(type: "API_ACCOUNT_KEY_REVOKED").summary == "API account key revoked")
        #expect(event(type: "IDP_ACCOUNT_SYNC_ENABLED").summary == "Identity provider account sync enabled")
        #expect(event(category: "SOMETHING_NEW").categoryName == "Something new")
        #expect(event(subject: "NEW_THING").subjectTypeName == "New thing")
        #expect(event(type: nil).summary == "Event")
    }

    @Test("The row: the category, and the subject when it isn't the device")
    func context() {
        #expect(event(category: "DEVICE_INVENTORY", subject: "DEVICE").context == "Device inventory")
        #expect(event(category: "ACCESS_MANAGEMENT", subject: "ROLE").context == "Access management · Role")
        #expect(event().context == nil)
    }
}

private extension RecordedRequest {
    /// Every value of a query parameter that can repeat, e.g. `section`.
    func queryValues(_ name: String) -> [String] {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
    }
}
