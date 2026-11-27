import CryptoKit
import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// MARK: - Apple writes go to exactly what was confirmed (2.11.0)

@Suite("Apple writes: the confirmation's count")
@MainActor
struct AppleApprovalTests {
    static func approval(_ harness: AppleHarness, _ write: AppleWrite, for reports: [DeviceReport]) throws -> MDMCommand.Confirmation.Approval {
        let confirmation = try #require(harness.model.appleConfirmation(write, reports: reports))
        return try confirmation.approve(typedCount: "\(confirmation.deviceCount)")
    }

    @Test("Release confirmed for 1 device and sent with 2 in the rows: refused, nothing sent")
    func releaseCountDiffers() async throws {
        let harness = AppleHarness()
        let a = try AppleHarness.device("A"), b = try AppleHarness.device("B")
        let approval = try Self.approval(harness, .release, for: [a])
        let text = await message { try await harness.model.perform(.release, reports: [a, b], approval: approval) }
        #expect(text == "The confirmation was for 1 device, not 2 devices. Nothing was sent.")
        #expect(harness.activities.isEmpty)
    }

    @Test("Every Apple write needs an approval", arguments: [
        AppleWrite.release, .setServer("S1"), .setServer(nil), .cancelMigration,
    ])
    func needsApproval(write: AppleWrite) async throws {
        let harness = AppleHarness()
        let report = try AppleHarness.device("A", server: "S2",
                                             extra: #","mdmMigrationStatus":"REQUESTED","mdmMigrationDeadlineDateTime":"2030-01-01T00:00:00Z""#)
        let text = await message { try await harness.model.perform(write, reports: [report], approval: nil) }
        #expect(text == "This action needs a confirmation first. Nothing was sent.")
        #expect(harness.activities.isEmpty)
    }

    @Test("Assign with a matching approval goes to exactly the devices it counted")
    func matchingApproval() async throws {
        let harness = AppleHarness()
        let reports = try [AppleHarness.device("A"), AppleHarness.device("B"), AppleHarness.device("C", released: true)]
        harness.model.reports = reports
        let approval = try Self.approval(harness, .setServer("S1"), for: reports)
        #expect(approval.deviceCount == 2)
        try await harness.model.perform(.setServer("S1"), reports: reports, approval: approval)
        await harness.model.backgroundRefresh?.value
        #expect(harness.activities.count == 1)
        let body = harness.activities.first?.bodyString ?? ""
        #expect(body.contains("\"A\"") && body.contains("\"B\"") && !body.contains("\"C\""))
    }

    @Test("The action ends once Apple is done; the rows are read afterwards with the lookup's progress line")
    func refreshInBackground() async throws {
        let harness = AppleHarness()
        let reports = try [AppleHarness.device("A"), AppleHarness.device("B")]
        harness.model.reports = reports
        let approval = try Self.approval(harness, .setServer("S1"), for: reports)
        try await harness.model.perform(.setServer("S1"), reports: reports, approval: approval)
        #expect(harness.model.isLoading, "the inspectors stay dimmed while the rows are read")
        let refresh = try #require(harness.model.backgroundRefresh)
        await refresh.value
        #expect(!harness.model.isLoading)
        #expect(harness.model.totalLookups == 0)
    }

    @Test("Stop while Apple is watched: logged as sent with a warning, never as failed")
    func stopDuringWatch() async throws {
        let server = AppleActivityTests.activityServer(status: "IN_PROGRESS")
        let fixture = Fixture()
        fixture.secrets.setSecret(P256.Signing.PrivateKey().pemRepresentation, for: "abm.\(SavedData.businessID.uuidString)")
        // every wait is stopped: the watch's first wait ends with Stop
        let clock = ABMClock(now: { Date() }, sleep: { _ in throw CancellationError() })
        let log = ActivityLog()
        let model = LookupModel(settings: fixture.settings(), log: log, session: server.session, abmClock: clock, underTest: .off)
        let reports = try [AppleHarness.device("A"), AppleHarness.device("B")]
        model.reports = reports
        let confirmation = try #require(model.appleConfirmation(.setServer("S1"), reports: reports))
        let approval = try confirmation.approve(typedCount: "2")
        var thrown: (any Error)?
        do { try await model.perform(.setServer("S1"), reports: reports, approval: approval) } catch { thrown = error }
        await model.backgroundRefresh?.value
        let error = try #require(thrown)
        #expect(Stopping.isStop(error))
        #expect(describe(error) == "Stopped: 2 sent, 0 not sent.")
        let entry = try #require(log.entries.last { $0.category == "Action" })
        #expect(!entry.isFailure)
        #expect(entry.isWarning)
        #expect(entry.detail.contains("Stopped before Apple finished"))
    }
}

@Suite("Apple writes: Stop between two unassign activities")
@MainActor
struct StoppedUnassignTests {
    @Test("Stop while the second server's unassign waits: the first is sent, logged as a warning, never as failed")
    func stopBetweenActivities() async throws {
        let server = appleServer { request in
            if request.path == "/v1/orgDeviceActivities", request.method == "POST" {
                return request.bodyString.contains("\"S2\"")
                    ? MockResponse(status: 429, body: Data())
                    : .json(201, #"{"data":{"type":"orgDeviceActivities","id":"ACT-1","attributes":{"status":"IN_PROGRESS"}}}"#)
            }
            if request.path == "/v1/orgDeviceActivities/ACT-1" {
                return .json(200, #"{"data":{"type":"orgDeviceActivities","id":"ACT-1","attributes":{"status":"COMPLETED"}}}"#)
            }
            return nil
        }
        let fixture = Fixture()
        fixture.secrets.setSecret(P256.Signing.PrivateKey().pemRepresentation, for: "abm.\(SavedData.businessID.uuidString)")
        // the wait before retrying the second submit ends with Stop
        let clock = ABMClock(now: { Date() }, sleep: { _ in throw CancellationError() })
        let log = ActivityLog()
        let model = LookupModel(settings: fixture.settings(), log: log, session: server.session, abmClock: clock, underTest: .off)
        let reports = try [AppleHarness.device("A", server: "S1"), AppleHarness.device("B", server: "S2")]
        model.reports = reports
        let approval = try #require(model.appleConfirmation(.setServer(nil), reports: reports)).approve(typedCount: "2")
        var thrown: (any Error)?
        do { try await model.perform(.setServer(nil), reports: reports, approval: approval) } catch { thrown = error }
        await model.backgroundRefresh?.value
        #expect(describe(try #require(thrown)) == "Stopped: 1 sent, 1 not sent.")
        let entry = try #require(log.entries.last { $0.category == "Action" })
        #expect(!entry.isFailure)
        #expect(entry.isWarning)
    }
}

// MARK: - Stop ends a record removal and a site move (2.11.0)

@MainActor
@Suite("Stop ends a removal and a site move", .serialized)
struct StoppedRecordRunTests {
    static func macs(_ count: Int) -> [DeviceReport] {
        (1...count).map { Devices.mac("TESTMAC000\($0)", id: "\($0)") }
    }

    /// Runs `work` until the second record's wait shows, then clicks Stop.
    static func stopDuringWait(_ harness: CommandHarness, _ work: @escaping @MainActor () async throws -> Void) async throws -> String? {
        let task = Task { await message { try await work() } }
        for _ in 0..<500 where harness.model.waits.current.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.model.waits.statusText != nil, "the wait shows in the status bar")
        harness.model.waits.cancelAll()
        return await task.value
    }

    @Test("Delete Records stopped during the second record's wait: 1 removed, 2 not removed, the third never sent")
    func deleteStopped() async throws {
        let server = commandServer { request in
            request.method == "DELETE" && request.path.hasSuffix("/computers-inventory/2")
                ? .json(429, "{}", headers: ["Retry-After": "40"]) : nil
        }
        let harness = CommandHarness(server)
        let reports = Self.macs(3)
        let text = try await Self.stopDuringWait(harness) { try await harness.deleteRecords(reports) }
        #expect(text == "Stopped: 1 removed, 2 not removed.")
        #expect(!harness.sent.contains { $0.method == "DELETE" && $0.path.hasSuffix("/computers-inventory/3") })
        let entry = try #require(harness.actions.last)
        #expect(!entry.isFailure)
        #expect(entry.isWarning, "a stopped run is a warning, not done")
        #expect(entry.detail.contains("Stopped: 2 not removed"))
    }

    @Test("Change Site stopped during the second device's wait: the third isn't moved")
    func siteStopped() async throws {
        let server = commandServer { request in
            guard request.method == "PATCH" else { return nil }
            return request.path.hasSuffix("/computers-inventory-detail/2")
                ? .json(429, "{}", headers: ["Retry-After": "40"]) : .json(200, "{}")
        }
        let harness = CommandHarness(server)
        let reports = Self.macs(3)
        let text = try await Self.stopDuringWait(harness) { try await harness.model.setSite(reports: reports, to: "5") }
        #expect(text == "Stopped: 1 moved, 2 not moved.")
        #expect(!harness.sent.contains { $0.path.hasSuffix("/computers-inventory-detail/3") })
    }
}

// MARK: - Smaller fixes (2.11.0)

@Suite("2.11.0: smaller fixes")
@MainActor
struct SmallFixes211Tests {
    @Test("A PreStage removal that fails part of the way says the rest weren't changed and nothing was added")
    func prestageRemovalFails() async throws {
        let server = readServer { request in
            for id in ["1", "2", "3"] where request.path == "/api/v2/computer-prestages/\(id)/scope" && request.method == "GET" {
                return .json(200, #"{"versionLock":3,"assignments":[]}"#)
            }
            if request.path == "/api/v2/computer-prestages/1/scope/delete-multiple" { return .json(200, "{}") }
            if request.path == "/api/v2/computer-prestages/2/scope/delete-multiple" {
                return .json(409, #"{"httpStatus":409,"errors":[{"code":"OPTIMISTIC_LOCK_FAILED","description":"Locked"}]}"#)
            }
            return nil
        }
        let harness = CommandHarness(server)
        harness.model.mdmScope = .connection(SavedData.proClientID)
        func mac(_ serial: String, id: String, prestage: String) -> DeviceReport {
            var report = Devices.mac(serial, id: id)
            report.mdm = .found({ var info = report.mdm.value!; info.prestageID = prestage; return info }())
            return report
        }
        let reports = [mac("TESTSERIAL01", id: "1", prestage: "1"), mac("TESTSERIAL02", id: "2", prestage: "2")]
        harness.model.reports = reports
        let text = try #require(await message { try await harness.model.setPrestage(reports: reports, to: "3", kind: .computer) })
        #expect(text.hasPrefix("Removed 1 of 2 devices from their PreStage; the rest weren’t changed and none were added to PreStage 3"))
        #expect(!server.requests.contains { $0.method == "POST" && $0.path.hasSuffix("/3/scope") }, "nothing was added")
    }

    @Test("All Connections, a selection with no MDM record: says so, not Apple's built-in management")
    func recordlessSelection() {
        let harness = CommandHarness()
        harness.model.mdmScope = .allConnections
        let reports = [DeviceReport(serial: "TESTMAC0001"), DeviceReport(serial: "TESTMAC0002")]
        #expect(harness.model.mdmActionUnavailableReason(for: reports) == "None of the selected devices have an MDM record.")
    }

    @Test("The filter for devices without a record names the scope: \"No MDM record\" across connections")
    func filterLabel() {
        #expect(DeviceFilters.Issue.appleBusinessOnly.label(mdmLabel: "MDM") == "No MDM record")
        #expect(DeviceFilters.Issue.appleBusinessOnly.label(mdmLabel: "Jamf School") == "No Jamf School record")
    }

    @Test("No lookup starts while an inspector action runs")
    func noLookupDuringAction() async {
        let harness = CommandHarness()
        harness.model.beginAction()
        #expect(harness.model.isBusy)
        await harness.model.lookUp(serialsText: "TESTMAC0001")
        #expect(harness.model.reports.isEmpty)
        harness.model.endAction()
        #expect(!harness.model.isBusy)
    }

    @Test("A second lookup doesn't start while one runs")
    func oneLookupAtATime() async {
        let harness = CommandHarness()
        harness.model.isLoading = true
        await harness.model.lookUp(serialsText: "TESTMAC0001")
        #expect(harness.model.reports.isEmpty)
    }

    @Test("An unreadable Apple list leaves the MDM connections loaded, and a save into it is refused")
    func unreadableAppleList() throws {
        let fixture = Fixture(apple: "not json")
        let settings = fixture.settings()
        #expect(settings.abmOrgs.isEmpty)
        #expect(!settings.mdmConnections.isEmpty, "the other list still loads")
        #expect(settings.listProblem?.hasPrefix("The saved Apple organizations couldn’t be read") == true)
        #expect(throws: (any Error).self) { try settings.connections.save(CheckpointConnection.new(for: .appleBusinessManager)) }
        try settings.connections.save(CheckpointConnection.new(for: .jamfPro))
        #expect(fixture.data("abmOrgs") == Data("not json".utf8), "the unreadable list is never written")
    }

    @Test("An unreadable MDM list leaves the Apple organizations loaded")
    func unreadableMDMList() throws {
        let fixture = Fixture(mdm: "not json")
        let settings = fixture.settings()
        #expect(settings.mdmConnections.isEmpty)
        #expect(!settings.abmOrgs.isEmpty)
        #expect(settings.listProblem?.hasPrefix("The saved MDM connections couldn’t be read") == true)
    }
}
