import Foundation
import os

/// Local-only logging. Visible in Console.app under subsystem "org.hatchapp.Hatch".
enum Log {
    static let general = Logger(subsystem: "org.hatchapp.Hatch", category: "general")
    static let windows = Logger(subsystem: "org.hatchapp.Hatch", category: "windows")
    static let dock = Logger(subsystem: "org.hatchapp.Hatch", category: "dock")
    static let input = Logger(subsystem: "org.hatchapp.Hatch", category: "input")
}
