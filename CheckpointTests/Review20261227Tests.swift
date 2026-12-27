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

// MARK: - Apple data kept on a row

@Suite("A refresh never replaces a row's Apple data with an older read")
@MainActor
struct AppleDataKeptTests {

    /// An organization read at `capturedAt` that holds the device on `server`.
    static func snapshot(_ serial: String, server: String, capturedAt: Date) throws -> ABMSnapshot {
        let device = try #require(try AppleHarness.device(serial).abm.value?.device)
        return ABMSnapshot(devices: [serial: device], serverIDBySerial: [serial: server], servers: [], capturedAt: capturedAt)
    }

    /// A row whose Apple data was read at `readAt`, assigned to S-NEW.
    static func row(_ serial: String, readAt: Date?) throws -> DeviceReport {
        var report = try AppleHarness.device(serial, server: "S-NEW")
        guard case .found(var info) = report.abm else { return report }
        info.readAt = readAt
        report.abm = .found(info)
        return report
    }

    @Test("A row read from Apple after the organization's last read keeps its data, and Apple isn't asked again")
    func keepsNewer() async throws {
        let harness = AppleHarness(appleServer())
        harness.model.abmScope = .organization(SavedData.businessID)
        let now = harness.time.now
        harness.model.abmSnapshots[SavedData.businessID] = try Self.snapshot("TESTKEEP01", server: "S-OLD",
                                                                              capturedAt: now.addingTimeInterval(-3_600))
        harness.model.reports = [try Self.row("TESTKEEP01", readAt: now.addingTimeInterval(-60))]
        await harness.model.refreshRows(["TESTKEEP01"])
        #expect(harness.model.reports[0].abm.value?.mdmServerID == "S-NEW")
        #expect(!harness.server.requests.contains { $0.path.hasPrefix("/v1/orgDevices") }, "no request to Apple for the row")
    }

    @Test("A row from that same read, or an older one, takes the organization's read as before",
          arguments: [-3_600.0, -7_200.0])
    func takesSnapshot(offset: Double) async throws {
        let harness = AppleHarness(appleServer())
        harness.model.abmScope = .organization(SavedData.businessID)
        let now = harness.time.now
        harness.model.abmSnapshots[SavedData.businessID] = try Self.snapshot("TESTKEEP01", server: "S-OLD",
                                                                              capturedAt: now.addingTimeInterval(-3_600))
        harness.model.reports = [try Self.row("TESTKEEP01", readAt: now.addingTimeInterval(offset))]
        await harness.model.refreshRows(["TESTKEEP01"])
        #expect(harness.model.reports[0].abm.value?.mdmServerID == "S-OLD")
        #expect(harness.model.reports[0].abm.value?.readAt == now.addingTimeInterval(-3_600))
    }

    @Test("A small lookup that asked Apple itself marks the row with its time; the refresh after it keeps that read")
    func lookupThenRefresh() async throws {
        let server = appleServer { request in
            if request.path == "/v1/mdmServers" { return .json(200, #"{"data":[{"id":"S-NEW","attributes":{"serverName":"New"}}]}"#) }
            if request.path == "/v1/orgDevices", let filter = request.queryValue("filter[serialNumber]") {
                let items = filter.split(separator: ",").map { #"{"type":"orgDevices","id":"\#($0)","attributes":\#(AppleFixtures.device(String($0)))}"# }
                return .json(200, #"{"data":[\#(items.joined(separator: ","))]}"#)
            }
            if request.path.hasSuffix("/relationships/assignedServer") { return .json(200, #"{"data":{"type":"mdmServers","id":"S-NEW"}}"#) }
            return nil
        }
        let harness = AppleHarness(server)
        harness.model.abmScope = .organization(SavedData.businessID)
        // the organization was read an hour ago, when the device was on S-OLD
        harness.model.abmSnapshots[SavedData.businessID] = try Self.snapshot("TESTKEEP01", server: "S-OLD",
                                                                              capturedAt: harness.time.now.addingTimeInterval(-3_600))
        await harness.model.lookUp(serialsText: "TESTKEEP01")
        #expect(harness.model.reports.first?.abm.value?.mdmServerID == "S-NEW")
        #expect(harness.model.reports.first?.abm.value?.readAt == harness.time.now)
        let asked = server.requests.count
        await harness.model.refreshRows(["TESTKEEP01"])
        #expect(harness.model.reports.first?.abm.value?.mdmServerID == "S-NEW", "not back to the read of an hour ago")
        #expect(server.requests.count == asked, "and nothing more is asked of Apple")
    }

    @Test("Without a time on the row, or for another organization's read, nothing is kept")
    func rule() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let times = [SavedData.businessID: now]
        #expect(LookupModel.keepsAppleData(try Self.row("A1B2C3D4", readAt: now.addingTimeInterval(1)).abm, snapshotTimes: times))
        #expect(!LookupModel.keepsAppleData(try Self.row("A1B2C3D4", readAt: now).abm, snapshotTimes: times))
        #expect(!LookupModel.keepsAppleData(try Self.row("A1B2C3D4", readAt: nil).abm, snapshotTimes: times))
        #expect(!LookupModel.keepsAppleData(try Self.row("A1B2C3D4", readAt: now.addingTimeInterval(1)).abm,
                                            snapshotTimes: [SavedData.schoolID: now]))
        #expect(!LookupModel.keepsAppleData(.notFound, snapshotTimes: times))
    }
}

// MARK: - Import

@Suite("Import: the separator that comes first in the line")
@MainActor
struct ImportSeparatorTests {

    @Test("The first column ends at whichever separator comes first")
    func firstSeparator() {
        // a comma-separated line with a tab in a later column
        #expect(LookupModel.parseImportedList("TESTSER001,Front desk\tiPad") == ["TESTSER001"])
        // a semicolon-separated line with a comma in a later column
        #expect(LookupModel.parseImportedList("TESTSER002;Desk, second floor") == ["TESTSER002"])
        // a tab-separated line with a comma in a later column, as before
        #expect(LookupModel.parseImportedList("TESTSER003\tDesk, second floor") == ["TESTSER003"])
        #expect(LookupModel.parseImportedList("TESTSER004") == ["TESTSER004"])
    }
}
