import CryptoKit
import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// 2.13.0: device commands through Apple Business's built-in device
// management, and Lost Mode on Jamf Pro. Every test has its own fake Apple
// or Jamf Pro; nothing reaches a real organization. Under-tests refusals
// write to a log of their own, never to the one the release check reads.

// MARK: - Fixtures

private func created(_ id: String = "EXEC1", accepted: Int = 1, rejected: Int = 0) -> MockResponse {
    .json(201, #"{"data":{"type":"mdmCommandExecutions","id":"\#(id)","attributes":{"commandType":"X","channel":"DEVICE","devicesAccepted":\#(accepted),"devicesRejected":\#(rejected)}}}"#)
}

/// Apple's status: (serial, status word, error code).
private func status(_ devices: [(String, String, Int?)], id: String = "EXEC1") -> MockResponse {
    let items = devices.map { serial, word, code -> String in
        let chain = code.map { #","errorChain":[{"localizedDescription":"Refused.","errorCode":\#($0),"errorDomain":"MCMDMErrorDomain"}]"# } ?? ""
        return #"{"serialNumber":"\#(serial)","status":"\#(word)"\#(chain)}"#
    }
    let pending = devices.filter { $0.1 == "Pending" }.count
    return .json(200, #"{"data":{"type":"mdmCommandExecutions","id":"\#(id)","attributes":{"statusSummary":{"total":\#(devices.count),"pending":\#(pending),"acknowledged":0,"error":0},"perDeviceStatus":[\#(items.joined(separator: ","))]}}}"#)
}

private func isSend(_ request: RecordedRequest) -> Bool {
    request.method == "POST" && request.path == "/v1/mdmCommandExecutions"
}

/// A fake Apple Business: `send` answers the command, `read` its status.
private func appleCommandServer(send: @escaping @Sendable (RecordedRequest) -> MockResponse = { _ in created() },
                           read: @escaping @Sendable (RecordedRequest) -> MockResponse = { _ in status([]) }) -> MockServer {
    appleServer { request in
        if isSend(request) { return send(request) }
        if request.method == "GET", request.path.hasPrefix("/v1/mdmCommandExecutions/") { return read(request) }
        return nil
    }
}

@MainActor
private func temporaryLog() -> TestRun.AttemptLog {
    TestRun.AttemptLog(fileURL: TestSettings.folder.appending(path: "attempts-\(UUID().uuidString).jsonl"))
}

/// Checkpoint with the saved Apple organizations (a key each) and the fake Apple.
@MainActor
private struct AppleCommandRig {
    let server: MockServer
    let model: LookupModel
    let log = ActivityLog()
    let time = VirtualClock()

    /// `offersLock` true: the Lock Computer flow is tested whatever the
    /// app's switch says; nil keeps the app's default.
    init(_ server: MockServer, underTest: UnderTestGuards = .off, clock: ABMClock? = nil, offersLock: Bool? = true) {
        self.server = server
        let fixture = Fixture()
        for id in [SavedData.businessID, SavedData.schoolID] {
            fixture.secrets.setSecret(P256.Signing.PrivateKey().pemRepresentation, for: "abm.\(id.uuidString)")
        }
        model = LookupModel(settings: fixture.settings(), log: log, session: server.session,
                            abmClock: clock ?? time.clock, underTest: underTest)
        if let offersLock { model.offersAppleLock = offersLock }
    }

    var sends: [RecordedRequest] { server.requests.filter(isSend) }
    var actions: [ActivityLogEntry] { log.entries.filter { $0.category == "Action" } }

    /// A device in Apple's built-in device management of `org`.
    static func managed(_ serial: String, family: String = "Mac", org: UUID = SavedData.businessID) throws -> DeviceReport {
        let json = #"{"serialNumber":"\#(serial)","deviceModel":"Device","productFamily":"\#(family)","status":"ASSIGNED"}"#
        let device = try JSONDecoder().decode(ABMDevice.self, from: Data(json.utf8))
        var report = DeviceReport(serial: serial)
        report.abm = .found(ABMInfo(device: device, orgID: org, orgName: "Org", mdmServerID: "BUILTIN", mdmServerName: nil,
                                    coverage: []))
        report.mdm = .found(ManagedDeviceInfo(recordID: "R-\(serial)", connectionID: org, managedByApple: true,
                                              kind: family == "Mac" ? .computer : .mobileDevice))
        return report
    }

    /// Confirmed as in the app: the number typed, and the text typed.
    func approve(_ command: MDMCommand, _ reports: [DeviceReport],
                 parameters: MDMCommand.Parameters = .init()) throws -> MDMCommand.Confirmation.Approval {
        let confirmation = try #require(model.commandConfirmation(command, reports: reports))
        return try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "", parameters: parameters)
    }

    /// The status bar's message, or the error's.
    func send(_ command: MDMCommand, _ reports: [DeviceReport], parameters: MDMCommand.Parameters = .init(),
              approval: MDMCommand.Confirmation.Approval?? = nil) async -> String {
        do {
            let given = try approval ?? approve(command, reports, parameters: parameters)
            return try await model.runCommand(command, reports: reports, approval: given).message ?? "no message"
        } catch {
            return describe(error)
        }
    }
}

// MARK: - Which commands

@Suite("Apple Business: which commands")
@MainActor
struct AppleCommandOfferTests {

    @Test("Per kind of device, in order, the erase last; never the secret-setting commands")
    func offered() {
        #expect(MDMCommand.appleBusinessCommands(for: .computer, family: "Mac", offersLock: true) == [.lockComputer, .wipeComputer])
        for family in ["iPhone", "iPad"] {
            #expect(MDMCommand.appleBusinessCommands(for: .mobileDevice, family: family, offersLock: true)
                    == [.clearPasscode, .enableLostMode, .playLostModeSound, .disableLostMode, .wipeMobile])
        }
        for family in ["AppleTV", "Watch", "Vision", nil] {
            #expect(MDMCommand.appleBusinessCommands(for: .mobileDevice, family: family, offersLock: true) == [.wipeMobile])
        }
    }

    @Test("Lock's switch: off, Lock Computer is left out and nothing else changes")
    func lockSwitch() throws {
        #expect(AppleBusinessCommands.offersLock, "on from 2.14.0")
        #expect(MDMCommand.appleBusinessCommands(for: .computer, family: "Mac", offersLock: false) == [.wipeComputer])
        #expect(MDMCommand.appleBusinessCommands(for: .mobileDevice, family: "iPhone", offersLock: false)
                == MDMCommand.appleBusinessCommands(for: .mobileDevice, family: "iPhone", offersLock: true))
        let rig = AppleCommandRig(appleCommandServer(), offersLock: false)
        #expect(rig.model.commands(for: try AppleCommandRig.managed("TESTMAC0001")) == [.wipeComputer])
        #expect(AppleCommandRig(appleCommandServer(), offersLock: nil).model.offersAppleLock,
                "the app's model starts from the switch")
    }

    @Test("Through Apple Business: one organization, from the record; Apple School Manager has none")
    func oneOrganization() throws {
        let rig = AppleCommandRig(appleCommandServer())
        let model = rig.model
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        #expect(model.isAppleManagedSelection([mac]))
        #expect(model.appleCommandOrg(for: [mac])?.id == SavedData.businessID)
        #expect(model.commandProduct(for: [mac]) == .appleBusiness)

        let school = try AppleCommandRig.managed("TESTMAC0002", org: SavedData.schoolID)
        #expect(model.commands(for: school).isEmpty)
        #expect(model.commandRouteUnavailableReason(for: [school]) == "Apple School Manager has no device commands.")

        let two = model.commandRouteUnavailableReason(for: [mac, school])
        #expect(two?.contains("one organization at a time") == true)
        // never the toolbar's choice: a mixed selection gives no route
        #expect(model.commandConfirmation(.wipeComputer, reports: [mac, school]) == nil)
        // with a Jamf Pro record: not one route
        #expect(!model.isAppleManagedSelection([mac, Devices.mac()]))
        #expect(model.commandRouteUnavailableReason(for: [mac, Devices.mac()]) != nil)
    }

    @Test("Confirmations: names the organization; Wipe asks the number from two; Enable Lost Mode doesn't")
    func confirmations() throws {
        let rig = AppleCommandRig(appleCommandServer())
        let macs = try ["TESTMAC0001", "TESTMAC0002"].map { try AppleCommandRig.managed($0) }
        let wipeTwo = try #require(rig.model.commandConfirmation(.wipeComputer, reports: macs))
        #expect(wipeTwo.connectionLine != nil && wipeTwo.typedCount == 2 && wipeTwo.isDestructive && wipeTwo.opensSheet)
        // Lock goes to one Mac at a time (2.14.0)
        let lock = try #require(rig.model.commandConfirmation(.lockComputer, reports: [macs[0]]))
        #expect(lock.connectionLine != nil && lock.typedCount == nil && lock.isDestructive && lock.opensSheet)
        let one = try #require(rig.model.commandConfirmation(.wipeComputer, reports: [macs[0]]))
        #expect(one.connectionLine != nil && one.typedCount == nil && one.title == "Wipe Computer — TESTMAC0001")
        let phones = try ["TESTPHONE01", "TESTPHONE02"].map { try AppleCommandRig.managed($0, family: "iPhone") }
        let lost = try #require(rig.model.commandConfirmation(.enableLostMode, reports: phones))
        #expect(lost.connectionLine != nil && lost.typedCount == nil && lost.opensSheet)
        #expect(lost.problem() == "Enter a message, a phone number or both.")
        #expect(lost.problem(parameters: .init(phoneNumber: "+1 555 0100")) == nil)
        let sound = try #require(rig.model.commandConfirmation(.playLostModeSound, reports: phones))
        #expect(!sound.opensSheet, "a plain dialog")
        // the buttons the demo smoke tests press
        #expect(lock.actionTitle == "Lock Computer" && lost.actionTitle == "Enable Lost Mode")
        let disable = try #require(rig.model.commandConfirmation(.disableLostMode, reports: [phones[0]]))
        #expect(disable.actionTitle == "Disable Lost Mode" && !disable.opensSheet)
        let wipe = try #require(rig.model.commandConfirmation(.wipeMobile, reports: [phones[0]]))
        #expect(wipe.opensSheet && MDMCommand.wipeMobile.title(on: .appleBusiness) == "Wipe Device")
    }
}

// MARK: - Sending

@Suite("Apple Business: sending a command")
@MainActor
struct AppleCommandSendTests {

    @Test("Lock Computer: the request, Apple's status in the status bar, the Action entry, Check Again")
    func lock() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Acknowledged", nil)]) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let message = await rig.send(.lockComputer, [mac], parameters: .init(message: "Return to IT", phoneNumber: "+1 555 0100"))
        #expect(message == "Lock Computer: 1 acknowledged.\nThe unlock PIN is in Apple Business, on this Mac’s page.")
        let send = try #require(rig.sends.first)
        let attributes = try #require((body(send)?["data"] as? NSDictionary)?["attributes"] as? NSDictionary)
        #expect(attributes["commandType"] as? String == "DEVICE_LOCK")
        #expect(attributes["channel"] as? String == "DEVICE")
        #expect((attributes["targets"] as? [NSDictionary])?.first?["serialNumber"] as? String == "TESTMAC0001")
        #expect((attributes["commandParam"] as? NSDictionary)?["message"] as? String == "Return to IT")
        // the text shown on the device is never in the log
        for entry in rig.log.entries {
            let text = [entry.detail, entry.note ?? "", entry.request?.requestBody ?? ""].joined()
            #expect(!text.contains("Return to IT") && !text.contains("555 0100"), Comment(rawValue: entry.operation))
        }
        #expect(rig.actions.last?.detail == "Sent Lock Computer to 1 device")
        #expect(rig.model.lastAppleCommand(for: mac)?.line(for: "TESTMAC0001") == "acknowledged.")
        let again = try await rig.model.checkAppleCommandAgain(for: mac)
        #expect(again.hasPrefix("Lock Computer: TESTMAC0001: "))
        #expect(rig.sends.count == 1, "Check Again sends nothing")
    }

    @Test("A device that doesn't answer is waiting for the device: a warning, never a failure")
    func waiting() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Pending", nil)]) }))
        let message = await rig.send(.wipeComputer, [try AppleCommandRig.managed("TESTMAC0001")])
        #expect(message.hasPrefix("Wipe Computer: 1 waiting for the device."))
        #expect(rig.actions.last?.isFailure == false)
    }

    @Test("Never sent without the confirmation's approval, for another organization, another count, or twice")
    func approvals() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Acknowledged", nil)]) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let other = try AppleCommandRig.managed("TESTMAC0002")
        #expect(await rig.send(.wipeComputer, [mac], approval: .some(nil)).contains("Nothing was sent"))
        let approval = try rig.approve(.wipeComputer, [mac])
        let count = await rig.send(.wipeComputer, [mac, other], approval: approval)
        #expect(count == "The confirmation was for 1 device, not 2 devices. Nothing was sent.")
        let lock = try rig.approve(.lockComputer, [mac])
        #expect(await rig.send(.wipeComputer, [mac], approval: lock).contains("Nothing was sent"))
        #expect(rig.sends.isEmpty)
        let once = try rig.approve(.wipeComputer, [mac])
        #expect(await rig.send(.wipeComputer, [mac], approval: once) == "Wipe Computer: 1 acknowledged.")
        #expect(await rig.send(.wipeComputer, [mac], approval: once).contains("Nothing was sent"))
        #expect(rig.sends.count == 1, "the same approval sends once")

        // an approval made for another organization's client is refused by this one
        let foreign = AppleCommandRig(appleCommandServer())
        let foreignApproval = try foreign.approve(.wipeComputer, [try AppleCommandRig.managed("TESTMAC0001")])
        let target = MDMCommand.Target.appleBusiness(serial: "TESTMAC0001", kind: .computer)
        let pem = P256.Signing.PrivateKey().pemRepresentation
        let otherServer = appleCommandServer()
        // `.allowed`: the mock server only, and the destination check (not the
        // under-tests refusal, which would write to the release check's log) refuses it
        let client = ABMClient(clientID: "BUSINESSAPI.other", keyID: "key-9", privateKey: { pem }, session: otherServer.session,
                               commandsUnderTests: .allowed)
        await #expect(throws: (any Error).self) {
            _ = try await client.sendCommand(.wipeComputer, to: [target], approval: foreignApproval)
        }
        #expect(otherServer.requests.filter(isSend).isEmpty)
    }

    @Test("More than 100 devices go in groups of 100, one execution each")
    func groups() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { request in
            let count = ((body(request)?["data"] as? NSDictionary)?["attributes"] as? NSDictionary)?["targets"] as? [Any]
            return created(count?.count == 100 ? "EXEC1" : "EXEC2", accepted: count?.count ?? 0)
        }))
        let macs = try (1...150).map { try AppleCommandRig.managed(String(format: "TESTMAC%04d", $0)) }
        _ = await rig.send(.wipeComputer, macs)
        let sizes = rig.sends.compactMap { ((body($0)?["data"] as? NSDictionary)?["attributes"] as? NSDictionary)?["targets"] as? [Any] }
            .map(\.count)
        #expect(sizes == [100, 50])
    }

    @Test("After a server error the command is never sent again; Apple Business didn't confirm it")
    func serverError() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { _ in AppleFixtures.error(500, title: "Internal Server Error") }))
        let message = await rig.send(.wipeComputer, [try AppleCommandRig.managed("TESTMAC0001")])
        #expect(message.contains(MDMCommand.unconfirmedMessage))
        #expect(rig.sends.count == 1)
        #expect(rig.actions.last?.isFailure == false, "a warning: it may have been sent")
    }

    @Test("A 403 names the permission; nothing is repeated")
    func forbidden() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { _ in AppleFixtures.error(403, title: "Forbidden") }))
        let message = await rig.send(.lockComputer, [try AppleCommandRig.managed("TESTMAC0001")])
        #expect(message.contains("View and manage devices using built-in device management"))
        #expect(rig.sends.count == 1)
    }

    @Test("A device in Lost Mode (error 12078) is said plainly")
    func lostModeError() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTPHONE01", "Error", 12078)]) }))
        let message = await rig.send(.clearPasscode, [try AppleCommandRig.managed("TESTPHONE01", family: "iPhone")])
        #expect(message.contains(MDMCommand.inLostModeMessage))
    }

    @Test("Stopped while the status is read: sent, never failed, and said as a stop")
    func stopWhileWatching() async throws {
        // Stop is pressed once the command is sent: the first wait for its status ends the watch.
        let server = appleCommandServer()
        let virtual = VirtualClock().clock
        let rig = AppleCommandRig(server, clock: ABMClock(now: virtual.now, sleep: { _ in
            if server.requests.contains(where: isSend) { throw CancellationError() }
        }))
        let message = await rig.send(.lockComputer, [try AppleCommandRig.managed("TESTMAC0001")])
        #expect(message.hasPrefix("Stopped: 1 sent, 0 not sent."))
        #expect(rig.sends.count == 1)
        #expect(rig.actions.last?.isFailure == false)
    }

    @Test("Enable Lost Mode carries the message, phone number and footnote; Lost Mode's state dims the others")
    func lostMode() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTPHONE01", "Acknowledged", nil)]) }))
        let phone = try AppleCommandRig.managed("TESTPHONE01", family: "iPhone")
        let message = await rig.send(.enableLostMode, [phone],
                                     parameters: .init(message: "Lost", phoneNumber: "+1 555 0100", footnote: "Contoso IT"))
        #expect(message == "Enable Lost Mode: 1 acknowledged.")
        let param = ((body(try #require(rig.sends.first))?["data"] as? NSDictionary)?["attributes"] as? NSDictionary)?["commandParam"] as? NSDictionary
        #expect(param == ["message": "Lost", "phoneNumber": "+1 555 0100", "footnote": "Contoso IT"])

        let key = try #require(phone.mdm.value?.key)
        rig.model.appleManagedStates[key] = ABMManagedDeviceDetail(lostModeStatus: "ENABLED", isSupervised: true)
        #expect(rig.model.lostModeState(for: phone) == true)
        #expect(rig.model.commandInapplicability(.enableLostMode, for: phone) == "The device is already in Lost Mode.")
        #expect(rig.model.commandInapplicability(.clearPasscode, for: phone) == MDMCommand.inLostModeMessage)
        #expect(rig.model.commandInapplicability(.disableLostMode, for: phone) == nil)
        rig.model.appleManagedStates[key] = ABMManagedDeviceDetail(lostModeStatus: "DISABLED", isSupervised: false)
        #expect(rig.model.commandInapplicability(.disableLostMode, for: phone) == "Lost Mode needs a supervised device.")
        rig.model.appleManagedStates[key] = ABMManagedDeviceDetail(lostModeStatus: "DISABLED", isSupervised: true)
        #expect(rig.model.commandInapplicability(.playLostModeSound, for: phone) == "The device isn’t in Lost Mode.")
        rig.model.appleManagedStates[key] = nil
        #expect(rig.model.lostModeState(for: phone) == nil, "unknown, never off")
        #expect(rig.model.commandInapplicability(.disableLostMode, for: phone) == nil, "offered when unknown")
    }

    @Test("Just enrolled: while Apple's detail is \"not found\", Play Lost Mode Sound and Disable Lost Mode are dimmed")
    func detailNotFoundYet() async throws {
        let found = Flag()
        let rig = AppleCommandRig(appleServer { request in
            guard request.method == "GET", request.path == "/v1/mdmDevices/R-TESTPHONE02/details" else { return nil }
            if !found.isOn {
                return .json(404, #"{"errors":[{"status":"404","code":"NOT_FOUND","title":"The specified resource does not exist"}]}"#)
            }
            return .json(200, #"{"data":{"type":"mdmDeviceDetails","id":"TESTPHONE02","attributes":{"lostModeStatus":"ENABLED","isSupervised":true}}}"#)
        })
        let phone = try AppleCommandRig.managed("TESTPHONE02", family: "iPhone")
        #expect(try await rig.model.appleManagementDetail(for: phone) == nil)
        for command in [MDMCommand.playLostModeSound, .disableLostMode] {
            #expect(rig.model.commandInapplicability(command, for: phone) == LookupModel.appleDetailMissingReason)
        }
        #expect(LookupModel.appleDetailMissingReason
                == "Apple Business doesn’t have this device’s details yet. This can take a few minutes after enrollment.")
        // the other commands stay offered: Apple accepts some of them
        #expect(rig.model.commandInapplicability(.enableLostMode, for: phone) == nil)
        #expect(rig.model.commandInapplicability(.wipeMobile, for: phone) == nil)
        found.isOn = true
        #expect(try await rig.model.appleManagementDetail(for: phone)?.isInLostMode == true)
        #expect(rig.model.commandInapplicability(.disableLostMode, for: phone) == nil)
        #expect(rig.model.commandInapplicability(.playLostModeSound, for: phone) == nil)
    }

    @Test("The Wipe confirmation gets the Activation Lock check, as on every product")
    func wipeActivationLock() throws {
        let rig = AppleCommandRig(appleCommandServer())
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let confirmation = try #require(rig.model.commandConfirmation(.wipeComputer, reports: [mac]))
        #expect(rig.model.typedConfirmation(.wipeComputer, confirmation, reports: [mac]).activationLock != nil)
        let lock = try #require(rig.model.commandConfirmation(.lockComputer, reports: [mac]))
        #expect(rig.model.typedConfirmation(.lockComputer, lock, reports: [mac]).activationLock == nil)
    }
}

// MARK: - Under tests

@Suite("Apple Business and Lost Mode under tests")
@MainActor
struct AppleCommandUnderTestTests {

    private func activeGuards(_ log: TestRun.AttemptLog) -> UnderTestGuards {
        let on = ActionGuard(isActive: true, log: log)
        return UnderTestGuards(commands: on, appleWrites: on, secretReads: on, recordWrites: on)
    }

    @Test("Every Apple Business command is refused before anything is sent, and recorded",
          arguments: [(MDMCommand.lockComputer, "Mac"), (.wipeComputer, "Mac"), (.clearPasscode, "iPhone"),
                      (.enableLostMode, "iPhone"), (.playLostModeSound, "iPhone"), (.disableLostMode, "iPad"),
                      (.wipeMobile, "iPad")])
    func appleRefused(command: MDMCommand, family: String) async throws {
        let log = temporaryLog()
        let rig = AppleCommandRig(appleCommandServer(), underTest: activeGuards(log))
        let report = try AppleCommandRig.managed("TESTDEV0001", family: family)
        let message = await rig.send(command, [report], parameters: .init(message: "Lost"))
        #expect(message == UnderTest.refusal)
        #expect(rig.server.requests.isEmpty, "nothing reaches Apple, not even the sign-in")
        #expect(log.attempts().map(\.what) == ["\(command.title(on: .appleBusiness)) (Apple Business), 1 device"])
    }

    @Test("Checkpoint's Apple client refuses a command itself too")
    func clientRefuses() async throws {
        let log = temporaryLog()
        let server = appleCommandServer()
        let pem = P256.Signing.PrivateKey().pemRepresentation
        let client = ABMClient(clientID: "BUSINESSAPI.abc", keyID: "key-1", privateKey: { pem },
                               session: server.session, commandGuard: ActionGuard(isActive: true, log: log))
        let target = MDMCommand.Target.appleBusiness(serial: "TESTMAC0001", kind: .computer)
        await #expect(throws: TestRun.Refusal.self) { _ = try await client.sendCommand(.wipeComputer, to: [target], approval: nil) }
        #expect(server.requests.isEmpty)
        #expect(log.attempts().count == 1)
    }

    @Test("Every Lost Mode command on Jamf Pro is refused before anything is sent",
          arguments: [MDMCommand.enableLostMode, .playLostModeSound, .disableLostMode])
    func jamfLostModeRefused(command: MDMCommand) async throws {
        let log = temporaryLog()
        let harness = CommandHarness(underTest: activeGuards(log))
        let message = await harness.send(command, [Devices.mobile()])
        #expect(message == UnderTest.refusal)
        #expect(harness.sent.isEmpty)
        #expect(log.attempts().count == 1)
    }

    @Test("No Apple Business command or Lost Mode is a live command")
    func neverLive() {
        for command in [MDMCommand.enableLostMode, .disableLostMode, .playLostModeSound, .lockComputer, .wipeComputer, .clearPasscode] {
            #expect(!UnderTest.liveCommands.contains(command))
        }
    }
}

// MARK: - Jamf Pro Lost Mode

@Suite("Lost Mode on Jamf Pro, Jamf School and Intune")
@MainActor
struct LostModeTests {

    @Test("Jamf Pro: Enable, Play Sound and Disable through the MDM command endpoint, tied to the connection",
          arguments: [SavedData.proClientID, SavedData.platformID])
    func jamfPro(connection: UUID) async throws {
        let harness = CommandHarness()
        let iPad = Devices.mobile(on: connection)
        let confirmation = try #require(harness.model.commandConfirmation(.enableLostMode, reports: [iPad]))
        #expect(confirmation.connectionLine != nil && confirmation.destination != nil)
        let approval = try confirmation.approve(parameters: .init(message: "Return to the front desk"))
        _ = try await harness.model.sendCommand(.enableLostMode, reports: [iPad], approval: approval)
        let enable = try #require(harness.sent.last)
        // never the Classic API: Jamf Pro 11.28.0 removed Disable Lost Mode from it
        #expect(enable.path.hasSuffix("v2/mdm/commands"))
        #expect(enable.bodyString.contains("ENABLE_LOST_MODE"))
        #expect(enable.bodyString.contains("Return to the front desk"))
        #expect(enable.bodyString.contains("M-12"))
        #expect(await harness.send(.playLostModeSound, [iPad]) == nil)
        #expect(harness.sent.last?.path.hasSuffix("v2/mdm/commands") == true)
        #expect(harness.sent.last?.bodyString.contains("PLAY_LOST_MODE_SOUND") == true)
        #expect(await harness.send(.disableLostMode, [iPad]) == nil)
        #expect(harness.sent.last?.path.hasSuffix("v2/mdm/commands") == true)
        #expect(harness.sent.last?.bodyString.contains("DISABLE_LOST_MODE") == true)
        #expect(MDMCommand.enableLostMode.privileges(for: .mobileDevice).map(\.rawValue)
                == ["Send Mobile Device Lost Mode Command", "View MDM command information in Jamf Pro API"])
    }

    @Test("An unsupervised iPad is dimmed and skipped; the state comes from Jamf Pro's record")
    func supervisionAndState() async throws {
        let harness = CommandHarness()
        var iPad = Devices.mobile()
        guard case .found(var info) = iPad.mdm else { Issue.record("no record"); return }
        info.isSupervised = false
        info.lostModeEnabled = true
        iPad.mdm = .found(info)
        #expect(harness.model.commandInapplicability(.disableLostMode, for: iPad) == "Lost Mode needs a supervised device.")
        #expect(harness.model.lostModeState(for: iPad) == true)
        let confirmation = try #require(harness.model.commandConfirmation(.disableLostMode, reports: [iPad]))
        #expect(confirmation.isRefused, "no supervised device receives it")
        info.isSupervised = true
        info.lostModeEnabled = nil
        iPad.mdm = .found(info)
        #expect(harness.model.commandInapplicability(.disableLostMode, for: iPad) == nil, "unknown: offered")
    }

    @Test("Jamf School and Intune list Lost Mode dimmed, with the reason, and never send it",
          arguments: [(SavedData.schoolServerID, "Jamf School’s API has no Lost Mode."),
                      (SavedData.intuneID, "Enabling Lost Mode is in Microsoft Graph beta only; Checkpoint uses v1.0.")])
    func notAvailable(connection: UUID, reason: String) async throws {
        let harness = CommandHarness()
        let iPad = Devices.mobile(on: connection)
        #expect(harness.model.offers(.enableLostMode, for: iPad))
        #expect(harness.model.commandUnavailableReason(.enableLostMode, reports: [iPad]) == reason)
        #expect(await harness.send(.disableLostMode, [iPad]) == reason)
        #expect(harness.sent.isEmpty)
    }
}

// MARK: - Review fixes

@Suite("Apple Business: review fixes")
@MainActor
struct AppleCommandReviewTests {

    @Test("Stopped while the status is read is a stop, never a failure")
    func stopIsAStop() async throws {
        let server = appleCommandServer()
        let virtual = VirtualClock().clock
        let rig = AppleCommandRig(server, clock: ABMClock(now: virtual.now, sleep: { _ in
            if server.requests.contains(where: isSend) { throw CancellationError() }
        }))
        let report = try AppleCommandRig.managed("TESTMAC0001")
        let approval = try rig.approve(.lockComputer, [report])
        do {
            _ = try await rig.model.runCommand(.lockComputer, reports: [report], approval: approval)
            Issue.record("Expected a stop")
        } catch {
            #expect(Stopping.isStop(error), "shown in the status bar, not as “Couldn’t Send”")
            #expect(describe(error).hasPrefix("Stopped: 1 sent, 0 not sent."))
        }
    }

    @Test("Not confirmed by Apple: its own title, never “Couldn’t Send”")
    func unconfirmedTitle() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { _ in AppleFixtures.error(503, title: "Unavailable") }))
        let report = try AppleCommandRig.managed("TESTMAC0001")
        let approval = try rig.approve(.wipeComputer, [report])
        do {
            _ = try await rig.model.runCommand(.wipeComputer, reports: [report], approval: approval)
            Issue.record("Expected a refusal")
        } catch let unconfirmed as UnconfirmedCommand {
            #expect(unconfirmed.title == "Wipe Computer Not Confirmed")
            #expect(unconfirmed.message.contains(MDMCommand.unconfirmedMessage))
        }
    }

    @Test("One confirmation answered twice sends once")
    func confirmationSendsOnce() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Acknowledged", nil)]) }))
        let report = try AppleCommandRig.managed("TESTMAC0001")
        let confirmation = try #require(rig.model.commandConfirmation(.lockComputer, reports: [report]))
        let first = try confirmation.approve()
        let second = try confirmation.approve()
        _ = await rig.send(.lockComputer, [report], approval: first)
        let again = await rig.send(.lockComputer, [report], approval: second)
        #expect(again.hasPrefix("This confirmation was already used."))
        #expect(rig.sends.count == 1)
    }

    @Test("Check Again updates only the devices whose last command it is")
    func checkAgainKeepsNewerCommands() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { request in
            request.bodyString.contains("PLAY_LOST_MODE_SOUND") ? created("EXEC2") : created("EXEC1", accepted: 2)
        }, read: { request in
            request.path.hasSuffix("EXEC1")
                ? status([("TESTPAD0001", "Acknowledged", nil), ("TESTPAD0002", "Acknowledged", nil)], id: "EXEC1")
                : status([("TESTPAD0002", "Pending", nil)], id: "EXEC2")
        }))
        let a = try AppleCommandRig.managed("TESTPAD0001", family: "iPad")
        let b = try AppleCommandRig.managed("TESTPAD0002", family: "iPad")
        _ = await rig.send(.clearPasscode, [a, b])
        _ = await rig.send(.playLostModeSound, [b])
        _ = try await rig.model.checkAppleCommandAgain(for: a)
        #expect(rig.model.lastAppleCommand(for: b)?.title == MDMCommand.playLostModeSound.title(on: .appleBusiness))
        #expect(rig.model.lastAppleCommand(for: b)?.result.executions.map(\.id) == ["EXEC2"])
    }

    @Test("An edited organization: its session reads go, and its rows take no command until looked up again")
    func editedOrganization() async throws {
        let rig = AppleCommandRig(appleCommandServer())
        let report = try AppleCommandRig.managed("TESTMAC0001")
        let id = SavedData.businessID
        rig.model.activationLockReads[LookupModel.activationLockKey(report)] = (nil, Date())
        rig.model.appleCommandRecords[LookupModel.appleCommandKey(orgID: id, serial: "TESTMAC0001")] =
            AppleCommandRecord(command: .lockComputer, title: "Lock Computer", orgID: id, result: MDMCommand.Result(command: "Lock Computer", outcomes: []))
        rig.model.appleManagedStates[try #require(report.mdm.value?.key)] = ABMManagedDeviceDetail()
        rig.model.forgetClients(for: id)
        #expect(rig.model.activationLockReads.isEmpty)
        #expect(rig.model.appleCommandRecords.isEmpty)
        #expect(rig.model.appleManagedStates.isEmpty)
        let message = try #require(rig.model.appleCommandUnavailableReason(for: [report]))
        #expect(message.hasSuffix("Look them up again before sending a command."))
        let sent = await rig.send(.lockComputer, [report], approval: .some(nil))
        #expect(sent.hasSuffix("Look them up again before sending a command."))
        #expect(rig.sends.isEmpty)
    }

    @Test("Only devices the command is offered for: an Apple TV gets no Clear Passcode")
    func onlyOfferedDevices() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTPAD0001", "Acknowledged", nil)]) }))
        let iPad = try AppleCommandRig.managed("TESTPAD0001", family: "iPad")
        let tv = try AppleCommandRig.managed("TESTTV00001", family: "AppleTV")
        let confirmation = try #require(rig.model.commandConfirmation(.clearPasscode, reports: [iPad, tv]))
        #expect(confirmation.deviceCount == 1)
        _ = await rig.send(.clearPasscode, [iPad, tv])
        let body = String(decoding: try #require(rig.sends.first?.body), as: UTF8.self)
        #expect(body.contains("TESTPAD0001") && !body.contains("TESTTV00001"))
    }

    @Test("JTKit's own refusal under tests doesn't depend on Checkpoint's guard")
    func independentLayers() {
        #expect(UnderTestGuards.off.isOffForMockServer)
        let inactive = UnderTestGuards(commands: .off, appleWrites: .off, secretReads: .off, recordWrites: .off)
        #expect(!inactive.isOffForMockServer, "an inactive guard isn’t a mock server’s say-so")
        #expect(LookupModel.appleCommandPolicy(for: inactive).refuses, "unit tests run under tests")
        #expect(!LookupModel.appleCommandPolicy(for: .off).refuses)
    }

    @Test("JTKit lets a record delete through only for a mock server or the release check's fence")
    func recordDeleteLayers() {
        let inactive = UnderTestGuards(commands: .off, appleWrites: .off, secretReads: .off, recordWrites: .off)
        #expect(LookupModel.recordDeletePolicy(for: inactive).refuses, "an inactive guard isn’t the fence")
        #expect(LookupModel.recordDeletePolicy(for: UnderTestGuards.shared).refuses)
        #expect(!LookupModel.recordDeletePolicy(for: .off).refuses)
        let fenced = UnderTestGuards.shared.allowingFencedRecordWrites()
        #expect(!LookupModel.recordDeletePolicy(for: fenced).refuses)
        #expect(!fenced.recordWrites.isActive)
        #expect(fenced.commands.isActive && fenced.appleWrites.isActive && fenced.secretReads.isActive,
                "the fence opens record changes only")
        #expect(LookupModel.appleCommandPolicy(for: fenced).refuses, "the fence doesn't open Apple commands")
    }

    @Test("A serial listed twice is one Activation Lock row")
    func activationLockRowsUnique() throws {
        let report = try AppleCommandRig.managed("TESTMAC0001")
        let check = ActivationLockCheck(reports: [report, report])
        #expect(check.serials == ["TESTMAC0001"])
    }
}

// MARK: - Apple HIG Review (2.13.0)

@Suite("Apple HIG Review 2.13: outcomes, Stop, Check Again, Try Again")
@MainActor
struct AppleCommandHIGTests {

    @Test("A device that hasn't answered is incomplete, never shown as done; acknowledged is done")
    func waitingIsIncomplete() async throws {
        let pending = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Pending", nil)]) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let waiting = try await pending.model.runCommand(.wipeComputer, reports: [mac], approval: pending.approve(.wipeComputer, [mac]))
        #expect(waiting.incomplete)
        let done = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Acknowledged", nil)]) }))
        let acknowledged = try await done.model.runCommand(.lockComputer, reports: [mac], approval: done.approve(.lockComputer, [mac]))
        #expect(!acknowledged.incomplete)
    }

    @Test("The status bar's outcome keeps “incomplete” for its inspector")
    func outcomeKeepsIncomplete() {
        let model = LookupModel(settings: Fixture().settings(), log: ActivityLog(), session: appleCommandServer().session, underTest: .off)
        model.report("Stopped: 1 sent, 0 not sent.", incomplete: true, for: ["TESTMAC0001"])
        #expect(model.outcome(for: ["TESTMAC0001"])?.incomplete == true)
        #expect(model.outcome(for: ["TESTMAC0001"])?.failed == false)
    }

    @Test("Stop while the status is read: the status bar offers it, and the command stays sent")
    func stopFromStatusBar() async throws {
        let server = appleCommandServer()
        let virtual = VirtualClock().clock
        // the status watch waits until Stop
        let rig = AppleCommandRig(server, clock: ABMClock(now: virtual.now, sleep: { _ in
            try await Task.sleep(for: .seconds(600))
        }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let approval = try rig.approve(.lockComputer, [mac])
        let model = rig.model
        let send = Task { try await model.runCommand(.lockComputer, reports: [mac], approval: approval) }
        for _ in 0..<400 where !(model.appleCommandProgress != nil && rig.sends.count == 1) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.appleCommandProgress?.hasPrefix("Lock Computer:") == true)
        model.stopAppleCommand()
        do {
            _ = try await send.value
            Issue.record("Expected a stop")
        } catch {
            #expect(Stopping.isStop(error))
            #expect(describe(error).hasPrefix("Stopped: 1 sent, 0 not sent."))
        }
        #expect(model.appleCommandProgress == nil)
        #expect(rig.sends.count == 1)
        #expect(rig.actions.last?.isFailure == false)
    }

    @Test("Check Again for several devices that got the same command; not when their commands differ")
    func bulkCheckAgain() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { request in
            request.bodyString.contains("PLAY_LOST_MODE_SOUND") ? created("EXEC2") : created("EXEC1", accepted: 2)
        }, read: { request in
            request.path.hasSuffix("EXEC1")
                ? status([("TESTPAD0001", "Acknowledged", nil), ("TESTPAD0002", "Pending", nil)], id: "EXEC1")
                : status([("TESTPAD0002", "Acknowledged", nil)], id: "EXEC2")
        }))
        let a = try AppleCommandRig.managed("TESTPAD0001", family: "iPad")
        let b = try AppleCommandRig.managed("TESTPAD0002", family: "iPad")
        _ = await rig.send(.clearPasscode, [a, b])
        #expect(rig.model.sharedAppleCommand(for: [a, b]) != nil)
        let reads = rig.server.requests.count
        let again = try await rig.model.checkAppleCommandAgain(for: [a, b])
        #expect(again.message == "Clear Passcode: 1 acknowledged, 1 waiting for the device.")
        #expect(again.incomplete)
        #expect(rig.sends.count == 1, "Check Again sends nothing")
        #expect(rig.server.requests.count > reads)
        _ = await rig.send(.playLostModeSound, [b])
        #expect(rig.model.sharedAppleCommand(for: [a, b]) == nil)
        await #expect(throws: (any Error).self) { try await rig.model.checkAppleCommandAgain(for: [a, b]) }
    }

    @Test("Activation Lock: “Reading…” while read; Try Again reads the failed devices again")
    func activationLockTryAgain() async throws {
        let model = LookupModel(settings: Fixture().settings(), log: ActivityLog(), session: appleCommandServer().session, underTest: .off)
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let check = model.activationLockCheck(for: [mac])
        #expect(check.state(of: "TESTMAC0001").label == "Reading…")
        await check.read { _ in throw LookupModel.ActionError(message: "Apple didn’t answer.") }
        #expect(check.state(of: "TESTMAC0001").label == "Unknown")
        #expect(check.failedReads == ["TESTMAC0001"])
        check.retryFailed()
        #expect(check.state(of: "TESTMAC0001") == .reading)
        #expect(check.failedReads.isEmpty)
        await check.read { _ in ABM.ActivationLock(isLocked: false) }
        #expect(check.state(of: "TESTMAC0001") == .disabled)
    }

    @Test("The Device menu's sections are named as the inspector's, also dimmed")
    func menuTitles() {
        var actions = DeviceActions()
        actions.appleTitle = "Apple Business"
        actions.recordTitle = "Jamf Pro"
        #expect(actions.dimmed.appleTitle == "Apple Business")
        #expect(actions.dimmed.recordTitle == "Jamf Pro")
        // the commands are "MDM Commands" everywhere, Apple Business included
        #expect(actions.dimmed.commandsTitle == "MDM Commands")
    }
}

/// A switch the fake Apple reads from its own thread.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

// MARK: - 2.13.1

/// A Mac in Apple's built-in device management, Apple's details for it, and
/// what the inspector says while Apple can't report them.
@MainActor
@Suite("2.13.1: Apple's built-in device management")
struct Release2131AppleTests {
    @Test("A Mac in Apple's list is a Mac: Wipe Computer, never Wipe Device", arguments: [
        ("PRODUCT_FAMILY_MAC", DeviceKind.computer), ("PRODUCT_FAMILY_IPHONE", .mobileDevice),
        ("PRODUCT_FAMILY_IPAD", .mobileDevice),
    ])
    func family(name: String, kind: DeviceKind) {
        let device = ABMManagedDevice(id: "R1", serialNumber: "TESTMAC0001", productFamily: name)
        #expect(device.kind == kind)
        if kind == .computer {
            #expect(MDMCommand.appleBusinessCommands(for: device.kind, family: "Mac", offersLock: false) == [.wipeComputer])
        }
    }

    @Test("Apple's server error for a Mac's details: one request, the Mac's sentence, state unknown")
    func detailsUnavailable() async throws {
        let rig = AppleCommandRig(appleServer { request in
            request.method == "GET" && request.path == "/v1/mdmDevices/R-TESTMAC0001/details"
                ? MockResponse(status: 500, headers: ["Content-Type": "text/html"],
                               body: Data("<html><body>500 Internal Server Error</body></html>".utf8))
                : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let key = try #require(mac.mdm.value?.key)
        rig.model.appleManagedStates[key] = ABMManagedDeviceDetail(deviceLockStatus: "UNLOCKED", isSupervised: true)
        do {
            _ = try await rig.model.appleManagementDetail(for: mac)
            Issue.record("Expected Apple's details to be unavailable")
        } catch {
            #expect(describe(error)
                    == "Apple Business can’t report this Mac’s state right now. It does this while a Mac is locked or being erased, and until its next check-in after an unlock.")
        }
        #expect(rig.server.requests.filter { $0.path.hasSuffix("/details") }.count == 1)
        #expect(rig.model.appleManagedState(for: mac) == nil, "unknown, not the last state read")
        #expect(!rig.model.appleDetailsMissing.contains(key))
        #expect(LookupModel.appleDetailUnavailableMessage(for: .mobileDevice)
                == "Apple Business can’t report this device’s state right now.")
    }

    @Test("Two readers of one device's details share one request")
    func oneRead() async throws {
        let rig = AppleCommandRig(appleServer { request in
            guard request.method == "GET", request.path == "/v1/mdmDevices/R-TESTMAC0002/details" else { return nil }
            var answer = MockResponse.json(200, #"{"data":{"type":"mdmDeviceDetails","id":"TESTMAC0002","attributes":{"deviceLockStatus":"UNLOCKED","isSupervised":true}}}"#)
            answer.delay = 0.3
            return answer
        })
        let mac = try AppleCommandRig.managed("TESTMAC0002")
        async let first = rig.model.appleManagementDetail(for: mac)
        async let second = rig.model.appleManagementDetail(for: mac)
        let answers = try await [first, second]
        #expect(answers.allSatisfy { $0?.isLocked == false })
        #expect(rig.server.requests.filter { $0.path.hasSuffix("/details") }.count == 1)
        // a later read is a new request
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.server.requests.filter { $0.path.hasSuffix("/details") }.count == 2)
    }
}

// MARK: - 2.14.0

/// Apple's details for a Mac: unlocked, supervised, checked in at `checkIn`.
private func macDetails(_ serial: String, checkIn: Date, supervised: Bool = true) -> MockResponse {
    let time = ISO8601DateFormatter().string(from: checkIn)
    return .json(200, #"{"data":{"type":"mdmDeviceDetails","id":"\#(serial)","attributes":{"deviceLockStatus":"UNLOCKED","isSupervised":\#(supervised),"lastCheckInDateTime":"\#(time)"}}}"#)
}

@Suite("2.14.0: Lock Computer through Apple Business")
@MainActor
struct Release2140LockTests {
    @Test("Offered for a Mac, before the erase; not for an iPhone or iPad")
    func offered() throws {
        #expect(AppleBusinessCommands.offersLock)
        let rig = AppleCommandRig(appleCommandServer(), offersLock: nil)
        #expect(rig.model.commands(for: try AppleCommandRig.managed("TESTMAC0001")) == [.lockComputer, .wipeComputer])
        #expect(!rig.model.commands(for: try AppleCommandRig.managed("TESTPHONE01", family: "iPhone")).contains(.lockComputer))
    }

    @Test("One Mac at a time: dimmed for two, with the reason, and never sent")
    func oneMac() async throws {
        let rig = AppleCommandRig(appleCommandServer())
        let macs = try ["TESTMAC0001", "TESTMAC0002"].map { try AppleCommandRig.managed($0) }
        #expect(rig.model.commandUnavailableReason(.lockComputer, reports: macs) == LookupModel.appleLockOneMacMessage)
        #expect(LookupModel.appleLockOneMacMessage
                == "Lock Computer through Apple Business goes to one Mac at a time: each Mac gets its own unlock PIN in Apple Business.")
        #expect(rig.model.commandUnavailableReason(.wipeComputer, reports: macs) == nil, "the Wipe goes to several")
        // one Mac and an iPhone: the Mac alone gets it
        let phone = try AppleCommandRig.managed("TESTPHONE01", family: "iPhone")
        #expect(rig.model.commandUnavailableReason(.lockComputer, reports: [macs[0], phone]) == nil)
        let approval = try rig.approve(.lockComputer, macs)
        #expect(await rig.send(.lockComputer, macs, approval: approval) == LookupModel.appleLockOneMacMessage)
        #expect(rig.sends.isEmpty)
    }

    @Test("Supervised Macs only; dimmed while Apple has no details yet")
    func supervisedAndDetails() async throws {
        let answer = Locked<MockResponse?>(nil)
        let rig = AppleCommandRig(appleServer { request in
            request.method == "GET" && request.path == "/v1/mdmDevices/R-TESTMAC0001/details" ? answer.value : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil, "offered before the details are read")
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now, supervised: false) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac)
                == "Lock Computer through Apple Business needs a supervised Mac.")
        #expect(rig.model.commandInapplicability(.wipeComputer, for: mac) == nil)
        answer.withLock { $0 = .json(404, #"{"errors":[{"status":"404","code":"NOT_FOUND","title":"Not found"}]}"#) }
        #expect(try await rig.model.appleManagementDetail(for: mac) == nil)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == LookupModel.appleDetailMissingReason)
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }

    @Test("Acknowledged: the PIN note, Lock dimmed, the Wipe still offered; unlocked after a later check-in")
    func locked() async throws {
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", "Acknowledged", nil)]) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let message = await rig.send(.lockComputer, [mac])
        #expect(message == "Lock Computer: 1 acknowledged.\nThe unlock PIN is in Apple Business, on this Mac’s page.")
        #expect(rig.model.appleLockRecord(for: mac)?.state == .locked)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in.")
        #expect(rig.model.commandInapplicability(.wipeComputer, for: mac) == nil)
        // a later command doesn't lose the lock
        _ = await rig.send(.wipeComputer, [mac])
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in.")
        // Apple's details: unlocked, but checked in before the lock: still locked
        let detail = ABMManagedDeviceDetail(lastCheckInDateTime: ISO8601DateFormatter().string(from: rig.time.now - 60),
                                            deviceLockStatus: "UNLOCKED", isSupervised: true)
        let orgID = SavedData.businessID
        rig.model.settleAppleLock(detail, orgID: orgID, serial: "TESTMAC0001")
        #expect(rig.model.appleLockRecord(for: mac)?.state == .locked)
        // checked in unlocked after the lock: someone entered the PIN
        rig.time.advance(120)
        let later = ABMManagedDeviceDetail(lastCheckInDateTime: ISO8601DateFormatter().string(from: rig.time.now),
                                           deviceLockStatus: "UNLOCKED", isSupervised: true)
        rig.model.settleAppleLock(later, orgID: orgID, serial: "TESTMAC0001")
        #expect(rig.model.appleLockRecord(for: mac) == nil)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }

    @Test("Unlocked through a details read after the lock")
    func unlockedByRead() async throws {
        let answer = Locked<MockResponse?>(nil)
        let rig = AppleCommandRig(appleServer { request in
            if isSend(request) { return created() }
            if request.method == "GET", request.path.hasPrefix("/v1/mdmCommandExecutions/") {
                return status([("TESTMAC0001", "Acknowledged", nil)])
            }
            return request.path == "/v1/mdmDevices/R-TESTMAC0001/details" ? answer.value : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        _ = await rig.send(.lockComputer, [mac])
        #expect(rig.model.appleLockRecord(for: mac)?.state == .locked)
        rig.time.advance(300)
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.appleLockRecord(for: mac) == nil)
    }

    @Test("Waiting: dimmed as waiting; Check Again turns it locked, or ends it when the Mac refused")
    func waiting() async throws {
        let word = Locked("Pending")
        let rig = AppleCommandRig(appleCommandServer(read: { _ in
            let current = word.value
            return status([("TESTMAC0001", current, current == "Error" ? 12021 : nil)])
        }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let message = await rig.send(.lockComputer, [mac])
        #expect(!message.contains("unlock PIN"), "the note follows the Mac's acknowledgment")
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == "A lock is already waiting for this Mac.")
        word.withLock { $0 = "Acknowledged" }
        let again = try await rig.model.checkAppleCommandAgain(for: mac)
        #expect(again.hasSuffix("\nThe unlock PIN is in Apple Business, on this Mac’s page."))
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == "The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in.")

        let refused = AppleCommandRig(appleCommandServer(read: { _ in
            let current = word.value
            return status([("TESTMAC0002", current, current == "Error" ? 12021 : nil)])
        }))
        let other = try AppleCommandRig.managed("TESTMAC0002")
        word.withLock { $0 = "Pending" }
        _ = await refused.send(.lockComputer, [other])
        #expect(refused.model.appleLockRecord(for: other)?.state == .waiting)
        word.withLock { $0 = "Error" }
        _ = try? await refused.model.checkAppleCommandAgain(for: other)
        #expect(refused.model.appleLockRecord(for: other) == nil)
        #expect(refused.model.commandInapplicability(.lockComputer, for: other) == nil)
    }

    @Test("Refused by Apple at the send: no lock is kept")
    func rejected() async throws {
        let rig = AppleCommandRig(appleCommandServer(send: { _ in created(accepted: 0, rejected: 1) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let message = await rig.send(.lockComputer, [mac])
        #expect(message.contains(ABM.unexplainedRejection))
        #expect(rig.model.appleLockRecord(for: mac) == nil)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }
}

// MARK: - 2.14.1

@Suite("2.14.1: the Lock bookkeeping")
@MainActor
struct Release2141LockTests {
    private static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    @Test("A waiting lock ends with a details read after the send that shows the Mac unlocked")
    func waitingSettledByRead() async throws {
        let answer = Locked<MockResponse?>(nil)
        let rig = AppleCommandRig(appleServer { request in
            if isSend(request) { return created() }
            if request.method == "GET", request.path.hasPrefix("/v1/mdmCommandExecutions/") {
                return status([("TESTMAC0001", "Pending", nil)])
            }
            return request.path == "/v1/mdmDevices/R-TESTMAC0001/details" ? answer.value : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        _ = await rig.send(.lockComputer, [mac])
        #expect(rig.model.appleLockRecord(for: mac)?.state == .waiting)
        // checked in before the send: still waiting
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now - 600) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.appleLockRecord(for: mac)?.state == .waiting)
        // checked in unlocked after it: no lock is waiting any more
        rig.time.advance(300)
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.appleLockRecord(for: mac) == nil)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }

    @Test("A waiting lock that a details read shows locked is locked")
    func waitingTurnedLocked() throws {
        let rig = AppleCommandRig(appleCommandServer())
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        let orgID = SavedData.businessID
        let sent = rig.time.now
        rig.model.appleLockRecords[LookupModel.appleCommandKey(orgID: orgID, serial: "TESTMAC0001")] =
            AppleLockRecord(state: .waiting, since: sent)
        rig.model.settleAppleLock(ABMManagedDeviceDetail(deviceLockStatus: "LOCKED", isSupervised: true),
                                  orgID: orgID, serial: "TESTMAC0001")
        #expect(rig.model.appleLockRecord(for: mac) == AppleLockRecord(state: .locked, since: sent))
    }

    @Test("Check Again keeps the time of the send: an unlock before it still ends the lock")
    func checkAgainKeepsSendTime() async throws {
        let word = Locked("Pending")
        let rig = AppleCommandRig(appleCommandServer(read: { _ in status([("TESTMAC0001", word.value, nil)]) }))
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        _ = await rig.send(.lockComputer, [mac])
        let waiting = try #require(rig.model.appleLockRecord(for: mac))
        #expect(waiting.state == .waiting)
        // the Mac locks, is unlocked with the PIN and checks in; then Check Again
        rig.time.advance(3600)
        let unlockedCheckIn = rig.time.now
        rig.time.advance(600)
        word.withLock { $0 = "Acknowledged" }
        _ = try await rig.model.checkAppleCommandAgain(for: mac)
        #expect(rig.model.appleLockRecord(for: mac) == AppleLockRecord(state: .locked, since: waiting.since))
        rig.model.settleAppleLock(ABMManagedDeviceDetail(lastCheckInDateTime: Self.stamp(unlockedCheckIn),
                                                         deviceLockStatus: "UNLOCKED", isSupervised: true),
                                  orgID: SavedData.businessID, serial: "TESTMAC0001")
        #expect(rig.model.appleLockRecord(for: mac) == nil, "the check-in came after the send")
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }

    @Test("An unconfirmed send: its own state and wording, no Check Again, ended by an unlocked check-in")
    func unconfirmed() async throws {
        let answer = Locked<MockResponse?>(nil)
        let rig = AppleCommandRig(appleServer { request in
            if isSend(request) { return .json(500, #"{"errors":[{"status":"500","code":"INTERNAL_ERROR"}]}"#) }
            return request.path == "/v1/mdmDevices/R-TESTMAC0001/details" ? answer.value : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        _ = await rig.send(.lockComputer, [mac])
        #expect(rig.sends.count == 1, "a send is never repeated")
        #expect(rig.model.appleLockRecord(for: mac)?.state == .unconfirmed)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == LookupModel.appleLockUnconfirmedReason)
        #expect(LookupModel.appleLockUnconfirmedReason.hasPrefix("A lock may already be waiting for this Mac"))
        // nothing at Apple to read again
        let record = try #require(rig.model.lastAppleCommand(for: mac))
        #expect(!record.canCheckAgain("TESTMAC0001"))
        await #expect(throws: (any Error).self) { _ = try await rig.model.checkAppleCommandAgain(for: mac) }
        #expect(!rig.server.requests.contains { $0.path.hasPrefix("/v1/mdmCommandExecutions/") })
        // the Mac checks in unlocked after the send: Lock is offered again
        rig.time.advance(300)
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.appleLockRecord(for: mac) == nil)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }

    @Test("Lock is dimmed while Apple can't report the Mac, also with no lock of this session")
    func unreported() async throws {
        let answer = Locked<MockResponse?>(MockResponse(status: 500, headers: ["Content-Type": "text/html"],
                                                        body: Data("<html><body>500</body></html>".utf8)))
        let rig = AppleCommandRig(appleServer { request in
            request.method == "GET" && request.path == "/v1/mdmDevices/R-TESTMAC0001/details" ? answer.value : nil
        })
        let mac = try AppleCommandRig.managed("TESTMAC0001")
        _ = try? await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == LookupModel.appleLockUnreportedReason)
        #expect(rig.model.commandInapplicability(.wipeComputer, for: mac) == nil, "the Wipe stays offered")
        answer.withLock { $0 = macDetails("TESTMAC0001", checkIn: rig.time.now) }
        _ = try await rig.model.appleManagementDetail(for: mac)
        #expect(rig.model.commandInapplicability(.lockComputer, for: mac) == nil)
    }
}
