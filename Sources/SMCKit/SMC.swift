import Foundation
import CSMC

public enum SMCError: Error, CustomStringConvertible {
    case open(Int32), read(String, Int32), write(String, Int32), type(String)
    public var description: String {
        switch self {
        case .open(let r): return "Cannot open SMC (\(String(r, radix: 16)))"
        case .read(let k, let r): return "Cannot read \(k) (\(String(UInt32(bitPattern: r), radix: 16)))"
        case .write(let k, let r): return "Cannot write \(k) (\(String(UInt32(bitPattern: r), radix: 16))) — root required"
        case .type(let k): return "Unsupported data type for \(k)"
        }
    }
}

public func fourCC(_ s: String) -> UInt32 {
    s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}
public func fourCCString(_ v: UInt32) -> String {
    String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xff) }, encoding: .ascii) ?? "????"
}

public struct SMCValue {
    public let key: String
    public let type: String
    public let bytes: [UInt8]

    public var double: Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            return Double(Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24))
        case "ui8 ": return bytes.first.map(Double.init)
        case "ui16": return bytes.count >= 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) : nil
        case "ui32": return bytes.count >= 4 ? Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) : nil
        case "fpe2": return bytes.count >= 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4 : nil
        case "sp78": return bytes.count >= 2 ? Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256 : nil
        default: return nil
        }
    }
}

public final class SMC {
    private var conn: io_connect_t = 0

    public init() throws {
        let r = smc_open(&conn)
        guard r == KERN_SUCCESS else { throw SMCError.open(r) }
    }
    deinit { smc_close(conn) }

    public func read(_ key: String) throws -> SMCValue {
        var v = SMCVal()
        let r = smc_read(conn, fourCC(key), &v)
        guard r == KERN_SUCCESS else { throw SMCError.read(key, r) }
        let bytes = withUnsafeBytes(of: v.bytes) { Array($0.prefix(Int(v.dataSize))) }
        return SMCValue(key: key, type: fourCCString(v.dataType), bytes: bytes)
    }

    public func double(_ key: String) -> Double? { (try? read(key))?.double }

    public func write(_ key: String, bytes: [UInt8]) throws {
        let r = bytes.withUnsafeBufferPointer { smc_write(conn, fourCC(key), $0.baseAddress, UInt32($0.count)) }
        guard r == KERN_SUCCESS else { throw SMCError.write(key, r) }
    }

    /// Writes a number, encoding it according to the key's existing type.
    public func write(_ key: String, value: Double) throws {
        let cur = try read(key)
        let bytes: [UInt8]
        switch cur.type {
        case "flt ":
            let b = Float(value).bitPattern
            bytes = [UInt8(b & 0xff), UInt8(b >> 8 & 0xff), UInt8(b >> 16 & 0xff), UInt8(b >> 24)]
        case "ui8 ": bytes = [UInt8(max(0, min(255, value)))]
        case "fpe2":
            let v = UInt16(max(0, min(16383, value)) * 4)
            bytes = [UInt8(v >> 8), UInt8(v & 0xff)]
        default: throw SMCError.type(key)
        }
        try write(key, bytes: bytes)
    }

    public func allKeys() -> [String] {
        let n = smc_key_count(conn)
        var out: [String] = []
        out.reserveCapacity(Int(n))
        for i in 0..<n {
            var k: UInt32 = 0
            if smc_key_at_index(conn, i, &k) == KERN_SUCCESS { out.append(fourCCString(k)) }
        }
        return out
    }
}
