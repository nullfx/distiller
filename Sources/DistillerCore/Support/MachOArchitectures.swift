import Foundation

/// The CPU architectures in a Mach-O file (thin or universal), from its header alone.
public enum MachOArchitectures {
    public enum CPU: Equatable, Sendable {
        case x86_64, arm64, other(Int32)

        init(_ type: Int32) {
            switch type {
            case 0x0100_0007: self = .x86_64
            case 0x0100_000C: self = .arm64
            default: self = .other(type)
            }
        }
    }

    /// The architectures in the file at `url`; empty if it isn't Mach-O.
    public static func architectures(in url: URL) -> [CPU] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return [] }
        return architectures(header: header)
    }

    public static func contains(_ cpu: CPU, in url: URL) -> Bool {
        architectures(in: url).contains(cpu)
    }

    /// Reads a header: a universal file's architecture table (big-endian), or a thin file's
    /// own CPU type (little-endian for the 64-bit magic).
    static func architectures(header: Data) -> [CPU] {
        let bytes = [UInt8](header)
        func big(_ offset: Int) -> UInt32? {
            guard offset + 4 <= bytes.count else { return nil }
            return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        func little(_ offset: Int) -> UInt32? {
            guard offset + 4 <= bytes.count else { return nil }
            return bytes[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }
        guard let magic = big(0) else { return [] }
        switch magic {
        case 0xCAFE_BABE, 0xCAFE_BABF:
            // fat_arch entries are 20 bytes (fat_arch_64: 32), after the 8-byte header.
            let stride = magic == 0xCAFE_BABE ? 20 : 32
            guard let count = big(4), count < 64 else { return [] }
            return (0..<Int(count)).compactMap { index in big(8 + index * stride).map { CPU(Int32(bitPattern: $0)) } }
        case 0xCFFA_EDFE, 0xCEFA_EDFE:
            return little(4).map { [CPU(Int32(bitPattern: $0))] } ?? []
        default:
            return []
        }
    }
}
