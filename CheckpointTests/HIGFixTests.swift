import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// The fixes from the Apple HIG review of 2.12.0: a read that fails is said,
// never shown as an answer, and the actions that follow from it are kept
// from acting on it.

private let connectionA = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000C31A")!
private let connectionB = UUID(uuidString: "EEEEEEEE-0000-4000-8000-00000000C31B")!

/// One Mac record on Jamf Pro, with everything else answered by `answer`.
private func macServer(_ answer: @escaping @Sendable (RecordedRequest) -> MockResponse? = { _ in nil }) -> MockServer {
    readServer { request in
        if let response = answer(request) { return response }
        if request.path.hasSuffix("/computers-inventory") {
            return .json(200, #"{"totalCount":1,"results":[{"id":"7","general":{"name":"Lab Mac","managementId":"M-7"},"hardware":{"serialNumber":"TESTMAC0001"}}]}"#)
        }
        if request.path.hasSuffix("/mobile-devices/detail") { return .json(200, #"{"totalCount":0,"results":[]}"#) }
        return nil
    }
}

@Suite("HIG review: failed reads behind the findings")
@MainActor
struct UnreadEvidenceTests {

    @Test("A mismatch or stale finding is unverified while its evidence couldn't be read")
    func unverified() {
        let stale = MDMVerdict.staleElsewhere(stale: ["Jamf B"])
        let settled = LookupModel.settled(stale, unreadEvidence: ["Jamf B"])
        #expect(settled == .unverified("Couldn’t read Jamf B, so this can’t be settled"))
        #expect(settled?.isFinding == false)
        let misplaced = MDMVerdict.assignedElsewhere(expected: "Jamf A", actual: ["Jamf B"])
        if case .unverified = LookupModel.settled(misplaced, unreadEvidence: ["Jamf A"]) {} else {
            Issue.record("a mismatch should be unverified")
        }
    }

    @Test("Other verdicts stand, and with every read in hand nothing changes")
    func others() {
        #expect(LookupModel.settled(.consistent, unreadEvidence: ["Jamf B"]) == .consistent)
        #expect(LookupModel.settled(.waitingInSetup, unreadEvidence: ["Jamf B"]) == .waitingInSetup)
        #expect(LookupModel.settled(.unassignedWithRecords, unreadEvidence: ["Jamf B"]) == .unassignedWithRecords)
        #expect(LookupModel.settled(.staleElsewhere(stale: ["Jamf B"]), unreadEvidence: []) == .staleElsewhere(stale: ["Jamf B"]))
        #expect(LookupModel.settled(nil, unreadEvidence: ["Jamf B"]) == nil)
    }
}

@Suite("HIG review: PreStage scope that couldn't be read")
@MainActor
struct PrestageScopeFailureTests {

    @Test("A failed scope read marks the record's PreStage unknown, not None")
    func unknown() async throws {
        let server = macServer { request in
            request.path.contains("computer-prestages") && request.path.hasSuffix("/scope")
                ? .json(403, #"{"httpStatus":403,"errors":[{"code":"FORBIDDEN"}]}"#) : nil
        }
        let harness = CommandHarness(server)
        harness.model.mdmScope = .connection(SavedData.proClientID)
        await harness.model.lookUp(serialsText: "TESTMAC0001")
        let info = try #require(harness.model.reports.first?.mdm.value)
        #expect(info.prestageID == nil)
        #expect(info.prestageReadError != nil)
    }

    @Test("The PreStage filter doesn't count an unknown scope as None")
    func filter() {
        var info = ManagedDeviceInfo(recordID: "7", connectionID: connectionA, kind: .computer)
        info.prestageReadError = "Jamf Pro refused the request."
        let report = Devices.report("TESTMAC0001", info)
        var filters = DeviceFilters()
        filters.prestage = .none
        #expect(!filters.matches(report))
        info.prestageReadError = nil
        #expect(filters.matches(Devices.report("TESTMAC0001", info)))
    }
}

@Suite("HIG review: the inspector's per-device reads say when they fail")
@MainActor
struct InspectorReadFailureTests {

    @Test("Software update status: a failed read throws, nothing reported is nil")
    func ddm() async throws {
        let failing = CommandHarness(readServer { $0.path.contains("ddm") ? .json(500, "{}") : nil })
        await #expect(throws: (any Error).self) { _ = try await failing.model.ddmStatus(for: Devices.mac()) }
        let empty = CommandHarness(readServer { $0.path.contains("ddm") ? .json(200, #"{"statusItems":[]}"#) : nil })
        #expect(try await empty.model.ddmStatus(for: Devices.mac()) == nil)
    }

    @Test("Local administrator accounts: without the privilege none are shown; another failure throws")
    func localAdmins() async throws {
        let refused = CommandHarness(readServer { _ in .json(403, "{}") })
        #expect(try await refused.model.localAdminAccounts(for: Devices.mac()).isEmpty)
        let failing = CommandHarness(readServer { _ in .json(500, "{}") })
        await #expect(throws: (any Error).self) { _ = try await failing.model.localAdminAccounts(for: Devices.mac()) }
    }

    @Test("Only a 403 counts as the privilege missing")
    func refusedIsOnly403() {
        #expect(!LookupModel.isRefused(URLError(.timedOut)))
        #expect(!LookupModel.isRefused(CancellationError()))
    }
}

@Suite("HIG review: rows that couldn't be read")
@MainActor
struct FailedRowTests {

    private func report(_ serial: String, failed: Bool) -> DeviceReport {
        var report = DeviceReport(serial: serial)
        report.abm = .notConfigured
        report.mdm = failed ? .failed("Jamf Pro didn’t answer.") : .notFound
        return report
    }

    @Test("They are counted and filterable")
    func counted() {
        let harness = CommandHarness()
        harness.model.reports = [report("A1", failed: true), report("A2", failed: false), report("A3", failed: true)]
        #expect(harness.model.failedSerials == ["A1", "A3"])
        #expect(DeviceFilters.Issue.readFailed.matches(report("A1", failed: true)))
        #expect(!DeviceFilters.Issue.readFailed.matches(report("A2", failed: false)))
        #expect(DeviceFilters.Issue.readFailed.label() == "Couldn’t be read")
    }

    @Test("A lookup with failed rows says how many")
    func said() async {
        let server = readServer { _ in .json(403, "{}") }
        let harness = CommandHarness(server)
        harness.model.mdmScope = .connection(SavedData.proClientID)
        await harness.model.lookUp(serialsText: "TESTMAC0001\nTESTMAC0002")
        #expect(harness.model.failedSerials.count == 2)
        #expect(harness.model.statusMessage?.text == "2 devices couldn’t be read.")
        #expect(harness.model.statusMessage?.failed == true)
    }

    @Test("Look Up Failed Again reads only those rows and keeps the others")
    func again() async throws {
        let failing = Locked(true)
        let server = macServer { request in
            failing.value && request.path.hasSuffix("/computers-inventory") ? .json(403, "{}") : nil
        }
        let harness = CommandHarness(server)
        harness.model.mdmScope = .connection(SavedData.proClientID)
        await harness.model.lookUp(serialsText: "TESTMAC0001")
        #expect(harness.model.failedSerials == ["TESTMAC0001"])
        failing.withLock { $0 = false }
        await harness.model.lookUpFailedAgain()
        #expect(harness.model.failedSerials.isEmpty)
        #expect(harness.model.reports.first?.mdm.value?.name == "Lab Mac")
    }
}

@Suite("HIG review: Undo Clear")
@MainActor
struct UndoClearTests {

    @Test("Cleared results come back, but never over a running lookup or new results")
    func restore() {
        let harness = CommandHarness()
        let saved = [Devices.mac()]
        harness.model.reports = saved
        harness.model.clearReports()
        #expect(harness.model.restoreReports(saved))
        #expect(harness.model.reports.map(\.serial) == ["TESTMAC0001"])
        // the table holds results again: nothing is put over them
        #expect(!harness.model.restoreReports([Devices.mobile()]))
        harness.model.clearReports()
        harness.model.isLoading = true
        #expect(!harness.model.restoreReports(saved))
        harness.model.isLoading = false
    }
}

@Suite("2.14.1: the PreStage scope read again by a refresh")
@MainActor
struct PrestageRereadTests {
    @Test("A refresh reads a failed scope again; a failure after a PreStage change is unknown, never None")
    func reread() async throws {
        let fails = Locked(true)
        let server = macServer { request in
            guard request.path.contains("computer-prestages"), request.path.hasSuffix("/scope") else { return nil }
            return fails.value
                ? .json(403, #"{"httpStatus":403,"errors":[{"code":"FORBIDDEN"}]}"#)
                : .json(200, #"{"serialsByPrestageId":{"TESTMAC0001":"5"}}"#)
        }
        let harness = CommandHarness(server)
        harness.model.mdmScope = .connection(SavedData.proClientID)
        await harness.model.lookUp(serialsText: "TESTMAC0001")
        #expect(harness.model.reports.first?.mdm.value?.prestageReadError != nil)

        // the next refresh reads it again, and the error goes
        fails.withLock { $0 = false }
        await harness.model.refreshRows(["TESTMAC0001"])
        var info = try #require(harness.model.reports.first?.mdm.value)
        #expect(info.prestageReadError == nil)
        #expect(info.prestageID == "5")

        // after a PreStage change the read fails: unknown, not None
        fails.withLock { $0 = true }
        await harness.model.refreshRows(["TESTMAC0001"], prestageScopeChanged: true)
        info = try #require(harness.model.reports.first?.mdm.value)
        #expect(info.prestageReadError != nil)
        #expect(info.prestageID == nil)
    }
}
