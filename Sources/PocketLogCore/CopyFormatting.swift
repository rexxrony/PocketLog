import Foundation

/// Thread-safe cached formatting helpers conforming to ISO 8601 and SI units with nonbreaking spaces.
/// Caching formatters avoids thousands of allocations when scrolling 170+ clip queues.
public enum CopyFormatting {
    private static let nbsp = "\u{00A0}"
    private static let cache = FormatterCache()

    private final class FormatterCache: @unchecked Sendable {
        private let lock = NSLock()
        private let isoFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()
        private let dateOnlyFormatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone.current
            f.dateFormat = "yyyy-MM-dd"
            return f
        }()
        private let dateTimeTokenFormatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone.current
            f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            return f
        }()

        func iso(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return isoFormatter.string(from: date)
        }

        func dateOnly(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return dateOnlyFormatter.string(from: date)
        }

        func dateTimeToken(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return dateTimeTokenFormatter.string(from: date)
        }
    }

    public static func iso8601Timestamp(_ date: Date = Date()) -> String {
        cache.iso(date)
    }

    public static func iso8601Date(_ date: Date) -> String {
        cache.dateOnly(date)
    }

    public static func iso8601DateTimeFileToken(_ date: Date) -> String {
        cache.dateTimeToken(date)
    }

    /// Formats byte counts using SI base-1000 units with nonbreaking space (for example, `124.5 MB`).
    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "0\(nbsp)B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1000.0 && unitIndex < units.count - 1 {
            value /= 1000.0
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(Int(value))\(nbsp)\(units[unitIndex])"
        }
        if value >= 100 {
            return String(format: "%.0f%@%@", value, nbsp, units[unitIndex])
        }
        return String(format: "%.1f%@%@", value, nbsp, units[unitIndex])
    }

    /// Formats duration in `HH:MM:SS` or `MM:SS`.
    public static func formatDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// Escapes a path for safe inclusion inside an ffmpeg `lut3d='...'` filtergraph option.
    public static func escapeFFmpegFilterPath(_ path: String) -> String {
        var escaped = String(path.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: ":", with: "\\:")
        escaped = escaped.replacingOccurrences(of: "'", with: "\\'")
        escaped = escaped.replacingOccurrences(of: "[", with: "\\[")
        escaped = escaped.replacingOccurrences(of: "]", with: "\\]")
        escaped = escaped.replacingOccurrences(of: ",", with: "\\,")
        escaped = escaped.replacingOccurrences(of: ";", with: "\\;")
        return escaped
    }

    /// Escapes a CSV field per RFC 4180.
    public static func escapeCSV(_ value: String) -> String {
        let needsQuoting = value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
        if !needsQuoting { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
