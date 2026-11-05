/// What the system's "reopen" event means. It says the app was launched again, which opens a new shelf, but Shortcuts
/// sends one too, on the way to running an action (ADR 0018): that isn't the user asking for a shelf.
///
/// Shortcuts' runner is a new process each time, and often can't be named yet when its event arrives. A launch from the
/// command line can't be named either, so a sender with no name gets a moment: for its name, or for the action that follows
/// Shortcuts' event, measured about 70 ms behind it.
public enum ReopenEvent {
    /// How long to wait on a sender with no name.
    public static let waitForAnUnnamedSender: Duration = .milliseconds(250)

    private static let shortcutsApps = ["com.apple.WorkflowKit", "com.apple.shortcuts"]

    /// `nil` when it can't be told yet: ask again after `waitForAnUnnamedSender`, with what has happened since.
    public static func opensShelf(sentBy bundleID: String?) -> Bool? {
        guard let bundleID else { return nil }
        return !shortcutsApps.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    /// The answer after waiting. `actionFollowed`: a Shortcuts action started since the event.
    public static func opensShelf(sentBy bundleID: String?, actionFollowed: Bool) -> Bool {
        !actionFollowed && (opensShelf(sentBy: bundleID) ?? true)
    }
}
