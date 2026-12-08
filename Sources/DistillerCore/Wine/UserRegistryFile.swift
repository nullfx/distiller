import Foundation

/// Sets string values in a bottle's `user.reg` (HKEY_CURRENT_USER) directly, for settings Wine
/// reads when it starts (the macOS driver's keyboard options) and that must be applied before
/// every launch: going through Wine's registry tool would mean waiting for the bottle to be
/// idle, which never happens while a launcher runs. Wine reads the file when its server starts
/// and writes it back when it saves, so a change made while the bottle is running applies from
/// its next start. The file is replaced atomically; nothing else in it changes.
enum UserRegistryFile {
    /// A value as Wine writes it: a string, a DWORD, or (`delete`) none, so Windows' default applies.
    enum Value: Equatable {
        case string(String)
        case dword(UInt32)
        case delete
    }

    /// Sets `values` in `key` (a path under HKEY_CURRENT_USER, such as `Software\Wine\Mac Driver`),
    /// adding the key if it isn't there. Returns false (doing nothing) when the file doesn't exist
    /// yet or already has these values.
    @discardableResult
    static func set(_ values: [(name: String, value: String)], key: String, in file: URL, now: Date = Date()) throws -> Bool {
        try set(values.map { ($0.name, Value.string($0.value)) }, key: key, in: file, now: now)
    }

    @discardableResult
    static func set(_ values: [(name: String, value: Value)], key: String, in file: URL, now: Date = Date()) throws -> Bool {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        let updated = setting(values, key: key, in: text, now: now)
        guard updated != text else { return false }
        try updated.write(to: file, atomically: true, encoding: .utf8)
        return true
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func setting(_ values: [(name: String, value: String)], key: String, in text: String, now: Date) -> String {
        setting(values.map { ($0.name, Value.string($0.value)) }, key: key, in: text, now: now)
    }

    static func setting(_ values: [(name: String, value: Value)], key: String, in text: String, now: Date) -> String {
        var lines = text.components(separatedBy: "\n")
        let header = "[" + escaped(key) + "]"
        let line = { (name: String, value: Value) -> String in
            switch value {
            case .string(let text): return "\"\(escaped(name))\"=\"\(escaped(text))\""
            case .dword(let number): return "\"\(escaped(name))\"=dword:" + String(format: "%08x", number)
            case .delete: return ""
            }
        }
        guard let start = lines.firstIndex(where: { $0.lowercased().hasPrefix(header.lowercased()) }) else {
            let values = values.filter { $0.value != .delete }
            guard !values.isEmpty else { return text }
            // Wine keeps keys sorted, but reads them in any order.
            let seconds = Int(now.timeIntervalSince1970)
            let filetime = String(UInt64(now.timeIntervalSince1970 + 11_644_473_600) * 10_000_000, radix: 16)
            var section = ["", "\(header) \(seconds)", "#time=\(filetime)"] + values.map(line)
            if lines.last == "" { lines.removeLast() } else { section.append("") }
            return (lines + section + [""]).joined(separator: "\n")
        }
        var end = lines.index(after: start)
        while end < lines.count, !lines[end].hasPrefix("[") { end += 1 }
        // The section's last line before the blank line that separates sections.
        var insertAt = end
        while insertAt > start + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
        for (name, value) in values {
            let prefix = "\"\(escaped(name))\"="
            if let existing = (start + 1..<insertAt).first(where: { lines[$0].lowercased().hasPrefix(prefix.lowercased()) }) {
                if value == .delete {
                    lines.remove(at: existing)
                    insertAt -= 1
                } else {
                    lines[existing] = line(name, value)
                }
            } else if value != .delete {
                lines.insert(line(name, value), at: insertAt)
                insertAt += 1
            }
        }
        return lines.joined(separator: "\n")
    }
}
