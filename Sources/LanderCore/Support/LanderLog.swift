import Foundation

/// Lander's log: one line per event on standard output, which Docker keeps. Nothing secret is
/// ever passed here: addon links, keys, tokens and passwords are left out by the callers, and
/// request lines are written without their query strings.
public struct LanderLog: Sendable {
    public enum Level: Int, Sendable, Comparable {
        case debug, info, warning, error
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
        var label: String { ["debug", "info", "warning", "error"][rawValue] }
    }

    public var level: Level

    public init(level: Level = .info) {
        self.level = level
    }

    private func write(_ l: Level, _ message: @autoclosure () -> String) {
        guard l >= level else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(l.label) \(message())\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    public func debug(_ message: @autoclosure () -> String) { write(.debug, message()) }
    public func info(_ message: @autoclosure () -> String) { write(.info, message()) }
    public func warning(_ message: @autoclosure () -> String) { write(.warning, message()) }
    public func error(_ message: @autoclosure () -> String) { write(.error, message()) }
}
