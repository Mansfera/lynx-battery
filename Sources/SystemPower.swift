import Foundation
import IOKit.ps

/// Mac without a battery (iMac, mini, Studio): whether there's a battery according to macOS, and how much the system draws.
/// A separate file because the helper doesn't need it: its binary doesn't change, so the app doesn't ask for a password on update.
enum SystemPower {
    /// Adapter just plugged in: for up to a minute macOS still reports the old battery current, and it looks like the battery still powers the Mac.
    /// PDTR and PSTR are live: if the adapter covers the draw, there's actually no discharge.
    static func dropStaleDrain(_ b: inout BatterySnapshot) {
        guard b.drainingOnAC, let input = SMC.shared.read("PDTR"), let load = SMC.shared.read("PSTR"),
              input > 0, input >= load - 0.5 else { return }
        b.watts = 0
    }

    /// While charging, BatteryReader takes the current from CHBI, and that is what the charger asks for, not what reaches the battery:
    /// on an 8 W brick it stays at 4.5 A while the battery drains, and the flow showed 50 W going into it.
    /// B0AC and B0AV are the battery's own live current and voltage. Here and not in BatteryReader, so the helper binary doesn't change.
    static func liveBattery(_ b: inout BatterySnapshot) {
        guard b.onAC, b.isCharging, let mA = smc16("B0AC", "si16").map({ Double(Int16(bitPattern: $0)) }),
              let mV = smc16("B0AV", "ui16").map(Double.init), (5000...20000).contains(mV) else { return }
        b = withBattery(b, watts: mV * mA / 1_000_000)
    }

    /// The Mac gets the input minus what the battery takes, or plus what the battery gives.
    static func withBattery(_ b: BatterySnapshot, watts: Double) -> BatterySnapshot {
        var b = b
        b.watts = watts
        b.systemWatts = max(0, b.inputWatts - watts)
        return b
    }

    /// A two-byte little-endian key of exactly this type; nil — this Mac doesn't have it or stores it differently.
    private static func smc16(_ key: String, _ type: String) -> UInt16? {
        guard let i = SMC.shared.info(key), i.size == 2, i.type == type.utf8.reduce(0, { $0 << 8 | UInt32($1) }),
              let v = SMC.shared.readBytes(key), v.count == 2 else { return nil }
        return UInt16(v[0]) | UInt16(v[1]) << 8
    }

    /// On battery, SystemLoad and the current update once a minute, while PSTR is live — the same as in the "Whole Mac right now" breakdown.
    static func liveDraw(_ b: inout BatterySnapshot) {
        guard !b.onAC, let load = SMC.shared.read("PSTR"), plausible(load) else { return }
        b.systemWatts = load
    }

    /// IOPS is the same source pmset uses. The AppleSmartBattery service alone proves nothing:
    /// it can exist on a Mac without a battery. NULL is an error, not "no battery"; then BatteryReader decides.
    static func hasInternalBattery() -> Bool {
        #if SIMULATE_NO_BATTERY
        return false
        #else
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return true }
        return hasInternalBattery(in: list.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        })
        #endif
    }

    /// A UPS also shows up in this list, but it doesn't make a desktop Mac a laptop.
    static func hasInternalBattery(in sources: [[String: Any]]) -> Bool {
        sources.contains { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType && $0[kIOPSIsPresentKey] as? Bool != false }
    }

    /// PSTR — the whole system (on a MacBook it matches the battery's SystemLoad), PDTR — input from the power supply.
    /// Both are readable without root. nil — this Mac doesn't report it.
    static func readWatts() -> Double? {
        #if SIMULATE_NO_WATTS
        return nil
        #else
        return ["PSTR", "PDTR"].lazy.compactMap { SMC.shared.read($0) }.first(where: plausible)
        #endif
    }

    /// A running Mac doesn't draw less than a watt: zero or garbage means "unknown", not a reading.
    static func plausible(_ watts: Double) -> Bool { watts.isFinite && watts >= 1 && watts < 1000 }
}
