/// What quitting does next while shelves are saved: wait for files, save, or ask (ADR 0024). Pure: the app says what it
/// finds and carries out the answer.
public struct QuitFlow: Sendable {
    public enum Problem: Sendable { case missingItems, writeFailed }
    public enum Choice: Sendable { case retry, cancel, quit }

    public enum Step: Equatable, Sendable {
        /// Until what is being prepared is ready, or patience runs out.
        case wait
        case save(accepting: Set<Problem>)
        case ask(Problem)
    }

    public enum Answer: Equatable, Sendable {
        case cancel
        /// Prepare what is missing again, then take the next step.
        case prepareAgain
        /// Stop waiting for files, but take what is ready already, then take the next step: while the question was on
        /// screen nothing could be handed over.
        case stopPreparing
        case carryOn
    }

    /// Consent to one kind of loss is none to the other.
    private var accepted: Set<Problem> = []
    private var isOutOfPatience = false

    public init() {}

    public mutating func runOutOfPatience() { isOutOfPatience = true }

    /// - Parameters:
    ///   - isPreparing: Whether files are still being prepared for saving.
    ///   - hasArrivals: Whether some of them are on no shelf yet, so that a save wouldn't miss them.
    public func next(isPreparing: Bool, hasArrivals: Bool) -> Step {
        if isPreparing, !isOutOfPatience { return .wait }
        if hasArrivals, !accepted.contains(.missingItems) { return .ask(.missingItems) }
        return .save(accepting: accepted)
    }

    public mutating func chose(_ choice: Choice, about problem: Problem, isPreparing: Bool) -> Answer {
        switch choice {
        case .cancel:
            return .cancel
        case .retry:
            accepted = []
            isOutOfPatience = false
            return .prepareAgain
        case .quit:
            accepted.insert(problem)
            isOutOfPatience = false
            return isPreparing ? .stopPreparing : .carryOn
        }
    }
}
