import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// The fixes of 27 December: a command the server didn't confirm, the Lost
// Mode state after a send that ended in an error, Apple data kept on a row,
// the confirmation for removing the other record, Undo Clear across a Demo
// Mode switch, and the separator of an imported file.

// MARK: - A command the server didn't confirm

@Suite("A command the server didn't confirm")
@MainActor
struct UnconfirmedMDMCommandTests {

    /// Signs in normally; answers the command itself with `status`.
    static func harness(commandStatus status: Int) -> CommandHarness {
        CommandHarness(commandServer { request in
            guard request.method == "POST", !request.path.hasSuffix("/token") else { return nil }
            return .json(status, "{}")
        })
    }

    /// The error of a send, as the views get it.
    static func failure(_ harness: CommandHarness, _ command: MDMCommand, _ reports: [DeviceReport]) async -> ActionFailure? {
        do {
            let approval = harness.model.commandConfirmation(command, reports: reports)
                .flatMap { try? CommandHarness.approve($0) }
            try await harness.model.sendCommand(command, reports: reports, approval: approval)
            return nil
        } catch {
            return ActionFailure(error, title: "Couldn’t Send \(command.title)")
        }
    }

    @Test("A server error after the request left shows as Not Confirmed on Jamf Pro, Jamf School and Intune",
          arguments: [SavedData.proClientID, SavedData.schoolServerID, SavedData.intuneID])
    func notConfirmed(connection: UUID) async throws {
        let harness = Self.harness(commandStatus: 503)
        let failure = try #require(await Self.failure(harness, .updateInventory, [Devices.mobile(on: connection)]))
        #expect(failure.title.hasSuffix("Not Confirmed"))
        #expect(!failure.title.contains("Couldn’t Send"))
        #expect(failure.message.contains("TESTIPAD001"))
        // The activity log says it as a warning, not as a failure.
        #expect(harness.actions.last.map { ($0.operation + " " + $0.detail).contains("not confirmed") } == true)
    }

    @Test("A refusal still shows as Couldn’t Send",
          arguments: [SavedData.proClientID, SavedData.schoolServerID, SavedData.intuneID])
    func refused(connection: UUID) async throws {
        let harness = Self.harness(commandStatus: 400)
        let failure = try #require(await Self.failure(harness, .updateInventory, [Devices.mobile(on: connection)]))
        #expect(failure.title.hasPrefix("Couldn’t Send"))
    }

    @Test("Not confirmed for one device wins over a failure for another")
    func mixed() {
        let targets = ["TESTIPAD001", "TESTIPAD002"].map { MDMCommand.Target.jamfPro(serial: $0, id: "12", kind: .mobileDevice) }
        let result = MDMCommand.Result(command: "Update Inventory", outcomes: [
            .init(target: targets[0], outcome: .failed("Refused.")),
            .init(target: targets[1], outcome: .unconfirmed),
        ])
        let error = LookupModel.commandError(title: "Update Inventory", message: "lines", result)
        #expect((error as? UnconfirmedCommand)?.title == "Update Inventory Not Confirmed")
        let failed = MDMCommand.Result(command: "Update Inventory", outcomes: [.init(target: targets[0], outcome: .failed("Refused."))])
        #expect(LookupModel.commandError(title: "Update Inventory", message: "lines", failed) is LookupModel.ActionError)
    }

    @Test("Lost Mode’s state on the row is forgotten when the send ends in an error or isn’t confirmed",
          arguments: [400, 503])
    func lostModeForgotten(status: Int) async throws {
        let harness = Self.harness(commandStatus: status)
        var iPad = Devices.mobile()
        guard case .found(var info) = iPad.mdm else { Issue.record("no record"); return }
        info.isSupervised = true
        info.lostModeEnabled = true
        iPad.mdm = .found(info)
        harness.model.reports = [iPad]
        #expect(await Self.failure(harness, .disableLostMode, [iPad]) != nil)
        #expect(harness.model.lostModeState(for: harness.model.reports[0]) == nil)
    }

    @Test("A command the connection can’t carry sends nothing and keeps the state")
    func nothingSent() async throws {
        let harness = CommandHarness()
        var iPad = Devices.mobile(on: SavedData.schoolServerID)
        guard case .found(var info) = iPad.mdm else { Issue.record("no record"); return }
        info.lostModeEnabled = false
        iPad.mdm = .found(info)
        harness.model.reports = [iPad]
        #expect(await harness.send(.enableLostMode, [iPad]) != nil)
        #expect(harness.sent.isEmpty)
        #expect(harness.model.lostModeState(for: harness.model.reports[0]) == false)
    }
}
