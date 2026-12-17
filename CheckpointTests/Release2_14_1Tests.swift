import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

@MainActor
@Suite("A connection edited in place")
struct EditedConnectionTests {
    @Test("Jamf Pro rows read before the edit take no command, delete or secret read until looked up again")
    func jamfProRows() async throws {
        let harness = CommandHarness()
        let mac = Devices.mac()
        // before the edit the rows act as usual
        #expect(harness.model.mdmActionUnavailableReason(for: [mac]) == nil)

        harness.model.forgetClients(for: SavedData.proClientID)
        let reason = try #require(harness.model.mdmActionUnavailableReason(for: [mac]))
        #expect(reason.hasSuffix("Look them up again before acting on their records."))
        #expect(await harness.send(.wipeComputer, [mac], pin: "123456") == reason)
        #expect(await harness.send(.blankPush, [mac]) == reason)
        await #expect(throws: (any Error).self) { try await harness.deleteRecords([mac]) }
        await #expect(throws: (any Error).self) { _ = try await harness.model.fileVaultRecoveryKey(for: mac) }
        let info = try #require(mac.mdm.value)
        #expect(throws: (any Error).self) { _ = try harness.model.actingConnection(for: info) }
        #expect(harness.sent.isEmpty, "nothing reaches the server saved now")
    }

    @Test("A rename keeps the rows: the server is the same")
    func renameOnly() {
        let harness = CommandHarness()
        harness.model.forgetClients(for: SavedData.proClientID, keepingReads: true)
        #expect(harness.model.mdmActionUnavailableReason(for: [Devices.mac()]) == nil)
    }

    @Test("Another connection's rows are untouched by the edit")
    func otherConnection() {
        let harness = CommandHarness()
        harness.model.forgetClients(for: SavedData.proPasswordID)
        #expect(harness.model.mdmActionUnavailableReason(for: [Devices.mac()]) == nil)
    }
}
