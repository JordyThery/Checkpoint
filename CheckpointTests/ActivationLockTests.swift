import CryptoKit
import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// 2.13.0: every Wipe confirmation shows each device's Activation Lock, read
// from Apple whichever product sends the wipe; Unknown, never Disabled, when
// Apple wasn't asked or didn't say; never holds the confirmation.

/// Jamf Pro, Jamf School and Intune that accept every command, and an Apple
/// Business organization that answers Activation Lock by serial.
private func lockServer() -> MockServer {
    commandServer { request in
        let path = request.path
        if path == AppleFixtures.tokenPath { return .json(200, AppleFixtures.token) }
        guard path.hasPrefix("/v1/orgDevices/"), path.hasSuffix("/activationLockStatus") else { return nil }
        let serial = path.split(separator: "/")[2]
        let locked = #"{"data":{"type":"activationLockStatus","id":"X","attributes":{"isLocked":true,"lockType":"USER"}}}"#
        let free = #"{"data":{"type":"activationLockStatus","id":"X","attributes":{"isLocked":false,"lockType":"NONE"}}}"#
        switch serial {
        case "LOCKEDMAC01", "LOCKEDPAD01": return .json(200, locked)
        case "FREEMAC0001", "FREEPAD0001": return .json(200, free)
        // Apple's documented server error for an internal lock state
        case "QUIRKMAC001": return AppleFixtures.error(500, title: "Internal Server Error")
        case "DENIEDMAC01": return AppleFixtures.error(403, title: "Forbidden")
        default: return AppleFixtures.error(404, title: "Not Found")
        }
    }
}

@MainActor
private struct LockHarness {
    let server: MockServer
    let model: LookupModel
    let time = VirtualClock()

    init(_ server: MockServer = lockServer()) {
        self.server = server
        let fixture = Fixture()
        for id in [SavedData.proClientID, SavedData.proPasswordID, SavedData.platformID,
                   SavedData.schoolServerID, SavedData.intuneID] {
            fixture.secrets.setSecret("SECRET-client", for: "jamf.\(id.uuidString)")
        }
        fixture.secrets.setSecret(P256.Signing.PrivateKey().pemRepresentation, for: "abm.\(SavedData.businessID.uuidString)")
        model = LookupModel(settings: fixture.settings(), log: ActivityLog(), session: server.session,
                            abmClock: time.clock, underTest: .off)
    }

    var lockReads: [RecordedRequest] { server.requests.filter { $0.path.hasSuffix("/activationLockStatus") } }

    /// A Mac on the given connection, in the Business organization unless `inApple` is false.
    static func mac(_ serial: String, inApple: Bool = true, on connection: UUID = SavedData.proClientID) throws -> DeviceReport {
        try withApple(Devices.mac(serial, on: connection), inApple: inApple)
    }

    static func iPad(_ serial: String, inApple: Bool = true, on connection: UUID = SavedData.proClientID) throws -> DeviceReport {
        try withApple(Devices.mobile(serial, on: connection), inApple: inApple)
    }

    private static func withApple(_ mdm: DeviceReport, inApple: Bool) throws -> DeviceReport {
        guard inApple else {
            var report = mdm
            report.abm = .notFound
            return report
        }
        var report = try AppleHarness.device(mdm.serial)
        report.mdm = mdm.mdm
        return report
    }
}

@Suite("Activation Lock in the Wipe confirmation")
@MainActor
struct ActivationLockTests {

    @Test("Every Wipe opens the sheet, also for one device; other commands keep their dialog")
    func wipeOpensSheet() throws {
        let harness = LockHarness()
        let mac = try LockHarness.mac("FREEMAC0001")
        #expect(harness.model.commandConfirmation(.wipeComputer, reports: [mac])?.opensSheet == true)
        let pad = try LockHarness.iPad("FREEPAD0001")
        #expect(harness.model.commandConfirmation(.wipeMobile, reports: [pad])?.opensSheet == true)
        #expect(harness.model.commandConfirmation(.blankPush, reports: [mac])?.opensSheet == false)
        #expect(harness.model.commandConfirmation(.restartMobile, reports: [pad])?.opensSheet == false)
        // JTKit's rules unchanged: one device names the connection, no number to type
        let confirmation = try #require(harness.model.commandConfirmation(.wipeMobile, reports: [pad]))
        #expect(confirmation.typedCount == nil && confirmation.connectionLine != nil)
    }

    @Test("Each product's Wipe gets the check, from Apple, for the receiving devices only",
          arguments: [SavedData.proClientID, SavedData.platformID, SavedData.schoolServerID, SavedData.intuneID])
    func everyProduct(connection: UUID) throws {
        let harness = LockHarness()
        let reports = [try LockHarness.iPad("LOCKEDPAD01", on: connection), try LockHarness.mac("FREEMAC0001", on: connection)]
        let confirmation = try #require(harness.model.commandConfirmation(.wipeMobile, reports: reports))
        let typed = harness.model.typedConfirmation(.wipeMobile, confirmation, reports: reports)
        // the Mac doesn't receive Wipe Device
        #expect(typed.activationLock?.serials == ["LOCKEDPAD01"])
    }

    @Test("No check, and no Apple read, for any other command")
    func notForOtherCommands() async throws {
        let harness = LockHarness()
        let mac = try LockHarness.mac("LOCKEDMAC01")
        for command in [MDMCommand.lockComputer, .blankPush, .restartComputer, .shutDownComputer, .unmanage] {
            guard let confirmation = harness.model.commandConfirmation(command, reports: [mac]) else { continue }
            #expect(harness.model.typedConfirmation(command, confirmation, reports: [mac]).activationLock == nil, "\(command)")
        }
        #expect(harness.model.wipeReceivers(.lockComputer, reports: [mac]).isEmpty)
        #expect(harness.lockReads.isEmpty)
    }

    @Test("Before anything is read: Unknown for every device, with the reason; the confirmation isn't held")
    func startsUnknown() throws {
        let harness = LockHarness()
        var released = try AppleHarness.device("RELEASED001", released: true)
        released.mdm = Devices.mac("RELEASED001").mdm
        var failed = Devices.mac("FAILEDMAC01")
        failed.abm = .failed("HTTP 500")
        let reports = [try LockHarness.mac("LOCKEDMAC01"), try LockHarness.mac("OUTSIDEMAC1", inApple: false), released, failed]
        let check = harness.model.activationLockCheck(for: reports)
        #expect(check.state(of: "LOCKEDMAC01") == .reading)
        #expect(check.state(of: "OUTSIDEMAC1") == .unknown(ActivationLockState.notInOrganization))
        #expect(check.state(of: "RELEASED001") == .unknown(ActivationLockState.released))
        #expect(check.state(of: "FAILEDMAC01") == .unknown(ActivationLockState.lookupFailed))
        // “Reading…” while Apple is asked, Unknown when settled: never Disabled
        #expect(check.state(of: "LOCKEDMAC01").label == "Reading…")
        for serial in check.serials where serial != "LOCKEDMAC01" {
            #expect(check.state(of: serial).label == "Unknown", "\(serial) is never Disabled before Apple says so")
        }
        #expect(check.warning == nil)
        // the sheet can be answered at once
        let confirmation = try #require(harness.model.commandConfirmation(.wipeComputer, reports: reports))
        #expect(throws: Never.self) { try confirmation.approve(typedCount: "4", pin: "123456", pinAgain: "123456") }
        #expect(harness.lockReads.isEmpty, "nothing read before the sheet reads")
    }

    @Test("Read from Apple: enabled warns, disabled is Disabled, no answer or a failure is Unknown")
    func reads() async throws {
        let harness = LockHarness()
        let reports = try ["LOCKEDMAC01", "FREEMAC0001", "QUIRKMAC001", "DENIEDMAC01", "NOTINORG001"].map { try LockHarness.mac($0) }
        let check = harness.model.activationLockCheck(for: reports)
        await check.read { try await harness.model.activationLock(for: $0) }
        #expect(check.state(of: "LOCKEDMAC01").label == "Enabled")
        #expect(check.state(of: "LOCKEDMAC01").detail == "User lock. Clearing it needs the owner’s Apple Account.")
        #expect(check.state(of: "FREEMAC0001") == .disabled)
        #expect(check.state(of: "QUIRKMAC001") == .unknown(ActivationLockState.notReported))
        #expect(check.state(of: "NOTINORG001") == .unknown(ActivationLockState.notReported))
        guard case .unknown(let reason) = check.state(of: "DENIEDMAC01") else {
            Issue.record("a refused read isn't Unknown")
            return
        }
        #expect(!reason.isEmpty)
        #expect(check.enabledCount == 1)
        #expect(check.warning?.hasPrefix("Activation Lock is enabled on 1 of these devices. After the wipe, each stays locked to its Apple Account") == true)
        #expect(harness.lockReads.count >= 5)
    }

    @Test("The warning for one device and for several")
    func warningText() {
        #expect(ActivationLockCheck.warning(enabled: 0, of: 3) == nil)
        #expect(ActivationLockCheck.warning(enabled: 1, of: 1)
                == "Activation Lock is enabled. After the wipe, the device stays locked to its Apple Account: it can’t be set up again until someone signs in with that account or the lock is removed.")
        #expect(ActivationLockCheck.warning(enabled: 2, of: 5)?.hasPrefix("Activation Lock is enabled on 2 of these devices.") == true)
    }

    @Test("Closing the sheet stops the reads: devices not read yet stay Unknown")
    func stops() async throws {
        let harness = LockHarness()
        let reports = try ["LOCKEDMAC01", "FREEMAC0001"].map { try LockHarness.mac($0) }
        let check = harness.model.activationLockCheck(for: reports)
        await check.read { report in
            if report.serial == "LOCKEDMAC01" { throw CancellationError() }
            return ABM.ActivationLock(isLocked: false)
        }
        #expect(check.state(of: "LOCKEDMAC01") == .reading)
        #expect(check.state(of: "FREEMAC0001") == .reading)
        // still being read: “Reading…”, never Disabled
        #expect(check.state(of: "FREEMAC0001").label == "Reading…")
    }

    @Test("A status read in the last few minutes is shown again without a read; an older one isn't")
    func reuse() async throws {
        let harness = LockHarness()
        let mac = try LockHarness.mac("LOCKEDMAC01")
        _ = try await harness.model.activationLock(for: mac)
        let reads = harness.lockReads.count
        let check = harness.model.activationLockCheck(for: [mac])
        #expect(check.state(of: "LOCKEDMAC01").isEnabled)
        await check.read { try await harness.model.activationLock(for: $0) }
        #expect(harness.lockReads.count == reads, "nothing read again")
        #expect(harness.model.recentActivationLock(for: mac, now: Date().addingTimeInterval(LookupModel.activationLockReuse + 1)) == nil)
        // another organization's device with the same serial isn't reused
        var other = mac
        other.abm = .notFound
        #expect(harness.model.recentActivationLock(for: other) == nil)
    }
}
