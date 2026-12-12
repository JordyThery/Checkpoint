import Foundation

/// A run ended with Stop (a wait before a retry ended, JTKit's
/// `RequestWaits.cancelAll()`), said as one plain sentence everywhere:
/// lookups, actions and the status bar. Swift's own text for a cancellation
/// ("The operation couldn’t be completed. (Swift.CancellationError error 1.)")
/// is never shown.
nonisolated enum Stopping {
    /// For a read or an action stopped part of the way.
    static let sentence = "Stopped before it finished."

    /// Whether the error is a stop, not a failure.
    static func isStop(_ error: any Error) -> Bool {
        error is CancellationError || error is StoppedRun || (error as? URLError)?.code == .cancelled
    }
}

/// A run that was stopped: what was done and what wasn't ("Stopped: 3 sent,
/// 7 not sent.", "Stopped: 3 removed, 7 not removed."). Shown in the status
/// bar, not as a failure: what was done is done.
nonisolated struct StoppedRun: LocalizedError, Equatable {
    let sent: Int
    let notSent: Int
    /// "sent" for commands and Apple writes, "removed" or "moved" for record changes.
    var pastTense = "sent"
    /// More lines after the sentence, e.g. Apple Business's status of what was sent.
    var detail: String? = nil

    var errorDescription: String? {
        ["Stopped: \(sent) \(pastTense), \(notSent) not \(pastTense).", detail].compactMap { $0 }.joined(separator: "\n")
    }
}

/// An error as the app says it: the plain sentence for a stop, else its own text.
nonisolated func describe(_ error: any Error) -> String {
    if let stopped = error as? StoppedRun { return stopped.errorDescription ?? Stopping.sentence }
    return Stopping.isStop(error) ? Stopping.sentence : error.localizedDescription
}
