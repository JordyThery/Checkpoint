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
