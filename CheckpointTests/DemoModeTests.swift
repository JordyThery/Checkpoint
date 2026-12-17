import Foundation
import JTKit
import JTKitTestSupport
import SwiftUI
import Testing
@testable import Checkpoint

// Demo Mode: the lookup engine runs against JTKit's demo
// servers and DemoWorld, with the saved connections, the choices and the
// Keychain left as they are.

/// Saved connections and a Keychain like a real setup, then demo mode on.
@MainActor
private final class DemoHarness {
    let fixture = Fixture()
    let settings: AppSettings
    let model: LookupModel
    /// What was saved before demo mode was switched on.
    let savedBefore: [String: Data?]
    let secretsBefore: [String: String]

    static let savedKeys = ["abmOrgs", "jamfServers", "appleConnectionChoice", "mdmConnectionChoice"]

    init(on: Bool = true) {
        fixture.secrets.setSecret("real-key", for: "abm.\(SavedData.businessID.uuidString)")
        fixture.secrets.setSecret("real-secret", for: "jamf.\(SavedData.proClientID.uuidString)")
        settings = fixture.settings()
        settings.appleChoiceID = SavedData.businessID
        settings.mdmChoiceID = SavedData.proClientID
        // Apple's watch waits between checks; a demo test needn't.
        model = LookupModel(settings: settings, abmClock: ABMClock(now: { Date() }, sleep: { _ in }))
        let defaults = fixture.defaults
        savedBefore = Dictionary(uniqueKeysWithValues: Self.savedKeys.map { key in
            (key, defaults.object(forKey: key).map { "\($0)".data(using: .utf8) ?? Data() })
        })
        secretsBefore = fixture.secrets.all
        settings.demo.isOn = on
    }

    /// Every saved connection, choice and Keychain item is as it was.
    func expectUnchanged(sourceLocation: SourceLocation = #_sourceLocation) {
        for key in Self.savedKeys {
            let now = fixture.defaults.object(forKey: key).map { "\($0)".data(using: .utf8) ?? Data() }
            #expect(now == savedBefore[key] ?? nil, "\(key)", sourceLocation: sourceLocation)
        }
        #expect(fixture.secrets.all == secretsBefore, "Keychain", sourceLocation: sourceLocation)
        #expect(!fixture.secrets.all.values.contains { $0.contains("PRIVATE KEY") }, sourceLocation: sourceLocation)
    }

    func useAll() {
        model.abmScope = .allOrganizations
        model.mdmScope = .allConnections
    }

    func report(_ device: DemoWorld.Device) throws -> DeviceReport {
        try #require(model.reports.first { $0.serial == device.serial })
    }

    deinit {
        MainActor.assumeIsolated { settings.demo.isOn = false }
    }
}

@MainActor
@Suite("Demo mode", .serialized)
struct DemoModeTests {
    @Test("Both roles switch to the demo organizations and connections; the saved ones stay")
    func switchesRoles() {
        let harness = DemoHarness()
        let model = harness.model
        #expect(model.abmOrgs.map(\.displayName) == ["Contoso (Demo)", "Contoso Academy (Demo)"])
        #expect(model.mdmConnections.map(\.displayName)
                == ["Contoso Jamf Pro (Demo)", "Contoso Intune (Demo)", "Contoso Academy (Demo)"])
        #expect(model.selectedABMOrg?.id == Connection.demoAppleBusiness.id, "starts on Contoso")
        #expect(model.selectedConnection?.id == Connection.demoJamfPro.id, "starts on Contoso Jamf Pro")
        #expect(!model.readsAllABMOrgs && !model.readsAllConnections, "All is a choice, not the default")
        #expect(model.isABMConfigured)
        harness.useAll()
        #expect(model.readsAllABMOrgs && model.readsAllConnections)
        harness.expectUnchanged()
        harness.settings.demo.isOn = false
        #expect(model.abmOrgs.map(\.id).contains(SavedData.businessID))
        #expect(model.selectedABMOrg?.id == SavedData.businessID && model.selectedConnection?.id == SavedData.proClientID)
        #expect(!model.readsAllABMOrgs, "the demo's All isn't the saved roles' All")
    }

    @Test("Choosing a saved connection leaves demo mode; the demo's choices aren't saved")
    func savedConnectionLeavesDemo() {
        let harness = DemoHarness()
        harness.model.abmScope = .organization(Connection.demoAppleSchool.id)
        #expect(harness.settings.demo.isOn && harness.model.selectedABMOrg?.kind == .school)
        harness.expectUnchanged()
        harness.model.mdmRole.selection.wrappedValue = SavedData.intuneID
        harness.model.abmScope = .organization(SavedData.schoolID)
        #expect(!harness.settings.demo.isOn)
        #expect(harness.settings.appleChoiceID == SavedData.schoolID)
    }

    @Test("Every sample device with every organization and connection: each gap shows as designed")
    func gaps() async throws {
        let harness = DemoHarness()
        harness.useAll()
        let model = harness.model
        #expect(model.needsOrganizationRead(forDeviceCount: LookupModel.demoSerials.count), "the consent dialog still comes")
        await model.lookUp(serialsText: LookupModel.demoSerials.joined(separator: "\n"))
        // As many as JTKit's sample devices, whatever their number.
        #expect(model.reports.count == DemoWorld.devices.count + DemoWorld.builtInDevices.count)
        #expect(LookupModel.demoSerials.count == 45, "42 sample devices and 3 in built-in device management")

        for device in DemoWorld.missingFromIntune {
            let report = try harness.report(device)
            #expect(report.abm.value?.mdmServerName == "Contoso Intune")
            guard case .notFound = report.mdm else { Issue.record("\(device.serial) has an MDM record"); continue }
        }
        let unassigned = try harness.report(DemoWorld.unassigned[0])
        #expect(unassigned.abm.value.map { $0.mdmServerID == nil && !$0.isReleased && !$0.assignmentUnknown } == true)
        let released = try harness.report(DemoWorld.releasePending[0])
        #expect(released.abm.value?.isReleased == true)
        #expect(released.mdm.value?.connectionID == Connection.demoJamfPro.id, "still in Jamf Pro")
        let outside = try harness.report(DemoWorld.notInApple[0])
        guard case .notFound = outside.abm else { Issue.record("in an Apple organization"); return }
        #expect(outside.mdm.value != nil)

        var stale = DeviceFilters()
        stale.lastContact = .overNinetyDays
        #expect(model.reports.filter(stale.matches).map(\.serial) == DemoWorld.stale.map(\.serial))

        let expired = try harness.report(DemoWorld.appleCareExpired[0])
        let coverage = try #require(try await model.appleCareCoverage(for: expired))
        #expect(coverage.first?.status == "INACTIVE")

        // The rest match: Apple's server and the MDM holding the record agree.
        let academy = try harness.report(DemoWorld.devices(in: .academy)[0])
        #expect(academy.abm.value?.orgName == "Contoso Academy (Demo)")
        #expect(academy.mdm.value?.connectionID == Connection.demoJamfSchool.id)
        harness.expectUnchanged()
    }

    @Test("A command and a delete go to the demo Jamf Pro, with the real confirmation")
    func commands() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let mac = DemoWorld.devices(managedBy: .jamfPro).first(where: \.isComputer)!
        await model.lookUp(serialsText: mac.serial)
        let report = try harness.report(mac)
        // A destructive command's confirmation names the connection: the demo one.
        let confirmation = try #require(model.commandConfirmation(.wipeComputer, reports: [report]))
        #expect(confirmation.connectionLine?.contains("Contoso Jamf Pro (Demo)") == true)
        #expect(try await model.sendCommand(.redeployFramework, reports: [report], approval: nil) == 1)
        #expect(model.settings.demo.jamfProServer.commands.last?.command == "REDEPLOY_FRAMEWORK")
        let deleting = [try harness.report(mac)]
        try await model.deleteMDMRecord(reports: deleting, approval: model.deleteConfirmation(reports: deleting)?.approve())
        #expect(model.settings.demo.jamfProServer.isManaged(serial: mac.serial) == nil)
        harness.expectUnchanged()
    }

    @Test("A Wipe's confirmation reads Activation Lock from the demo organization; a device outside it is Unknown")
    func wipeActivationLock() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let mac = DemoWorld.devices(managedBy: .jamfPro).first { $0.isComputer && $0.organization != nil }!
        let outside = DemoWorld.notInApple.first { DemoWorld.devices(managedBy: .jamfPro).contains($0) }
        await model.lookUp(serialsText: ([mac] + (outside.map { [$0] } ?? [])).map(\.serial).joined(separator: "\n"))
        let reports = model.reports
        let command: MDMCommand = .wipeComputer
        let confirmation = try #require(model.commandConfirmation(command, reports: [try harness.report(mac)]))
        #expect(confirmation.opensSheet)
        let check = try #require(model.typedConfirmation(command, confirmation, reports: [try harness.report(mac)]).activationLock)
        await check.read { try await model.activationLock(for: $0) }
        // the demo organization reports every device unlocked
        #expect(check.state(of: mac.serial) == .disabled)
        if let outside, let report = reports.first(where: { $0.serial == outside.serial }) {
            #expect(model.activationLockCheck(for: [report]).state(of: outside.serial).label == "Unknown")
        }
        harness.expectUnchanged()
    }

    @Test("Secrets read back obviously fake values")
    func secrets() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let mac = DemoWorld.devices(managedBy: .jamfPro).first(where: \.isComputer)!
        await model.lookUp(serialsText: mac.serial)
        let report = try harness.report(mac)
        #expect(try await model.fileVaultRecoveryKey(for: report).personalRecoveryKey == DemoJamfProServer.FakeSecret.fileVaultKey)
        #expect(try await model.recoveryLockPassword(for: report) == DemoJamfProServer.FakeSecret.recoveryLock)
        #expect(try await model.deviceLockPIN(for: report) == DemoJamfProServer.FakeSecret.deviceLockPIN)
        let account = try #require(try await model.localAdminAccounts(for: report).first)
        #expect(try await model.localAdminPassword(for: report, account: account) == DemoJamfProServer.FakeSecret.localAdminPassword)
        harness.expectUnchanged()
    }

    @Test("An Apple assignment runs against the demo organization and the row follows")
    func appleActivity() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let iPad = DemoWorld.unassigned[0]
        await model.lookUp(serialsText: iPad.serial)
        try await model.setMDMServer(reports: [try harness.report(iPad)], to: DemoWorld.jamfProServerID)
        await model.backgroundRefresh?.value
        #expect(model.settings.demo.appleBusinessServer.assignedServer(serial: iPad.serial) == DemoWorld.jamfProServerID)
        #expect(try harness.report(iPad).abm.value?.mdmServerName == "Contoso Jamf Pro")
        let entry = try #require(model.log.entries.last { $0.category == "Action" })
        #expect(entry.connection == "Contoso (Demo)")
        harness.expectUnchanged()
    }

    @Test("Apple actions stay in one organization: a selection across both demo organizations is blocked")
    func oneOrganization() async throws {
        let harness = DemoHarness()
        harness.useAll()
        let business = DemoWorld.devices(in: .contoso)[0], school = DemoWorld.devices(in: .academy)[0]
        await harness.model.lookUp(serialsText: "\(business.serial) \(school.serial)")
        let reason = harness.model.appleActionUnavailableReason(for: [try harness.report(business), try harness.report(school)])
        #expect(reason?.contains("Contoso (Demo)") == true && reason?.contains("Contoso Academy (Demo)") == true)
    }

    @Test("Apple's limit: off for a demo organization only, kept for a real one and Test Connection")
    func rateLimit() throws {
        let harness = DemoHarness()
        harness.fixture.secrets.setSecret("real-key", for: "abm.\(SavedData.businessID.uuidString)")
        let demoClient = try #require(harness.model.makeABMClient(for: LookupModel.demoOrgs[0]))
        #expect(demoClient.client.rateLimit == nil)
        let real = try #require(harness.settings.abmOrgs.first { $0.id == SavedData.businessID })
        let realClient = try #require(harness.model.makeABMClient(for: real), "demo mode is on")
        #expect(realClient.client.rateLimit == ABM.rateLimit)
        // Settings › Test Connection builds its client like this, with the typed key.
        #expect(ABMClient(clientID: real.clientID, keyID: real.keyID, privateKeyPEM: "k").client.rateLimit == ABM.rateLimit)
    }

    @Test("A demo connection never reads the Keychain; a saved one never reaches the demo network")
    func noCrossing() throws {
        let harness = DemoHarness()
        let demoOrg = CheckpointConnection.apple(LookupModel.demoOrgs[0])
        #expect((try harness.model.readSecret(for: demoOrg))?.contains("BEGIN PRIVATE KEY") == true)
        #expect(harness.fixture.secrets.secret(for: CheckpointSecrets.account(for: demoOrg.connection)) == nil)
        #expect(harness.settings.demo.source(for: CheckpointConnection.mdm(harness.settings.mdmConnections[0]).connection) == nil)
        #expect(throws: ConnectionStoreError.self) { try harness.settings.connections.save(demoOrg) }
        harness.expectUnchanged()
    }

    // MARK: Apple Business commands and Lost Mode (2.13.0)

    /// Confirmed as in the app: the number typed and the text typed.
    private func send(_ model: LookupModel, _ command: MDMCommand, _ reports: [DeviceReport],
                      parameters: MDMCommand.Parameters = .init()) async -> String {
        do {
            let confirmation = try #require(model.commandConfirmation(command, reports: reports))
            let approval = try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "",
                                                    parameters: parameters)
            return try await model.runCommand(command, reports: reports, approval: approval).message ?? ""
        } catch {
            return describe(error)
        }
    }

    @Test("The three devices in Apple's built-in device management: found, with their commands")
    func builtInDevices() async throws {
        let harness = DemoHarness()
        let model = harness.model
        #expect(DemoWorld.builtInDevices.map(\.family) == [.mac, .iPad, .iPhone])
        await model.lookUp(serialsText: DemoWorld.builtInDevices.map(\.serial).joined(separator: "\n"))
        let mac = try harness.report(DemoWorld.builtInDevices[0])
        let iPad = try harness.report(DemoWorld.builtInDevices[1])
        let iPhone = try harness.report(DemoWorld.builtInDevices[2])
        for report in [mac, iPad, iPhone] {
            #expect(report.mdm.value?.managedByApple == true, "\(report.serial)")
        }
        #expect(model.commands(for: mac) == [.lockComputer, .wipeComputer])
        #expect(model.commands(for: iPhone) == [.clearPasscode, .enableLostMode, .playLostModeSound, .disableLostMode, .wipeMobile])
        // the iPhone is in Lost Mode; the iPad isn't
        _ = try await model.appleManagementDetail(for: iPhone)
        _ = try await model.appleManagementDetail(for: iPad)
        #expect(model.lostModeState(for: iPhone) == true)
        #expect(model.lostModeState(for: iPad) == false)
        #expect(model.commandInapplicability(.enableLostMode, for: iPhone) == "The device is already in Lost Mode.")
        #expect(model.commandInapplicability(.clearPasscode, for: iPhone) == MDMCommand.inLostModeMessage)
        #expect(model.commandInapplicability(.playLostModeSound, for: iPad) == "The device isn’t in Lost Mode.")
        harness.expectUnchanged()
    }

    @Test("Lock Computer on the demo Mac is acknowledged; the iPad stays waiting for the device")
    func appleCommands() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let devices = DemoWorld.builtInDevices
        await model.lookUp(serialsText: devices.map(\.serial).joined(separator: "\n"))
        let mac = try harness.report(devices[0])
        let lock = await send(model, .lockComputer, [mac], parameters: .init(message: "Return to IT"))
        #expect(lock == "Lock Computer: 1 acknowledged.\n\(MDMCommand.appleLockPINNote)")
        #expect(model.commandInapplicability(.lockComputer, for: mac) == "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in.")
        #expect(model.settings.demo.appleBusinessServer.isLocked(serial: mac.serial) == true)
        #expect(model.lastAppleCommand(for: mac)?.line(for: mac.serial) == "acknowledged.")
        let entry = try #require(model.log.entries.last { $0.category == "Action" })
        #expect(entry.connection == "Contoso (Demo)")
        #expect(!entry.detail.contains("Return to IT"))

        let iPad = try harness.report(devices[1])
        let waiting = await send(model, .clearPasscode, [iPad])
        #expect(waiting.hasPrefix("Clear Passcode: 1 waiting for the device."))
        #expect(try await model.checkAppleCommandAgain(for: iPad).contains("waiting for the device"))
        harness.expectUnchanged()
    }

    @Test("Lost Mode on the demo iPhone: Play Sound, Disable, Enable again; the state follows")
    func appleLostMode() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let device = DemoWorld.builtInDevices[2]
        await model.lookUp(serialsText: device.serial)
        let server = model.settings.demo.appleBusinessServer
        #expect(server.isInLostMode(serial: device.serial) == true)
        #expect(await send(model, .playLostModeSound, [try harness.report(device)]) == "Play Lost Mode Sound: 1 acknowledged.")
        #expect(await send(model, .disableLostMode, [try harness.report(device)]) == "Disable Lost Mode: 1 acknowledged.")
        #expect(server.isInLostMode(serial: device.serial) == false)
        _ = try await model.appleManagementDetail(for: try harness.report(device))
        #expect(model.lostModeState(for: try harness.report(device)) == false)
        let enable = await send(model, .enableLostMode, [try harness.report(device)],
                                parameters: .init(message: "Found? Call Contoso IT.", phoneNumber: "+1 555 0100"))
        #expect(enable == "Enable Lost Mode: 1 acknowledged.")
        #expect(server.isInLostMode(serial: device.serial) == true)
        harness.expectUnchanged()
    }

    @Test("The Wipe confirmation of a demo device in Apple's built-in device management has the Activation Lock check")
    func appleWipeActivationLock() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let device = DemoWorld.builtInDevices[2]
        await model.lookUp(serialsText: device.serial)
        let report = try harness.report(device)
        let confirmation = try #require(model.commandConfirmation(.wipeMobile, reports: [report]))
        #expect(confirmation.connectionLine?.contains("Contoso (Demo)") == true)
        let check = try #require(model.typedConfirmation(.wipeMobile, confirmation, reports: [report]).activationLock)
        await check.read { try await model.activationLock(for: $0) }
        guard case .enabled = check.state(of: device.serial) else {
            Issue.record("the demo iPhone is Activation Locked: \(check.state(of: device.serial).label)"); return
        }
        #expect(model.settings.demo.appleBusinessServer.commandTypes.isEmpty, "only confirmed, never sent")
        harness.expectUnchanged()
    }

    @Test("Lost Mode on the demo Jamf Pro: Enable, Play Sound and Disable; the record's state follows")
    func jamfProLostMode() async throws {
        let harness = DemoHarness()
        let model = harness.model
        let device = try #require(DemoWorld.devices(managedBy: .jamfPro).first { !$0.isComputer })
        await model.lookUp(serialsText: device.serial)
        let server = model.settings.demo.jamfProServer
        let enable = await send(model, .enableLostMode, [try harness.report(device)], parameters: .init(message: "Return to the desk"))
        #expect(server.isInLostMode(serial: device.serial) == true, "\(enable)")
        // the record read before Enable is out of date: unknown, so nothing is dimmed by it
        #expect(model.lostModeState(for: try harness.report(device)) == nil)
        #expect(model.commandInapplicability(.disableLostMode, for: try harness.report(device)) == nil)
        #expect(await send(model, .playLostModeSound, [try harness.report(device)]) == "")
        #expect(await send(model, .disableLostMode, [try harness.report(device)]) == "")
        #expect(server.isInLostMode(serial: device.serial) == false)
        harness.expectUnchanged()
    }

    @Test("Switching demo mode empties the table")
    func clearsTable() async {
        let harness = DemoHarness()
        await harness.model.lookUp(serialsText: DemoWorld.devices[0].serial)
        #expect(!harness.model.reports.isEmpty)
        harness.settings.demo.isOn = false
        harness.model.demoModeChanged()
        #expect(harness.model.reports.isEmpty)
    }
}
