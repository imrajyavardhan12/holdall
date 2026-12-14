/// What quitting does next while shelves are saved: wait for files, save, or ask (ADR 0024). Pure: the app says what it
/// finds and carries out the answer.
///
/// Nothing is undone or stopped before the app is sure to quit: any question may still be answered with Cancel.
public struct QuitFlow: Sendable {
    public enum Problem: Sendable { case missingItems, writeFailed }
    public enum Choice: Sendable { case retry, cancel, quit }

    /// How long to wait for what is being prepared.
    public enum Patience: Sendable {
        /// Long enough for a slow drive.
        case full
        /// Only for what is ready to be handed over, which can't happen while a question is on screen.
        case handOver
    }

    public enum Step: Equatable, Sendable {
        /// Until everything is prepared or patience runs out.
        case wait(Patience)
        case save(accepting: Set<Problem>)
        case ask(Problem)
    }

    public enum Answer: Equatable, Sendable {
        case cancel
        /// Prepare what is missing again, then take the next step.
        case prepareAgain
        case carryOn
    }

    /// Consent to one kind of loss is none to the other.
    private var accepted: Set<Problem> = []
    /// `nil` once it ran out.
    private var patience: Patience? = .full

    public init() {}

    public mutating func runOutOfPatience() { patience = nil }

    /// - Parameters:
    ///   - isPreparing: Whether files are still being prepared for saving.
    ///   - hasArrivals: Files on no shelf yet, including those waiting for a hidden pin to show.
    public func next(isPreparing: Bool, hasArrivals: Bool) -> Step {
        if isPreparing || hasArrivals, let patience { return .wait(patience) }
        if hasArrivals, !accepted.contains(.missingItems) { return .ask(.missingItems) }
        return .save(accepting: accepted)
    }

    public mutating func chose(_ choice: Choice, about problem: Problem) -> Answer {
        switch choice {
        case .cancel:
            return .cancel
        case .retry:
            accepted = []
            patience = .full
            return .prepareAgain
        case .quit:
            accepted.insert(problem)
            patience = .handOver
            return .carryOn
        }
    }
}
