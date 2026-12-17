import Foundation
import JTKit
@testable import Checkpoint

// Record removals and Apple writes take the approval of their confirmation,
// tied to their connection (JTKit 2.0.0). These answer it as a person does,
// for tests that call a write directly rather than through its screen.

extension MDMCommand.ConfirmedAction {
    /// The answered confirmation of this action for `count` items.
    func answered(count: Int = 1, destination: MDMCommand.Destination?) throws -> MDMCommand.Confirmation.Approval {
        try MDMCommand.Confirmation(action: title, subject: nil, count: count, message: "", irreversible: false,
                                    connectionName: "Lab", isDestructive: true)
            .confirming(self, destination: destination).approve()
    }
}

extension ABMClient {
    /// A write sent after answering its confirmation for its devices.
    @discardableResult
    func submitActivity(_ type: ActivityType, serials: [String], mdmServerID: String? = nil,
                        migrationDeadline: Date? = nil) async throws -> String? {
        try await submitActivity(type, serials: serials, mdmServerID: mdmServerID, migrationDeadline: migrationDeadline,
                                 approval: try MDMCommand.ConfirmedAction.apple(type)
                                    .answered(count: max(serials.count, 1), destination: commandDestination))
    }
}

extension LookupModel {
    /// The answered confirmation of an Apple write for up to these devices,
    /// tied to their organization.
    func answeredAppleWrite(_ type: ABM.ActivityType, reports: [DeviceReport]) throws -> MDMCommand.Confirmation.Approval {
        try MDMCommand.ConfirmedAction.apple(type).answered(
            count: max(reports.count, 1),
            destination: appleActionOrg(for: reports).flatMap { makeABMClient(for: $0) }?.commandDestination)
    }

    func setMDMServer(reports: [DeviceReport], to serverID: String?) async throws {
        try await setMDMServer(reports: reports, to: serverID,
                               approval: try answeredAppleWrite(serverID == nil ? .unassign : .assign, reports: reports))
    }

    func releaseFromABM(reports: [DeviceReport]) async throws {
        try await releaseFromABM(reports: reports, approval: try answeredAppleWrite(.release, reports: reports))
    }

    func scheduleMigration(reports: [DeviceReport], to serverID: String, deadline: Date) async throws {
        try await scheduleMigration(reports: reports, to: serverID, deadline: deadline,
                                    approval: try answeredAppleWrite(.assignWithMigrationDeadline, reports: reports))
    }

    func updateMigrationDeadline(reports: [DeviceReport], deadline: Date) async throws {
        try await updateMigrationDeadline(reports: reports, deadline: deadline,
                                          approval: try answeredAppleWrite(.updateMigrationDeadline, reports: reports))
    }

    func cancelMigration(reports: [DeviceReport]) async throws {
        try await cancelMigration(reports: reports, approval: try answeredAppleWrite(.cancelMigration, reports: reports))
    }
}
