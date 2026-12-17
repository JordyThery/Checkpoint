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

@MainActor
@Suite("2.14.1: texts")
struct Release2141TextTests {
    @Test("The PIN footer fits the command and the count")
    func pinFooter() {
        #expect(CommandConfirmationSheet.pinFooter(wipe: false, count: 1)
                == "Needed to unlock the Mac afterward. You can look it up later with Show Device Lock PIN.")
        #expect(CommandConfirmationSheet.pinFooter(wipe: false, count: 3)
                == "Needed to unlock the Macs afterward. Every selected Mac gets the same PIN. You can look it up later with Show Device Lock PIN.")
        #expect(CommandConfirmationSheet.pinFooter(wipe: true, count: 1)
                == "Needed to unlock the Mac after the erase. Keep it somewhere safe: Checkpoint doesn’t save it.")
    }

    @Test("The number's footer says what it counts")
    func countFooter() {
        #expect(CommandConfirmationSheet.countFooter(.commandDevices, count: 3, action: "Wipe Computer")
                == "Type 3 to confirm that the command goes to 3 devices.")
        #expect(CommandConfirmationSheet.countFooter(.records, count: 3, action: "Delete Records")
                == "Type 3 to confirm: Delete Records, 3 records.")
        #expect(CommandConfirmationSheet.countFooter(.appleDevices, count: 2, action: "Release")
                == "Type 2 to confirm: Release, 2 devices.")
        let delete = MDMCommand.Confirmation(action: "Delete Records", subject: nil, count: 2, message: "", irreversible: true,
                                             connectionName: "Lab", isDestructive: true)
        #expect(TypedConfirmation(confirmation: delete, action: .deleteRecord, reports: []).counting == .records)
        #expect(TypedConfirmation(confirmation: delete, action: .command(.deleteRecord), reports: []).counting == .records)
        #expect(TypedConfirmation(confirmation: delete, action: .command(.wipeComputer), reports: []).counting == .commandDevices)
        #expect(LookupModel.recordCount(1) == "1 record" && LookupModel.recordCount(2) == "2 records")
    }

    @Test("An action's failure keeps its own title; an unconfirmed send gets its own")
    func failureTitle() {
        struct Failed: LocalizedError { var errorDescription: String? { "Jamf Pro refused it." } }
        let failure = ActionFailure(Failed(), title: "Couldn’t Change Site")
        #expect(failure.title == "Couldn’t Change Site" && failure.message == "Jamf Pro refused it.")
        #expect(ActionFailure(Failed(), title: nil).title == "Action Failed")
        let unconfirmed = UnconfirmedCommand(title: "Lock Computer Not Confirmed", message: "It may have been sent.")
        #expect(ActionFailure(unconfirmed, title: "Couldn’t Send Lock Computer").title == "Lock Computer Not Confirmed")
    }
}
