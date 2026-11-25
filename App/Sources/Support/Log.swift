import Foundation
import os

/// Unified-logging categories. View with: `log stream --predicate 'subsystem == "<bundle id>"'`.
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "Holdall"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let shelf = Logger(subsystem: subsystem, category: "shelf")
    static let activation = Logger(subsystem: subsystem, category: "activation")
    static let links = Logger(subsystem: subsystem, category: "links")
    static let services = Logger(subsystem: subsystem, category: "services")
    static let watch = Logger(subsystem: subsystem, category: "watch")
    static let actions = Logger(subsystem: subsystem, category: "actions")
}
