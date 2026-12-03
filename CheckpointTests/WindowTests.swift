import Foundation
import JTKit
import JTKitTestSupport
import Testing
@testable import Checkpoint

// The window's search, what an action can reach with it, and the outcome an
// inspector shows (2.12.0).

/// A Jamf Pro Mac with a name and an asset tag.
@MainActor
private func mac(_ serial: String, id: String, name: String?, tag: String? = nil) -> DeviceReport {
    var info = ManagedDeviceInfo(recordID: id, connectionID: SavedData.proClientID, kind: .computer,
                                 managementID: "M-\(id)", name: name)
    info.assetTag = tag
    return Devices.report(serial, info)
}

@Suite("Search: serial number, device name and asset tag")
@MainActor
struct DeviceSearchTests {

    private var lab: DeviceReport { mac("TESTMAC0001", id: "1", name: "Lab Mac Café", tag: "INV-0042") }

    @Test("Part of each field, ignoring case and diacritics")
    func fields() {
        for query in ["mac0001", "TESTMAC", "lab mac", "cafe", "inv-0042", "0042"] {
            #expect(DeviceSearch.matches(lab, query: query), "“\(query)” should match")
        }
        #expect(!DeviceSearch.matches(lab, query: "printer"))
    }

    @Test("An empty or blank search matches everything")
    func empty() {
        #expect(DeviceSearch.matches(lab, query: ""))
        #expect(DeviceSearch.matches(lab, query: "   "))
    }

    @Test("Another connection's record counts too")
    func otherRecords() {
        var report = DeviceReport(serial: "TESTMAC0002")
        var other = ManagedDeviceInfo(recordID: "9", connectionID: SavedData.platformID, kind: .computer)
        other.name = "Old Name"
        report.otherRecords = [other]
        #expect(DeviceSearch.matches(report, query: "old name"))
    }

    @Test("Filters and search together decide what is visible")
    func together() {
        let rows = [lab, mac("TESTMAC0002", id: "2", name: "Office Mac"), mac("TESTMAC0003", id: "3", name: "Lab Spare")]
        #expect(ResultRows.visible(rows, filters: DeviceFilters(), search: "lab").map(\.serial) == ["TESTMAC0001", "TESTMAC0003"])
        var filters = DeviceFilters()
        filters.assetTag = .none
        #expect(ResultRows.visible(rows, filters: filters, search: "lab").map(\.serial) == ["TESTMAC0003"])
        #expect(ResultRows.visible(rows, filters: DeviceFilters(), search: "").count == 3)
    }
}

@Suite("A row the search hides is never acted on")
@MainActor
struct HiddenRowTests {

    private let rows = [mac("TESTMAC0001", id: "1", name: "Lab Mac"), mac("TESTMAC0002", id: "2", name: "Office Mac")]

    @Test("A hidden row leaves the selection, and the selection reaches only visible rows")
    func selection() {
        let visible = ResultRows.visible(rows, filters: DeviceFilters(), search: "lab")
        let selection: Set<DeviceReport.ID> = ["TESTMAC0001", "TESTMAC0002"]
        #expect(ResultRows.selected(visible, selection: selection).map(\.serial) == ["TESTMAC0001"])
        #expect(ResultRows.pruned(selection, visible: visible) == ["TESTMAC0001"])
    }

    @Test("A command goes to the visible rows only")
    func command() async throws {
        let harness = CommandHarness()
        harness.model.reports = rows
        let visible = ResultRows.visible(rows, filters: DeviceFilters(), search: "office")
        let acting = ResultRows.selected(visible, selection: Set(rows.map(\.id)))
        let confirmation = try #require(harness.model.commandConfirmation(.blankPush, reports: acting))
        #expect(confirmation.title == "Send Blank Push — TESTMAC0002")
        try await harness.model.sendCommand(.blankPush, reports: acting, approval: nil)
        let sent = harness.sent.map(\.bodyString).joined()
        #expect(sent.contains("M-2"))
        #expect(!sent.contains("M-1"))
    }

    @Test("Removing records and stale records counts the visible rows only")
    func removals() throws {
        let harness = CommandHarness()
        harness.model.reports = rows
        let acting = ResultRows.selected(ResultRows.visible(rows, filters: DeviceFilters(), search: "lab"),
                                         selection: Set(rows.map(\.id)))
        let delete = try #require(harness.model.deleteConfirmation(reports: acting))
        #expect(delete.deviceCount == 1)
        #expect(harness.model.staleRemovalConfirmation(reports: acting).deviceCount <= 1)
    }
}

@Suite("The outcome in the inspector that started the action")
@MainActor
struct InspectorOutcomeTests {

    @Test("Shown for exactly the selection it came from, in the status bar's words")
    func origin() {
        let harness = CommandHarness()
        harness.model.report("PreStage changed for 2 devices.", for: ["A1", "A2"])
        #expect(harness.model.outcome(for: ["A2", "A1"])?.text == "PreStage changed for 2 devices.")
        #expect(harness.model.outcome(for: ["A1"]) == nil)
        #expect(harness.model.outcome(for: ["A1", "A2", "A3"]) == nil)
        #expect(harness.model.statusMessage?.text == "PreStage changed for 2 devices.")
    }

    @Test("A message with no selection (a lookup's count) stays in the status bar only")
    func noOrigin() {
        let harness = CommandHarness()
        harness.model.report("2 devices couldn’t be read.", failed: true)
        #expect(harness.model.outcome(for: ["A1"]) == nil)
    }

    @Test("A command's outcome carries its device, and a new action clears it")
    func command() {
        let harness = CommandHarness()
        harness.model.report("Send Blank Push: sent to TESTMAC0001 in Jamf Pro.", for: ["TESTMAC0001"])
        #expect(harness.model.outcome(for: ["TESTMAC0001"]) != nil)
        harness.model.clearStatus()
        #expect(harness.model.outcome(for: ["TESTMAC0001"]) == nil)
    }
}
