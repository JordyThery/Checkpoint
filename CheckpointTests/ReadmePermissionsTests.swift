import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// The README's Permissions tables against what the code asks for, both ways:
// every permission the code needs has a row, and every row is one the code
// needs. Jamf Pro: the privilege JTKit names when Jamf Pro refuses each read
// and write Checkpoint makes, and for commands the privileges of
// `MDMCommand.commands(for:product:)`. Platform API: the same, as Jamf
// Account names them. Jamf School: the API-key method of each request sent.
// Intune: `Graph.Permission.required(method:path:)` for each request. Apple
// has no permission in the code, so only the table's form is checked there.

@MainActor
@Suite("README permissions")
struct ReadmePermissionsTests {
    private nonisolated static let serial = "TESTMAC0001"
    private nonisolated static let udid = "00008130-001A2B3C4D5E6F70"

    // MARK: README

    struct Row: Equatable {
        let permission: String
        let neededFor: String
        let endpoint: String
        var isRequired: Bool { neededFor.hasPrefix("**Required.**") }
    }

    /// The tables under `## Permissions`, by their `###` heading.
    private static func tables() throws -> [String: [Row]] {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let readme = try String(contentsOf: repository.appendingPathComponent("README.md"), encoding: .utf8)
        let start = try #require(readme.range(of: "\n## Permissions\n"))
        let rest = readme[start.upperBound...]
        let section = rest.range(of: "\n## ").map { rest[..<$0.lowerBound] } ?? rest
        var tables: [String: [Row]] = [:]
        var heading = ""
        for line in section.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("### ") {
                heading = String(line.dropFirst(4))
                tables[heading] = []
            } else if line.hasPrefix("| "), !line.hasPrefix("| Permission |") {
                let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                    .dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
                try #require(cells.count == 3, "\(line)")
                tables[heading, default: []].append(Row(permission: cells[0], neededFor: cells[1], endpoint: cells[2]))
            }
        }
        return tables
    }

    private static func rows(_ heading: String) throws -> [Row] {
        try #require(try tables()[heading], "no “\(heading)” table in the README")
    }

    @Test("The README has one well-formed table per connection, required rows first")
    func wellFormed() throws {
        let tables = try Self.tables()
        #expect(Set(tables.keys) == ["Apple Business and Apple School Manager", "Jamf Pro", "Jamf Platform API",
                                     "Jamf School", "Microsoft Entra / Intune"])
        for (heading, rows) in tables {
            #expect(!rows.isEmpty, "\(heading)")
            #expect(rows.first?.isRequired == true, "\(heading): no required row")
            for row in rows {
                #expect(row.isRequired || row.neededFor.hasPrefix("Optional. "), "\(heading): \(row.permission)")
                #expect(row.endpoint.hasPrefix("`") && row.endpoint.hasSuffix("`"), "\(heading): \(row.permission)")
            }
            let firstOptional = rows.firstIndex { !$0.isRequired } ?? rows.count
            #expect(rows[firstOptional...].allSatisfy { !$0.isRequired }, "\(heading): required rows come first")
            #expect(Set(rows.map(\.permission)).count == rows.count, "\(heading): a permission listed twice")
        }
    }

    // MARK: Jamf Pro and the Platform API

    /// A Jamf Pro that signs in and then refuses everything with HTTP 400,
    /// which no call reads as "none" (some read a 403 or 404 that way), so
    /// each request's privileges come back on its error. A PreStage's own
    /// scope answers, so a scope change goes on to the write.
    private static func refusingServer() -> MockServer {
        readServer { request in
            if request.path.hasSuffix("/jamf-pro-version") { return .json(200, #"{"version":"11.33.0"}"#) }
            if request.method == "GET", request.path.range(of: #"-prestages/[^/]+/scope$"#, options: .regularExpression) != nil {
                return .json(200, #"{"versionLock":1,"assignments":[]}"#)
            }
            return .json(400, #"{"httpStatus":400,"errors":[{"code":"INVALID_FIELD"}]}"#)
        }
    }

    private static func jamf(_ server: MockServer, _ method: MDMAuthMethod) throws -> JamfPlatform.Client {
        try JamfPlatform.Client(connection: proConnection(method).connection, secret: { "SECRET-client" },
                                recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"))
    }

    /// The privileges JTKit names when Jamf Pro refuses `operation`.
    private static func privileges(_ operation: () async throws -> Void) async -> Set<String> {
        do {
            try await operation()
            Issue.record("Expected Jamf Pro to refuse the request")
            return []
        } catch let error as JamfPlatform.APIError {
            #expect(!error.privileges.isEmpty, "a request without its privilege: \(error)")
            return Set(error.privileges.map(\.rawValue))
        } catch {
            Issue.record("Unexpected error: \(error)")
            return []
        }
    }

    /// The lookup's two reads: without them no lookup works.
    private static func batchPrivileges(_ jamf: JamfPlatform.Client) async throws -> Set<String> {
        let computers = try await jamf.computers(serials: [serial], sections: JamfClient.computerSections)
        let mobiles = try await jamf.mobileDevices(serials: [serial], sections: JamfClient.mobileDeviceSections)
        let failures = Array(computers.failures.values) + Array(mobiles.failures.values)
        #expect(failures.count == 2)
        return Set(failures.flatMap(\.privileges).map(\.rawValue))
    }

    /// Privileges JTKit's calls don't carry, though Jamf Pro's API description
    /// names them for the same request (checked 2026-12-03 against Jamf's
    /// developer reference): the rows the code has no machine-readable source for.
    private static let documentedOnly: Set<String> = [
        // `v1/jamf-management-framework/redeploy/{id}`, with Send Computer Remote Command to Install Package
        JamfPro.Privilege.readComputerCheckIn.rawValue,
        // `v2/local-admin-password/settings`, with Read User-Initiated Enrollment
        JamfPro.Privilege.updateLocalAdminPasswordSettings.rawValue,
        // `v1/ddm/{id}/sync`: Send Blank Push carries it, but a refused sync
        // falls back to another command instead of failing, so its error
        // never reaches the caller
        JamfPro.Privilege.sendDeclarativeManagementCommand.rawValue,
    ]

    /// Every privilege Checkpoint's Jamf Pro calls need: `required` is the
    /// lookup's reads, `all` adds every other read, write and command.
    private static func neededPrivileges(_ method: MDMAuthMethod) async throws -> (required: Set<String>, all: Set<String>) {
        let jamf = try jamf(refusingServer(), method)
        let required = try await batchPrivileges(jamf)
        var all = required
        // The calls `JamfClient` makes, one each.
        let reads: [() async throws -> Void] = [
            { _ = try await jamf.preStages(.computer) }, { _ = try await jamf.preStages(.mobileDevice) },
            { _ = try await jamf.preStageScope(.computer) }, { _ = try await jamf.preStageScope(.mobileDevice) },
            { try await jamf.addToPreStage(.computer, id: "1", serials: [serial]) },
            { try await jamf.removeFromPreStage(.mobileDevice, id: "1", serials: [serial]) },
            { _ = try await jamf.deviceEnrollmentServerIDs() }, { _ = try await jamf.deviceEnrollmentInstanceBySerial() },
            { _ = try await jamf.deviceComplianceEnabled() },
            { _ = try await jamf.deviceCompliance(.computer, id: "1") }, { _ = try await jamf.deviceCompliance(.mobileDevice, id: "1") },
            { _ = try await jamf.ddmStatusItems(managementID: "m-1", kind: .computer) },
            { _ = try await jamf.ddmStatusItems(managementID: "m-1", kind: .mobileDevice) },
            { _ = try await jamf.declaration(id: "d-1", kind: .computer) },
            { _ = try await jamf.declaration(id: "d-1", kind: .mobileDevice) },
            { _ = try await jamf.sites() },
            { try await jamf.setSite("1", computerID: "1") }, { try await jamf.setSite("1", mobileDeviceID: "1") },
            { _ = try await jamf.departmentNames() }, { _ = try await jamf.buildingNames() },
            { try await jamf.setAssetTag("LAB-01", computerID: "1") }, { try await jamf.setAssetTag("LAB-01", mobileDeviceID: "1") },
            { try await jamf.deleteComputer(id: "1") }, { try await jamf.deleteMobileDevice(id: "1") },
            { _ = try await jamf.fileVaultKey(computerID: "1") }, { _ = try await jamf.recoveryLockPassword(computerID: "1") },
            { _ = try await jamf.deviceLockPIN(computerID: "1") },
            { _ = try await jamf.localAdminAccounts(managementID: "m-1") },
            { _ = try await jamf.localAdminPassword(managementID: "m-1",
                                                    account: JamfPro.LocalAdminAccount(username: "admin", guid: "", source: "MDM")) },
        ]
        for kind in [JamfClassic.GroupKind.computer, .mobileDevice] {
            for smart in [true, false] {
                all.formUnion(await privileges {
                    _ = try await jamf.classicGroupMembers(JamfClassic.Group(id: "1", name: "Lab", isSmart: smart, kind: kind))
                })
            }
        }
        for read in reads { all.formUnion(await privileges(read)) }
        // The rotation time is read with `try?`, so its refusal never shows:
        // the one privilege its call carries.
        all.insert(JamfPro.Privilege.readUserInitiatedEnrollment.rawValue)
        // Commands, as Checkpoint offers them; the MDM command endpoint also
        // needs View MDM command information.
        for kind in [Checkpoint.DeviceKind.computer, .mobileDevice] {
            for command in MDMCommand.commands(for: kind, product: .jamfPro) {
                all.insert(command.privilege(for: kind.commandKind).rawValue)
            }
        }
        all.insert(JamfPro.Privilege.viewMDMCommandInformation.rawValue)
        return (required, all.union(documentedOnly))
    }

    @Test("Jamf Pro table: the privileges Checkpoint's requests and commands need, required as the code needs them")
    func jamfProTable() async throws {
        let rows = try Self.rows("Jamf Pro")
        let needed = try await Self.neededPrivileges(.apiClient)
        #expect(Set(rows.map(\.permission)) == needed.all)
        #expect(Set(rows.filter(\.isRequired).map(\.permission)) == needed.required)
        // Every name is one of JTKit's privilege table.
        let names = Set(JamfPro.Privilege.allNamesForTests)
        for row in rows { #expect(names.contains(row.permission), "\(row.permission)") }
    }

    /// Jamf Account's name for the permission a Jamf Pro privilege's request
    /// needs through the gateway: Jamf's permissions map, and where it is per
    /// endpoint the gateway's own specification (checked 2026-12-03).
    private static let platformPermission: [String: String] = {
        let devicesRead = "Devices — Read (`devices:read`)"
        let devicesUpdate = "Devices — Update (`devices:update`)"
        let groups = "Device groups — Read (`device-groups:read`)"
        let preStageRead = "PreStage enrollments — Read (`prestage-enrollments:read`)"
        let preStageUpdate = "PreStage enrollments — Update (`prestage-enrollments:update`)"
        let actions = "Device actions — Execute (`device-actions:execute`)"
        let destructive = "Destructive device actions — Execute (`destructive-device-actions:execute`)"
        let p = JamfPro.Privilege.self
        let pairs: [(JamfPro.Privilege, String)] = [
            (p.readComputers, devicesRead), (p.readMobileDevices, devicesRead),
            (p.updateComputers, devicesUpdate), (p.updateMobileDevices, devicesUpdate),
            (p.readSmartComputerGroups, groups), (p.readStaticComputerGroups, groups),
            (p.readSmartMobileDeviceGroups, groups), (p.readStaticMobileDeviceGroups, groups),
            (p.readComputerPreStageEnrollments, preStageRead), (p.readMobileDevicePreStageEnrollments, preStageRead),
            (p.updateComputerPreStageEnrollments, preStageUpdate), (p.updateMobileDevicePreStageEnrollments, preStageUpdate),
            (p.readDeviceEnrollmentProgramInstances, "Automated Device Enrollment connection — Read (`device-enrollment-program-instances:read`)"),
            (p.readSites, "Sites — Read (`sites:read`)"),
            (p.readDepartments, "Departments — Read (`departments:read`)"),
            (p.readBuildings, "Buildings — Read (`buildings:read`)"),
            (p.readDeviceComplianceInformation, "Conditional access device compliance — Read (`device-compliance-information:read`)"),
            (p.readConditionalAccess, "Intune conditional access configuration — Read (`conditional-access:read`)"),
            (p.viewDiskEncryptionRecoveryKey, "FileVault recovery key — Read (`disk-encryption-recovery-key:read`)"),
            (p.viewRecoveryLock, "Recovery lock password — Read (`recovery-lock:read`)"),
            (p.viewComputerDeviceLockPin, "Device lock PIN — Read (`computer-device-lock-pin:read`)"),
            (p.viewLocalAdminPassword, "Local Admin Passwords (LAPS) — Read (`local-admin-passwords:read`)"),
            // `pro/v2/local-admin-password/settings` takes only this through the gateway
            (p.readUserInitiatedEnrollment, "Local Admin Passwords (LAPS) — Update (`local-admin-passwords:update`)"),
            (p.updateLocalAdminPasswordSettings, "Local Admin Passwords (LAPS) — Update (`local-admin-passwords:update`)"),
            (p.readComputerCheckIn, "Device check-in configuration — Read (`computer-check-in:read`)"),
            // the gateway's `pro/v2/mdm/commands`: DEVICE_LOCK and erase are
            // destructive, every other command type a device action
            (p.viewMDMCommandInformation, actions), (p.sendDeclarativeManagementCommand, actions),
            (p.sendComputerRestartCommand, actions), (p.sendComputerShutDownCommand, actions),
            (p.sendMobileDeviceRestartDeviceCommand, actions), (p.sendMobileDeviceShutDownCommand, actions),
            (p.sendMobileDeviceRemovePasscodeCommand, actions), (p.sendComputerInstallPackageCommand, actions),
            (p.sendComputerRemoteLockCommand, destructive), (p.sendMobileDeviceRemoteLockCommand, destructive),
            (p.sendComputerRemoteWipeCommand, destructive), (p.sendMobileDeviceRemoteWipeCommand, destructive),
            (p.sendComputerUnmanageCommand, destructive), (p.unmanageMobileDevices, destructive),
            // the Classic API's mobile device command
            (p.sendInventoryRequestsToMobileDevices, destructive),
            (p.deleteComputers, destructive), (p.deleteMobileDevices, destructive),
        ]
        return Dictionary(pairs.map { ($0.0.rawValue, $0.1) }, uniquingKeysWith: { first, _ in first })
    }()

    @Test("Platform API table: the same requests as Jamf Account names their permissions, plus the platform's own reads")
    func platformTable() async throws {
        let rows = try Self.rows("Jamf Platform API")
        let needed = try await Self.neededPrivileges(.platformGateway)
        // Renew MDM Profile isn't offered over the gateway (JTKit refuses it).
        let all = needed.all.subtracting([JamfPro.Privilege.sendRenewMDMProfileCommand.rawValue])
        var expected = Set(all.map { Self.platformPermission[$0] ?? "unmapped: \($0)" })
        let required = Set(needed.required.map { Self.platformPermission[$0] ?? "unmapped: \($0)" })
        // The platform's own APIs, with JTKit's names for their permissions:
        // the device inventory (Restart, Shut Down, declaration status),
        // declaration reporting and Blueprints.
        let platformOnly = [JamfPlatform.Permission.devicesRead, JamfPlatform.Permission.declarationsRead,
                            JamfPlatform.Permission.blueprintsRead, JamfPlatform.Client.deviceActionsPermission]
        for scope in platformOnly {
            #expect(rows.contains { $0.permission.hasSuffix("(`\(scope)`)") }, "\(scope)")
        }
        expected.formUnion(rows.filter { row in platformOnly.contains { row.permission.hasSuffix("(`\($0)`)") } }.map(\.permission))
        #expect(Set(rows.map(\.permission)) == expected)
        #expect(Set(rows.filter(\.isRequired).map(\.permission)) == required)
    }

    // MARK: Jamf School

    /// Jamf School has no privilege in the code: the API-key method for each
    /// request JTKit sends, as Jamf School names it.
    private static func schoolMethod(_ request: RecordedRequest) -> String {
        let device = "/api/devices/\(udid)"
        return switch (request.method, request.path) {
        case ("GET", "/api/locations"): "Get locations"
        case ("GET", "/api/devices"): "Get devices"
        case ("GET", device): "Get device details"
        case ("GET", "/api/devices/groups"): "Get device groups"
        case ("GET", "/api/dep"): "Get Automated Device Enrollment devices"
        case ("POST", device + "/details"): "Update details"
        case ("PUT", "/api/devices/migrate"): "Move devices"
        case ("POST", device + "/refresh"): "Refresh device inventory"
        case ("POST", device + "/restart"): "Restart device"
        case ("POST", device + "/wipe"): "Wipe device"
        case ("POST", device + "/unenroll"): "Unenroll device"
        case ("DELETE", device + "/"): "Delete device"
        default: "unmapped: \(request.method) \(request.path)"
        }
    }

    @Test("Jamf School table: the API-key methods of the requests Checkpoint sends")
    func jamfSchoolTable() async throws {
        let server = MockServer { _ in .json(200, #"{"code":200,"devices":[],"locations":[],"groups":[],"placeholders":{}}"#) }
        var config = MDMConnection(name: "School", product: .jamfSchool)
        config.baseURL = "https://school.example.com"
        config.account = "999001"
        let school = try #require(JamfSchoolClient(config: config, secret: "SECRET-api-key", session: server.session))

        // Test Connection and a lookup: what no connection works without.
        _ = try? await school.verify()
        _ = try? await school.fleet()
        let required = Set(server.requests.map(Self.schoolMethod))

        _ = try? await school.deviceDetails(udid: Self.udid)
        _ = try? await school.groups()
        _ = try? await school.devices(inGroup: "1")
        _ = try? await school.adeSerials()
        _ = try? await school.locations()
        _ = try? await school.setAssetTag(udid: Self.udid, assetTag: "LAB-01")
        _ = try? await school.move(udids: [Self.udid], toLocation: "1")
        _ = try? await school.trash(udid: Self.udid)
        for kind in [Checkpoint.DeviceKind.computer, .mobileDevice] {
            for command in MDMCommand.commands(for: kind, product: .jamfSchool) {
                let target = MDMCommand.Target.jamfSchool(serial: Self.serial, udid: Self.udid, kind: kind.commandKind)
                let plan = command.plan(for: [target], on: .jamfSchool)
                let approval = command.needsApproval(on: .jamfSchool)
                    ? try MDMCommand.Confirmation(command, plan: plan, on: .jamfSchool, connectionName: "School").approve()
                    : nil
                _ = try await school.send(command, to: [target], approval: approval)
            }
        }
        let all = Set(server.requests.map(Self.schoolMethod))

        let rows = try Self.rows("Jamf School")
        #expect(Set(rows.map(\.permission)) == all)
        #expect(Set(rows.filter(\.isRequired).map(\.permission)) == required)
    }

    // MARK: Intune

    @Test("Intune table: the Graph permission of every request, required as the code needs them")
    func intuneTable() throws {
        func name(_ method: String, _ path: String) -> String {
            let permission = Graph.Permission.required(method: method, path: path)
            return permission.map { "`\($0.name(for: .application))` (Application)" } ?? "unmapped: \(method) \(path)"
        }
        // Test Connection and the tenant read.
        let required: Set<String> = [name("GET", "deviceManagement/managedDevices")]
        var all = required
        for kind in [Checkpoint.DeviceKind.computer, .mobileDevice] {
            for command in MDMCommand.commands(for: kind, product: .intune) + [.deleteRecord] {
                let request = try #require(command.intuneRequest(deviceID: "i-1"), "\(command)")
                all.insert(name(request.method, request.path))
            }
        }
        let rows = try Self.rows("Microsoft Entra / Intune")
        #expect(Set(rows.map(\.permission)) == all)
        #expect(Set(rows.filter(\.isRequired).map(\.permission)) == required)
    }
}

extension JamfPro.Privilege {
    /// The names in JTKit's privilege table that the README may use.
    static var allNamesForTests: [String] {
        let p = JamfPro.Privilege.self
        return [p.readComputers, p.readMobileDevices, p.updateComputers, p.updateMobileDevices, p.deleteComputers,
                p.deleteMobileDevices, p.readComputerCheckIn, p.readSites, p.readDepartments, p.readBuildings,
                p.readSmartComputerGroups, p.readStaticComputerGroups, p.readSmartMobileDeviceGroups,
                p.readStaticMobileDeviceGroups, p.readDeviceEnrollmentProgramInstances,
                p.readComputerPreStageEnrollments, p.readMobileDevicePreStageEnrollments,
                p.updateComputerPreStageEnrollments, p.updateMobileDevicePreStageEnrollments,
                p.readUserInitiatedEnrollment, p.updateLocalAdminPasswordSettings,
                p.readDeviceComplianceInformation, p.readConditionalAccess, p.viewDiskEncryptionRecoveryKey,
                p.viewRecoveryLock, p.viewComputerDeviceLockPin, p.viewLocalAdminPassword,
                p.sendComputerRemoteLockCommand, p.sendComputerRemoteWipeCommand, p.sendComputerUnmanageCommand,
                p.sendComputerRestartCommand, p.sendComputerShutDownCommand, p.sendDeclarativeManagementCommand,
                p.sendMobileDeviceRemoteLockCommand, p.sendMobileDeviceRemoteWipeCommand,
                p.sendMobileDeviceRemovePasscodeCommand, p.sendMobileDeviceRestartDeviceCommand,
                p.sendMobileDeviceShutDownCommand, p.sendInventoryRequestsToMobileDevices,
                p.viewMDMCommandInformation, p.unmanageMobileDevices, p.sendRenewMDMProfileCommand,
                p.sendComputerInstallPackageCommand].map(\.rawValue)
    }
}
