import Foundation
import IOKit

// Minimal SMC access: battery temperature, charge current and power that aren't in ioreg.
private struct SMCVersion { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
private struct SMCPLimitData { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
private struct SMCKeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0, attributes: UInt8 = 0 }
private struct SMCParam {
    var key: UInt32 = 0
    var vers = SMCVersion()
    var pLimit = SMCPLimitData()
    var keyInfo = SMCKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
}

final class SMC {
    static let shared = SMC()
    private var conn: io_connect_t = 0

    private init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        IOServiceOpen(service, mach_task_self_, 0, &conn)
        IOObjectRelease(service)
    }

    private func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func call(_ input: inout SMCParam) -> SMCParam? {
        var output = SMCParam()
        var size = MemoryLayout<SMCParam>.stride
        let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCParam>.stride, &output, &size)
        return (r == kIOReturnSuccess && output.result == 0) ? output : nil
    }

    /// Key type and size; nil — this Mac doesn't have the key.
    func info(_ key: String) -> (type: UInt32, size: UInt32)? {
        guard conn != 0 else { return nil }
        var p = SMCParam(); p.key = fourCC(key); p.data8 = 9
        guard let i = call(&p) else { return nil }
        return (i.keyInfo.dataType, i.keyInfo.dataSize)
    }

    func readBytes(_ key: String) -> [UInt8]? {
        guard let i = info(key) else { return nil }
        var q = SMCParam(); q.key = fourCC(key); q.keyInfo.dataSize = i.size; q.data8 = 5
        guard let out = call(&q) else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(i.size))) }
    }

    /// Key write. Works only as root (for a regular user the SMC answers "not privileged").
    @discardableResult
    func write(_ key: String, _ bytes: [UInt8]) -> Bool {
        #if HELPER_TEST
        return true   // Tests/helper-pace.sh doesn't touch the real keys
        #else
        guard let i = info(key) else { return false }
        var p = SMCParam(); p.key = fourCC(key); p.data8 = 6; p.keyInfo.dataSize = i.size
        withUnsafeMutableBytes(of: &p.bytes) { buf in
            for (j, b) in bytes.prefix(Int(i.size)).enumerated() { buf[j] = b }
        }
        return call(&p) != nil
        #endif
    }

    /// Key value as Double (supports flt and sp78).
    func read(_ key: String) -> Double? {
        guard conn != 0 else { return nil }
        var p = SMCParam(); p.key = fourCC(key); p.data8 = 9
        guard let info = call(&p) else { return nil }
        var q = SMCParam(); q.key = fourCC(key); q.keyInfo.dataSize = info.keyInfo.dataSize; q.data8 = 5
        guard let out = call(&q) else { return nil }
        let b = out.bytes
        switch info.keyInfo.dataType {
        case fourCC("flt "):
            let bits = UInt32(b.0) | UInt32(b.1) << 8 | UInt32(b.2) << 16 | UInt32(b.3) << 24
            return Double(Float(bitPattern: bits))
        case fourCC("sp78"):
            return Double(Int16(bitPattern: UInt16(b.0) << 8 | UInt16(b.1))) / 256
        default:
            return nil
        }
    }

    /// Charge current right now, mA (CHBI, little-endian ui32), readable without root.
    /// Verified only on firmware with the limit keys (bfF0): on others the key's meaning isn't confirmed, so nil there.
    func chargeCurrent() -> Int? {
        guard info("bfF0") != nil, let b = readBytes("CHBI"), b.count == 4 else { return nil }
        return Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
    }

    /// The battery's own current right now, mA: above zero goes into the battery, below zero comes out of it (B0AC, little-endian si16).
    /// Unlike CHBI this is what really flows: on a weak charger CHBI stays at the 4.5 A the charger is asked for while the battery drains.
    func batteryCurrent() -> Double? {
        le16("B0AC", "si16").map { Double(Int16(bitPattern: $0)) }.flatMap { abs($0) <= 20_000 ? $0 : nil }
    }

    /// Battery voltage right now, mV (B0AV, little-endian ui16).
    func batteryVoltage() -> Double? {
        le16("B0AV", "ui16").map(Double.init).flatMap { (5_000...20_000).contains($0) ? $0 : nil }
    }

    /// A two-byte key of exactly this type; nil — this Mac doesn't have it or stores it differently.
    private func le16(_ key: String, _ type: String) -> UInt16? {
        guard let i = info(key), i.size == 2, i.type == fourCC(type), let b = readBytes(key), b.count == 2 else { return nil }
        return UInt16(b[0]) | UInt16(b[1]) << 8
    }

    /// Battery temperature, °C — average of the sensors that respond.
    func batteryTemperature() -> Double? {
        let vals = ["TB0T", "TB1T", "TB2T"].compactMap { read($0) }.filter { $0 > 0 && $0 < 90 }
        return vals.isEmpty ? nil : vals.reduce(0, +) / Double(vals.count)
    }
}
