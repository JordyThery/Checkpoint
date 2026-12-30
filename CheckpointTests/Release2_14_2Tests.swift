import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// MARK: - Look Up Failed Again and an older organization read

@MainActor
@Suite("Look Up Failed Again asks Apple as a lookup does")
struct FailedAgainAppleReadTests {

    /// `SnapshotAgeTests`' fake Apple, which refuses the serial filter while `failing`.
    static func server(_ failing: Locked<Bool>) -> MockServer {
        appleServer { request in
            let item = #"{"type":"orgDevices","id":"AAA111","attributes":\#(AppleFixtures.device("AAA111"))}"#
            switch request.path {
            case "/v1/mdmServers":
                return .json(200, #"{"data":[]}"#)
            case "/v1/orgDevices":
                guard let filter = request.queryValue("filter[serialNumber]") else { return .json(200, #"{"data":[\#(item)]}"#) }
                if failing.value { return .json(403, "{}") }
                return .json(200, filter.contains("AAA111") ? #"{"data":[\#(item)]}"# : #"{"data":[]}"#)
            case let path where path.hasPrefix("/v1/orgDevices/AAA111"):
                return failing.value ? .json(403, "{}") : .json(200, #"{"data":null}"#)
            default:
                return nil
            }
        }
    }

    static func filtered(_ server: MockServer) -> Int {
        server.requests.filter { $0.queryValue("filter[serialNumber]") != nil }.count
    }

    static let bulk = ["AAA111"] + (1..<LookupModel.snapshotThreshold).map { String(format: "ZZZ%03d", $0) }

    @Test("A few failed devices are asked of Apple again, never filled from an old read")
    func fewAskAgain() async throws {
        let failing = Locked(false)
        let harness = AppleHarness(Self.server(failing))
        harness.model.abmScope = .organization(SavedData.businessID)
        await harness.model.lookUp(serialsText: Self.bulk.joined(separator: " "))
        harness.time.advance(LookupModel.snapshotReuseAge + 60)
        failing.withLock { $0 = true }
        await harness.model.lookUp(serialsText: "AAA111")
        #expect(harness.model.failedSerials == ["AAA111"])
        failing.withLock { $0 = false }
        let before = Self.filtered(harness.server)
        await harness.model.lookUpFailedAgain()
        #expect(harness.model.failedSerials.isEmpty)
        #expect(harness.model.reports.first?.abm.value != nil)
        #expect(Self.filtered(harness.server) > before, "Apple was asked, not the old read")
        #expect(harness.model.snapshotReadSummary == nil)
    }

    @Test("For as many devices as a bulk lookup the earlier read is used, and the status bar says when it was made")
    func manyUseEarlierRead() async throws {
        let harness = AppleHarness(Self.server(Locked(false)))
        harness.model.abmScope = .organization(SavedData.businessID)
        await harness.model.lookUp(serialsText: Self.bulk.joined(separator: " "))
        let readAt = try #require(harness.model.snapshotReads.first?.date)
        harness.time.advance(LookupModel.snapshotReuseAge + 60)
        // a small lookup in between: its rows come from Apple itself
        await harness.model.lookUp(serialsText: "AAA111")
        #expect(harness.model.snapshotReads.isEmpty)
        harness.model.reports = Self.bulk.map { serial in
            var row = DeviceReport(serial: serial)
            row.abm = .failed("Apple didn’t answer.")
            return row
        }
        let before = Self.filtered(harness.server)
        await harness.model.lookUpFailedAgain()
        #expect(Self.filtered(harness.server) == before)
        #expect(harness.model.snapshotReads.map(\.date) == [readAt])
        #expect(harness.model.snapshotReadSummary != nil)
    }

    @Test("The refresh after an action still reuses the read whatever its age")
    func refreshUnchanged() async throws {
        let harness = AppleHarness(Self.server(Locked(false)))
        harness.model.abmScope = .organization(SavedData.businessID)
        await harness.model.lookUp(serialsText: Self.bulk.joined(separator: " "))
        harness.time.advance(LookupModel.snapshotReuseAge + 60)
        await harness.model.refreshRows(["AAA111"])
        #expect(Self.filtered(harness.server) == 0)
        #expect(harness.model.reports.first?.abm.value != nil)
    }
}

// MARK: - The connection that couldn't be read

@MainActor
@Suite("The inspector names the connection that couldn't be read")
struct UnreadConnectionNoteTests {

    @Test("Waiting in Setup Assistant stays the finding, and says that the rest isn't settled")
    func waitingInSetup() {
        let verdict = LookupModel.settled(.waitingInSetup, unreadEvidence: [], unreadRecords: ["Intune"])
        #expect(verdict != .waitingInSetup && verdict != .consistent)
        #expect(verdict?.isFinding == true)
        #expect(verdict?.summary == "Waiting in Setup Assistant. Couldn’t read Intune, so this can’t be settled")
        #expect(LookupModel.settled(.waitingInSetup, unreadEvidence: ["Intune"]) == .waitingInSetup)
    }

    @Test("The note is there whatever the finding is, and only while something is unread")
    func note() {
        for verdict in [nil, .unassignedWithRecords, .moreThanOneRecord(on: "Pro A"), .unverified("Both are active")] as [MDMVerdict?] {
            var report = Devices.mac()
            report.mdmVerdict = LookupModel.settled(verdict, unreadEvidence: [], unreadRecords: ["Intune", "School S"])
            report.unreadConnections = ["Intune", "School S"]
            #expect(report.unreadConnectionsNote == "Couldn’t read Intune and School S, so a record there isn’t shown.")
            #expect(report.readFailed)
        }
        #expect(Devices.mac().unreadConnectionsNote == nil)
    }

    @Test("A device with no record anywhere names the unread connection too")
    func noRecordElsewhere() async throws {
        let fixture = Fixture(apple: nil, mdm: UnreadConnectionTests.connections)
        fixture.secrets.setSecret("SECRET-a", for: "jamf.\(UnreadConnectionTests.proID.uuidString)")
        fixture.secrets.setSecret("SECRET-s", for: "jamf.\(UnreadConnectionTests.schoolID.uuidString)")
        let server = UnreadConnectionTests.server()
        let model = LookupModel(settings: fixture.settings(), session: server.session, underTest: .off)
        model.mdmScope = .allConnections
        await model.lookUp(serialsText: "TESTMAC0009")
        let row = try #require(model.reports.first)
        #expect(row.mdm.value == nil)
        #expect(row.unreadConnections == ["School S"])
    }
}

// MARK: - Remove Another Record

@MainActor
@Suite("Device menu: Remove Another Record")
struct OtherRecordMenuTests {

    private func titles(_ records: [ManagedDeviceInfo]) -> [String] {
        LookupModel(settings: Fixture().settings()).otherRecordMenuTitles(records)
    }

    @Test("Each item names its connection and last contact, or says that there was none")
    func named() throws {
        let model = LookupModel(settings: Fixture().settings())
        let a = OtherRecordConfirmationTests.record("70", on: SavedData.proClientID, name: "Mac", lastContact: "2026-12-01T09:30:00Z")
        let b = OtherRecordConfirmationTests.record("71", on: SavedData.intuneID, name: "Mac", lastContact: nil)
        let nameA = try #require(model.connection(for: a)?.displayName)
        let nameB = try #require(model.connection(for: b)?.displayName)
        #expect(titles([a, b]) == [
            "\(MDMProduct.jamfPro.removeRecordAction) on \(nameA) (last contact \(DateFormatting.short("2026-12-01T09:30:00Z")))",
            "\(MDMProduct.intune.removeRecordAction) on \(nameB) (no last contact reported)",
        ])
        #expect(DeviceMenuCatalog.otherRecordsTitle == "Remove Another Record")
    }

    @Test("Only items that would look the same get the record ID")
    func alike() {
        let same = ["70", "71"].map { OtherRecordConfirmationTests.record($0, on: SavedData.proClientID, name: "Mac", lastContact: nil) }
        let other = OtherRecordConfirmationTests.record("72", on: SavedData.proClientID, name: "Mac", lastContact: "2026-12-01T09:30:00Z")
        let result = titles(same + [other])
        #expect(Set(result).count == 3)
        #expect(result[0].hasSuffix("(no last contact reported, record ID 70)"))
        #expect(result[1].hasSuffix("(no last contact reported, record ID 71)"))
        #expect(!result[2].contains("record ID"))
    }
}

// MARK: - Apple reads after an organization was edited

@MainActor
@Suite("The inspector's Apple reads after an organization was edited")
struct AppleReadsAfterEditTests {
    static let expected = LookupModel.editedOrganizationReadMessage("Apple Business Manager")

    /// A device in Apple's built-in management, in the Business organization.
    static func managed() throws -> DeviceReport {
        var report = try AppleHarness.device("AAA111")
        report.mdm = .found(ManagedDeviceInfo(recordID: "R1", connectionID: SavedData.businessID, managedByApple: true, kind: .computer))
        return report
    }

    @Test("Coverage, Activation Lock, history and management details are refused, and nothing is asked")
    func refused() async throws {
        let harness = AppleHarness(appleServer())
        let model = harness.model
        let report = try Self.managed()
        #expect(model.appleReadRefusal(for: report) == nil && !model.readsRefusedAfterEdit(report))
        model.forgetClients(for: SavedData.businessID)      // what an edit in Settings does
        #expect(model.appleReadRefusal(for: report) == Self.expected)
        #expect(model.readsRefusedAfterEdit(report), "the inspector drops what it had loaded")
        #expect(await message { _ = try await model.appleCareCoverage(for: report) } == Self.expected)
        #expect(await message { _ = try await model.activationLock(for: report) } == Self.expected)
        #expect(await message { _ = try await model.deviceHistory(for: report) } == Self.expected)
        #expect(await message { _ = try await model.appleManagementDetail(for: report) } == Self.expected)
        #expect(harness.server.requests.isEmpty)
    }

    @Test("A rename, or an edit of another organization, refuses nothing")
    func otherEdits() throws {
        let model = AppleHarness(appleServer()).model
        let report = try Self.managed()
        model.forgetClients(for: SavedData.businessID, keepingReads: true)
        model.forgetClients(for: SavedData.schoolID)
        #expect(!model.readsRefusedAfterEdit(report))
    }

    @Test("An answer or error that was on its way during the edit is refused and not kept, also after a new lookup started",
          arguments: [200, 403])
    func inFlight(status: Int) async throws {
        let reached = Locked(false), released = Locked(false)
        let harness = AppleHarness(appleServer { request in
            guard request.path.hasPrefix("/v1/orgDevices/AAA111") else { return nil }
            reached.withLock { $0 = true }
            let deadline = Date().addingTimeInterval(10)
            while !released.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            return .json(status, #"{"data":{"type":"activationLockStatus","id":"X","attributes":{"isLocked":true,"lockType":"USER"}}}"#)
        })
        let model = harness.model
        let report = try AppleHarness.device("AAA111")
        let read = Task { await message { _ = try await model.activationLock(for: report) } }
        let deadline = Date().addingTimeInterval(10)
        while !reached.value, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reached.value)
        model.forgetClients(for: SavedData.businessID)
        model.editedConnections = []                        // what a new lookup does
        released.withLock { $0 = true }
        #expect(await read.value == Self.expected)
        #expect(model.activationLockReads.isEmpty)
    }
}

// MARK: - Not Confirmed in the status bar

@MainActor
@Suite("The status bar after an action that ended in an error")
struct ErrorStatusTests {

    @Test("Not Confirmed is a warning that names itself, never a failure or a success")
    func unconfirmed() throws {
        let model = LookupModel(settings: Fixture().settings())
        model.report(UnconfirmedCommand(title: "Update Inventory Not Confirmed", message: "It may have been sent."), for: ["A1"])
        let status = try #require(model.outcome(for: ["A1"]))
        #expect(status.unconfirmed && !status.failed && !status.incomplete)
        #expect(status.indicator == .warning)
        // also what VoiceOver announces
        #expect(status.text == "Update Inventory Not Confirmed. It may have been sent.")
    }

    @Test("A failure keeps the failure symbol, a stop neither, and unread devices are a warning")
    func others() {
        let model = LookupModel(settings: Fixture().settings())
        model.report(LookupModel.ActionError(message: "Refused."), for: ["A1"])
        #expect(model.statusMessage?.indicator == .failure && model.statusMessage?.failed == true)
        model.report(CancellationError(), for: ["A1"])
        #expect(model.statusMessage?.indicator == .neutral && model.statusMessage?.incomplete == true)
        model.report("2 devices couldn’t be read.", failed: true)
        #expect(model.statusMessage?.indicator == .warning)
        model.report("Done.", for: ["A1"])
        #expect(model.statusMessage?.indicator == .success)
    }
}

// MARK: - PreStage and import messages

@MainActor
@Suite("PreStage and import messages")
struct MessageTests {

    @Test("Choosing None says the devices are removed, not added")
    func prestage() {
        #expect(!LookupModel.prestageChangeMessage(to: nil).contains("added"))
        #expect(LookupModel.prestageChangeMessage(to: "3").contains("added to the selected one"))
    }

    @Test("A file that can't be opened is said, a canceled choice isn't")
    func importFailure() {
        let text = ContentView.importFailureMessage(CocoaError(.fileReadNoPermission))
        #expect(text?.hasPrefix("The file couldn’t be opened. ") == true)
        #expect(ContentView.importFailureMessage(CocoaError(.userCancelled)) == nil)
    }
}
