import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// MARK: - M1: Demo Mode while the table is in use

@MainActor
@Suite("Demo Mode while devices are read")
struct DemoSwitchWhileBusyTests {

    /// A fake Apple holding `AAA111`, whose assignment read waits, once armed,
    /// until the test lets it go: the refresh is then suspended mid-read.
    nonisolated final class Gate: Sendable {
        let armed = Locked(false)
        let reached = Locked(false)
        let released = Locked(false)

        var server: MockServer {
            appleServer { [self] request in
                switch request.path {
                case "/v1/mdmServers":
                    return .json(200, #"{"data":[]}"#)
                case "/v1/orgDevices":
                    let item = #"{"type":"orgDevices","id":"AAA111","attributes":\#(AppleFixtures.device("AAA111"))}"#
                    return .json(200, #"{"data":[\#(item)]}"#)
                case let path where path.hasSuffix("/relationships/assignedServer"):
                    if armed.value {
                        reached.withLock { $0 = true }
                        let deadline = Date().addingTimeInterval(10)
                        while !released.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
                    }
                    return .json(200, #"{"data":null}"#)
                default:
                    return nil
                }
            }
        }
    }

    @Test("Emptying the table while a refresh reads doesn't crash it, and nothing is written back")
    func refreshSurvivesClear() async throws {
        let gate = Gate()
        let harness = AppleHarness(gate.server)
        harness.model.abmScope = .organization(SavedData.businessID)
        await harness.model.lookUp(serialsText: "AAA111")
        #expect(harness.model.reports.first?.abm.value != nil)

        gate.armed.withLock { $0 = true }
        let refresh = Task { await harness.model.refreshRows(["AAA111"]) }
        let deadline = Date().addingTimeInterval(10)
        while !gate.reached.value, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gate.reached.value)
        harness.model.clearReports()    // what switching Demo Mode does
        gate.released.withLock { $0 = true }
        await refresh.value
        #expect(harness.model.reports.isEmpty)
    }

    @Test("While a lookup, refresh or action runs, the switch waits and can be canceled; otherwise it switches")
    func switchRefusedWhileBusy() {
        let settings = Fixture().settings()
        let model = LookupModel(settings: settings)
        defer { settings.demo.isOn = false }
        model.beginAction()
        #expect(settings.demo.requestSwitch(to: true), "the switch waits for the window's answer")
        #expect(!settings.demo.isOn)
        settings.demo.cancelSwitch()
        #expect(settings.demo.pendingSwitch == nil)
        model.endAction()
        #expect(!settings.demo.requestSwitch(to: true))
        #expect(settings.demo.isOn)
    }
}

// MARK: - M2: a connection that couldn't be read beside one with a record

@MainActor
@Suite("All Connections: a connection that couldn't be read")
struct UnreadConnectionTests {
    static let proID = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000D201")!
    static let schoolID = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000D202")!
    static let connections = """
    [{"id":"\(proID)","baseURL":"https://pro.example.com","name":"Pro A","region":"us","environmentID":"","account":"client-1","tenantID":"","authMethod":"apiClient","product":"pro"},\
    {"id":"\(schoolID)","baseURL":"https://school.example.com","name":"School S","region":"us","environmentID":"","account":"999001","tenantID":"","authMethod":"apiClient","product":"school"}]
    """

    /// Jamf Pro holds `TESTMAC0001`; Jamf School refuses every read.
    static func server() -> MockServer {
        readServer { request in
            if request.url.host() == "school.example.com" { return .json(403, #"{"code":403,"message":"Forbidden"}"#) }
            if request.path.hasSuffix("/computers-inventory") {
                return .json(200, #"{"totalCount":1,"results":[{"id":"7","general":{"name":"Lab Mac","managementId":"M-7","managed":true},"hardware":{"serialNumber":"TESTMAC0001"}}]}"#)
            }
            if request.path.hasSuffix("/mobile-devices/detail") { return .json(200, #"{"totalCount":0,"results":[]}"#) }
            return nil
        }
    }

    @Test("The row keeps the record found, names the unread connection, and counts as couldn't be read")
    func unreadConnectionCounts() async throws {
        let fixture = Fixture(apple: nil, mdm: Self.connections)
        fixture.secrets.setSecret("SECRET-a", for: "jamf.\(Self.proID.uuidString)")
        fixture.secrets.setSecret("SECRET-s", for: "jamf.\(Self.schoolID.uuidString)")
        let server = Self.server()
        let model = LookupModel(settings: fixture.settings(), session: server.session, underTest: .off)
        model.mdmScope = .allConnections
        await model.lookUp(serialsText: "TESTMAC0001")
        let row = try #require(model.reports.first)
        #expect(row.mdm.value?.connectionID == Self.proID)
        #expect(row.unreadConnections == ["School S"])
        #expect(model.failedSerials == ["TESTMAC0001"], "Look Up Failed Again reads it")
        #expect(DeviceFilters.Issue.readFailed.matches(row))
    }

    @Test("A consistent finding is unverified while a connection's device read failed")
    func consistentUnverified() {
        #expect(LookupModel.settled(.consistent, unreadEvidence: [], unreadRecords: ["School S"])
                == .unverified("Couldn’t read School S, so this can’t be settled"))
        #expect(LookupModel.settled(.assignedElsewhere(expected: "Pro A", actual: ["School S"]), unreadEvidence: ["Pro A"],
                                    unreadRecords: ["School S"])
                == .unverified("Couldn’t read School S and Pro A, so this can’t be settled"))
        #expect(LookupModel.settled(.consistent, unreadEvidence: ["Pro A"]) == .consistent, "ADE evidence alone leaves it")
    }
}

// MARK: - M5: a refresh reads a row without an organization in every organization

@MainActor
@Suite("Refreshing rows Apple couldn't read")
struct RefreshUnreadAppleRowsTests {

    @Test("A row whose Apple read failed is read in every organization of the lookup, not only another row's")
    func failedRowReadEverywhere() async throws {
        let schoolDown = Locked(true)
        let server = appleServer { request in
            let school = request.url.host() == "api-school.apple.com"
            if school, schoolDown.value { return AppleFixtures.error(403, title: "Forbidden") }
            let held = school ? "BBB222" : "AAA111"
            switch request.path {
            case "/v1/mdmServers":
                return .json(200, #"{"data":[]}"#)
            case "/v1/orgDevices":
                guard let filter = request.queryValue("filter[serialNumber]") else { return nil }
                let items = filter.split(separator: ",").map(String.init).filter { $0 == held }
                    .map { #"{"type":"orgDevices","id":"\#($0)","attributes":\#(AppleFixtures.device($0))}"# }
                return .json(200, #"{"data":[\#(items.joined(separator: ","))]}"#)
            case let path where path.hasSuffix("/relationships/assignedServer"):
                return .json(200, #"{"data":null}"#)
            default:
                return nil
            }
        }
        let harness = AppleHarness(server)
        harness.model.abmScope = .allOrganizations
        await harness.model.lookUp(serialsText: "AAA111 BBB222")
        let failed = harness.model.reports.first { $0.serial == "BBB222" }
        guard case .failed? = failed?.abm else {
            Issue.record("the School organization couldn't be read")
            return
        }

        schoolDown.withLock { $0 = false }
        await harness.model.refreshRows(["AAA111", "BBB222"], countsProgress: true)
        #expect(harness.model.reports.first { $0.serial == "BBB222" }?.abm.value?.orgID == SavedData.schoolID)
        #expect(harness.model.reports.first { $0.serial == "AAA111" }?.abm.value?.orgID == SavedData.businessID)
    }
}

// MARK: - M3: the expected connection after a move to a service without a token ID

@Suite("Expected connection")
struct ExpectedConnectionTests {
    static let proA = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000D301")!
    static let schoolS = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000D302")!

    func expected(assigned: String?, proTokens: Set<String>?, schoolHolds: Bool = true) -> UUID? {
        LookupModel.expectedConnection(
            serial: "TESTIPAD001",
            assignedServerID: assigned,
            connections: [Self.proA, Self.schoolS],
            adeSerials: [Self.proA: ["TESTIPAD001"], Self.schoolS: schoolHolds ? ["TESTIPAD001"] : []],
            serverUUIDs: proTokens.map { [Self.proA: $0] } ?? [:],
            connectionByServerUUID: Dictionary(uniqueKeysWithValues: (proTokens ?? []).map { ($0, Self.proA) })
        )
    }

    @Test("Apple's service matches a Jamf Pro token: that connection")
    func tokenMatch() {
        #expect(expected(assigned: "aaaa-1111", proTokens: ["AAAA1111"]) == Self.proA)
    }

    @Test("Assigned to a service no token carries: a Jamf Pro list that still holds the serial is passed over")
    func movedAway() {
        #expect(expected(assigned: "SCHOOL-SERVICE", proTokens: ["AAAA1111"]) == Self.schoolS)
        #expect(expected(assigned: "SCHOOL-SERVICE", proTokens: ["AAAA1111"], schoolHolds: false) == nil,
                "no connection is named rather than the wrong one")
    }

    @Test("Token identities unknown, or no assignment read: membership decides, as before")
    func membershipFallback() {
        #expect(expected(assigned: "SCHOOL-SERVICE", proTokens: nil) == Self.proA)
        #expect(expected(assigned: "SCHOOL-SERVICE", proTokens: []) == Self.proA)
        #expect(expected(assigned: nil, proTokens: ["AAAA1111"]) == Self.proA)
    }
}

// MARK: - M4: an older organization read and a small lookup

@MainActor
@Suite("A small lookup after an organization read")
struct SnapshotAgeTests {

    /// A fake Apple holding `AAA111`, read whole or with the serial filter.
    static func server() -> MockServer {
        appleServer { request in
            switch request.path {
            case "/v1/mdmServers":
                return .json(200, #"{"data":[]}"#)
            case "/v1/orgDevices":
                let item = #"{"type":"orgDevices","id":"AAA111","attributes":\#(AppleFixtures.device("AAA111"))}"#
                if let filter = request.queryValue("filter[serialNumber]") {
                    return .json(200, filter.contains("AAA111") ? #"{"data":[\#(item)]}"# : #"{"data":[]}"#)
                }
                return .json(200, #"{"data":[\#(item)]}"#)
            case let path where path.hasSuffix("/relationships/assignedServer"):
                return .json(200, #"{"data":null}"#)
            default:
                return nil
            }
        }
    }

    @Test("A recent read answers a small lookup and the status bar says when; an older one is asked again")
    func smallLookupAsksAgain() async throws {
        let server = Self.server()
        let harness = AppleHarness(server)
        harness.model.abmScope = .organization(SavedData.businessID)
        let bulk = ["AAA111"] + (1..<LookupModel.snapshotThreshold).map { String(format: "ZZZ%03d", $0) }
        await harness.model.lookUp(serialsText: bulk.joined(separator: " "))
        #expect(harness.model.snapshotReadSummary?.text.hasPrefix("Apple read at ") == true)
        let filtered = { server.requests.filter { $0.queryValue("filter[serialNumber]") != nil }.count }
        #expect(filtered() == 0)

        await harness.model.lookUp(serialsText: "AAA111")
        #expect(filtered() == 0, "a read a moment ago answers")
        #expect(harness.model.snapshotReadSummary != nil)

        harness.time.advance(LookupModel.snapshotReuseAge + 60)
        await harness.model.lookUp(serialsText: "AAA111")
        #expect(filtered() == 1, "an older read is no answer for a small lookup")
        #expect(harness.model.snapshotReadSummary == nil)
        #expect(harness.model.reports.first?.abm.value != nil)
    }
}

// MARK: - M6: one serial twice on one connection

@MainActor
@Suite("One serial with two records on one connection")
struct DuplicateRecordTests {

    @Test("Intune: the record that synced last is the row's, the older one is listed beside it")
    func intune() async throws {
        let old = #"{"id":"i-old","serialNumber":"TESTMAC0001","deviceName":"Lab Mac","operatingSystem":"macOS","lastSyncDateTime":"2026-09-01T08:00:00Z","managementAgent":"mdm"}"#
        let harness = IntuneHarness(intuneServer { request in
            request.method == "GET" ? .json(200, GraphDevices.page([old, GraphDevices.mac])) : nil
        })
        let state = await harness.lookUp("TESTMAC0001")
        #expect(state?.value?.recordID == "i-mac")
        let row = try #require(harness.model.reports.first)
        #expect(row.otherRecords.map(\.recordID) == ["i-old"])
        #expect(row.otherRecords.first?.connectionID == SavedData.intuneID)
        #expect(DeviceFilters.Issue.multipleMDMRecords.matches(row))
        #expect(row.mdmVerdict == nil, "no finding with one connection")
    }

    @Test("Jamf Pro: a second computer record with the serial is listed beside the first")
    func jamfPro() async throws {
        let server = readServer { request in
            if request.path.hasSuffix("/computers-inventory") {
                return .json(200, #"{"totalCount":2,"results":[{"id":"7","general":{"name":"Lab Mac","managementId":"M-7"},"hardware":{"serialNumber":"TESTMAC0001"}},{"id":"9","general":{"name":"Lab Mac","managementId":"M-9"},"hardware":{"serialNumber":"TESTMAC0001"}}]}"#)
            }
            if request.path.hasSuffix("/mobile-devices/detail") { return .json(200, #"{"totalCount":0,"results":[]}"#) }
            return nil
        }
        let fixture = Fixture()
        fixture.secrets.setSecret("SECRET-client", for: "jamf.\(SavedData.proClientID.uuidString)")
        let model = LookupModel(settings: fixture.settings(), session: server.session, underTest: .off)
        model.mdmScope = .connection(SavedData.proClientID)
        await model.lookUp(serialsText: "TESTMAC0001")
        let row = try #require(model.reports.first)
        #expect(Set(row.allRecords.map(\.recordID)) == ["7", "9"])
        #expect(row.otherRecords.count == 1)
    }
}

// MARK: - L1: imported files

@MainActor
@Suite("Importing a list of serial numbers")
struct ImportTests {

    @Test("A byte order mark doesn't cost the first serial")
    func byteOrderMark() {
        let text = "\u{FEFF}TESTSERIAL01\nTESTSERIAL02\n"
        #expect(LookupModel.parseImportedFile(text).serials == ["TESTSERIAL01", "TESTSERIAL02"])
        #expect(LookupModel.parseImportedFile(text).skippedLines == 0)
    }

    @Test("A tab-separated file reads its first column, a comma in a later column included")
    func tabSeparated() {
        let text = "Serial\tName\nTESTSERIAL01\tLab Mac\nTESTSERIAL02\tSmith, J.\n"
        #expect(LookupModel.parseImportedFile(text).serials == ["TESTSERIAL01", "TESTSERIAL02"])
    }

    @Test("Lines with content and no serial are counted; a header and a repeated serial aren't")
    func skippedLines() {
        let text = "Serial,Name\nTESTSERIAL01,Mac\nnot a serial,x\n12,y\nTESTSERIAL01,again\n"
        let result = LookupModel.parseImportedFile(text)
        #expect(result.serials == ["TESTSERIAL01"])
        #expect(result.skippedLines == 2)
    }
}

// MARK: - L2: Undo Clear after a connection edit

@MainActor
@Suite("Undo Clear after a connection was edited")
struct UndoClearAfterEditTests {

    @Test("Rows put back after an edit take no action until looked up again, even after another lookup")
    func editedSinceClear() {
        let model = LookupModel(settings: Fixture().settings())
        let report = Devices.mac(on: SavedData.proClientID)
        model.reports = [report]
        let saved = model.clearedRows()
        model.clearReports()
        model.forgetClients(for: SavedData.proClientID)   // the connection is edited
        model.editedConnections = []                       // what a lookup of other serials does
        #expect(model.restoreReports(saved))
        #expect(model.editedConnections.contains(SavedData.proClientID))
        #expect(model.mdmActionUnavailableReason(for: [report]) != nil)
    }

    @Test("Without an edit, the rows come back as they were")
    func noEdit() {
        let model = LookupModel(settings: Fixture().settings())
        model.reports = [Devices.mac(on: SavedData.proClientID)]
        let saved = model.clearedRows()
        model.clearReports()
        #expect(model.restoreReports(saved))
        #expect(model.editedConnections.isEmpty)
    }
}

// MARK: - L3: the inspector's reads after a connection edit

@MainActor
@Suite("Inspector reads after a connection was edited")
struct InspectorReadsAfterEditTests {

    @Test("Compliance, declarations and local administrators aren't read from the edited connection")
    func refused() async throws {
        let server = readServer { _ in .json(200, "{}") }
        let fixture = Fixture()
        fixture.secrets.setSecret("SECRET-client", for: "jamf.\(SavedData.proClientID.uuidString)")
        let model = LookupModel(settings: fixture.settings(), session: server.session, underTest: .off)
        let report = Devices.mac(on: SavedData.proClientID)
        model.editedConnections.insert(SavedData.proClientID)
        let name = try #require(model.mdmConnections.first { $0.id == SavedData.proClientID }).displayName
        let expected = LookupModel.editedConnectionReadMessage(name)
        #expect(await message { _ = try await model.deviceCompliance(for: report) } == expected)
        #expect(await message { _ = try await model.ddmStatus(for: report) } == expected)
        #expect(await message { _ = try await model.localAdminAccounts(for: report) } == expected)
        #expect(calls(server).isEmpty, "nothing was asked of the server")
    }
}

// MARK: - L4, L5: Apple organizations removed or edited since the lookup

@MainActor
@Suite("Apple organizations removed or edited since the lookup")
struct AppleOrganizationChangedTests {

    @Test("A device whose organization was removed isn't read from the toolbar's organization")
    func removedOrganization() async throws {
        let harness = AppleHarness(appleServer())
        harness.model.abmScope = .organization(SavedData.businessID)
        let removed = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000D401")!
        let report = try AppleHarness.device("AAA111", org: removed)
        #expect(try await harness.model.appleCareCoverage(for: report) == nil)
        #expect(harness.server.requests.isEmpty)
    }

    @Test("Assign and the other Apple actions wait for a new lookup after the organization was edited")
    func editedOrganization() throws {
        let harness = AppleHarness()
        let report = try AppleHarness.device("AAA111", server: "S1")
        #expect(harness.model.appleActionUnavailableReason(for: [report]) == nil)
        harness.model.editedConnections.insert(SavedData.businessID)
        #expect(harness.model.appleActionUnavailableReason(for: [report])
                == LookupModel.editedOrganizationActionMessage("Apple Business Manager"))
    }
}
