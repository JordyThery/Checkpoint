import Foundation
import JTKit
import Observation

/// A device's Activation Lock as a Wipe confirmation shows it. Read from
/// Apple only, whichever product sends the wipe. Anything Checkpoint can't
/// read is Unknown, never Disabled: a wrong "Disabled" would hide that the
/// device stays locked after the wipe.
nonisolated enum ActivationLockState: Hashable, Sendable {
    /// Not read yet: “Reading…” while it is read, never a final answer.
    case reading
    case enabled(ABMActivationLock)
    case disabled
    /// Apple wasn't asked or didn't say, with the reason.
    case unknown(String)

    /// The word in the row, the inspector's words: Enabled, Disabled,
    /// Unknown, and “Reading…” while Apple is asked. Never Disabled
    /// before Apple says so.
    var label: String {
        switch self {
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .reading: "Reading…"
        case .unknown: "Unknown"
        }
    }

    /// Why it is unknown, or the kind of lock; nil for Disabled.
    var detail: String? {
        switch self {
        // the row says “Reading…” already
        case .reading: nil
        case .enabled(let lock): lock.detail
        case .disabled: nil
        case .unknown(let reason): reason
        }
    }

    var isEnabled: Bool { if case .enabled = self { true } else { false } }

    static let notInOrganization = "Not in an added Apple organization."
    static let released = "Released from its Apple organization."
    static let notReported = "Apple didn’t report it."
    static let lookupFailed = "Apple couldn’t be read during the lookup."
}

/// The Activation Lock of every device a wipe goes to, read while its
/// confirmation is open. Product-neutral: Jamf Pro, Jamf School, Intune and
/// Apple Business wipes use the same check (`ActivationLockSection`).
///
/// The confirmation is never held for it: every device starts as Unknown
/// (or as read earlier in the session) and fills in as Apple answers, one
/// device at a time through the organization's paced Apple client. Closing
/// the confirmation cancels the reads.
@MainActor
@Observable
final class ActivationLockCheck {
    /// The devices, in the confirmation's order.
    let serials: [String]
    private(set) var states: [String: ActivationLockState] = [:]
    /// The devices whose read failed (Unknown with the error): Try Again
    /// reads them once more.
    private(set) var failedReads: Set<String> = []
    private let reports: [DeviceReport]

    init(reports: [DeviceReport], cached: (DeviceReport) -> ABMActivationLock?? = { _ in nil }) {
        // each device once: a serial listed twice is one row and one read
        var seen = Set<String>()
        let reports = reports.filter { seen.insert($0.serial).inserted }
        self.reports = reports
        serials = reports.map(\.serial)
        for report in reports {
            states[report.serial] = Self.initialState(report, cached: cached(report))
        }
    }

    /// What is known before anything is read: no organization, released,
    /// or a status read earlier in the session.
    nonisolated static func initialState(_ report: DeviceReport, cached: ABMActivationLock??) -> ActivationLockState {
        switch report.abm {
        case .found(let info):
            if info.isReleased { return .unknown(ActivationLockState.released) }
            if let cached { return state(from: cached) }
            return .reading
        case .failed: return .unknown(ActivationLockState.lookupFailed)
        case .pending, .notConfigured, .notFound: return .unknown(ActivationLockState.notInOrganization)
        }
    }

    /// Apple's answer as a state: nil (Apple won't say) is Unknown.
    nonisolated static func state(from lock: ABMActivationLock?) -> ActivationLockState {
        guard let lock else { return .unknown(ActivationLockState.notReported) }
        return lock.isLocked ? .enabled(lock) : .disabled
    }

    func state(of serial: String) -> ActivationLockState { states[serial] ?? .unknown(ActivationLockState.notInOrganization) }

    /// The devices still being read.
    var pending: [String] { serials.filter { states[$0] == .reading } }

    var enabledCount: Int { serials.filter { state(of: $0).isEnabled }.count }

    /// The warning when the lock is on for any device, nil otherwise.
    var warning: String? {
        Self.warning(enabled: enabledCount, of: serials.count)
    }

    nonisolated static func warning(enabled: Int, of total: Int) -> String? {
        guard enabled > 0 else { return nil }
        if total == 1 {
            return "Activation Lock is enabled. After the wipe, the device stays locked to its Apple Account: it can’t be set up again until someone signs in with that account or the lock is removed."
        }
        let which = enabled == 1 ? "1 of these devices" : "\(enabled) of these devices"
        return "Activation Lock is enabled on \(which). After the wipe, each stays locked to its Apple Account: it can’t be set up again until someone signs in with that account or the lock is removed."
    }

    /// Reads every device not known yet, one at a time, until done or
    /// canceled (the confirmation closed). A failed read is Unknown with
    /// the reason; a canceled one stays Unknown.
    func read(_ reader: (DeviceReport) async throws -> ABMActivationLock?) async {
        for report in reports where states[report.serial] == .reading {
            if Task.isCancelled { return }
            do {
                let lock = try await reader(report)
                if Task.isCancelled { return }
                states[report.serial] = Self.state(from: lock)
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                states[report.serial] = .unknown(describe(error))
                failedReads.insert(report.serial)
            }
        }
    }

    /// Try Again: the devices whose read failed are read again (by the
    /// next `read`); everything else keeps its state.
    func retryFailed() {
        for serial in failedReads { states[serial] = .reading }
        failedReads = []
    }
}

extension LookupModel {
    /// How long a status read earlier in the session is shown again
    /// without a new read: a lock can change, so not for long.
    nonisolated static let activationLockReuse: TimeInterval = 5 * 60

    /// A status read in the last few minutes (the inspector's or another
    /// confirmation's): `.some(nil)` when Apple didn't say, nil when not read.
    func recentActivationLock(for report: DeviceReport, now: Date = Date()) -> ABMActivationLock?? {
        guard let entry = activationLockReads[Self.activationLockKey(report)],
              now.timeIntervalSince(entry.at) < Self.activationLockReuse else { return nil }
        return .some(entry.lock)
    }

    nonisolated static func activationLockKey(_ report: DeviceReport) -> String {
        "\(report.abm.value?.orgID?.uuidString ?? "-")|\(report.serial.uppercased())"
    }

    /// The wipe's Activation Lock check, for the devices it goes to.
    func activationLockCheck(for reports: [DeviceReport]) -> ActivationLockCheck {
        ActivationLockCheck(reports: reports) { self.recentActivationLock(for: $0) }
    }

    /// The devices a wipe confirmation is for: those that receive it.
    func wipeReceivers(_ command: MDMCommand, reports: [DeviceReport]) -> [DeviceReport] {
        guard command.isWipe, let planned = commandPlan(command, reports: reports) else { return [] }
        var receiving = planned.plan.receiving.map { $0.serial.uppercased() }
        // a serial listed twice counts twice, as in the plan
        return reports.filter { report in
            guard let index = receiving.firstIndex(of: report.serial.uppercased()) else { return false }
            receiving.remove(at: index)
            return true
        }
    }
}

extension MDMCommand {
    /// Wipe Computer or Wipe Device: their confirmation shows Activation Lock.
    nonisolated var isWipe: Bool { self == .wipeComputer || self == .wipeMobile }
}
