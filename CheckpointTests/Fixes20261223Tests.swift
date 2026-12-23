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
