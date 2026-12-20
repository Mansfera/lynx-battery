import Foundation

// Charge start. Pure logic only: doesn't touch the settings file or the helper.

var failures = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    let ok = got == want
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : ": got \(String(describing: got)), want \(String(describing: want))")")
}

var h = FirmwareHold()
h.update(limit: 90, shown: 90, macPercent: 91, charging: false, willDrain: false)
check("reaching the limit holds at the firmware's number", h.upper, 91)

// This is how it stayed on a real Mac: bounds 90–91 with a 99 limit, charging never started at all
h.update(limit: 99, shown: 90, macPercent: 91, charging: false, willDrain: false)
check("raising the limit while holding drops the old upper bound", h.upper, nil)
h.update(limit: 99, shown: 90, macPercent: 91, charging: false, willDrain: false)
check("and it stays dropped before charging is seen", h.upper, nil)

h = FirmwareHold()
h.update(limit: 90, shown: 90, macPercent: 91, charging: false, willDrain: false)
h.update(limit: 90, shown: 88, macPercent: 89, charging: false, willDrain: false)
check("sailing below the same limit keeps the hold", h.upper, 91)
h.update(limit: 90, shown: 85, macPercent: 86, charging: true, willDrain: false)
check("charging again below the limit ends the hold", h.upper, nil)

h = FirmwareHold()
h.update(limit: 90, shown: 90, macPercent: 91, charging: false, willDrain: false)
h.update(limit: 85, shown: 90, macPercent: 91, charging: false, willDrain: false)
check("lowering the limit without a drain holds at the current number", h.upper, 91)
h.update(limit: 85, shown: 90, macPercent: 91, charging: false, willDrain: true)
check("draining releases the hold", h.upper, nil)

h = FirmwareHold()
h.update(limit: 90, shown: 90, macPercent: 91, charging: false, willDrain: false)
h.reset()
check("reset clears the hold", h.upper, nil)

let starting = BatteryReader.liveCharge(current: 1740, amperage: -249)
check("live current wins over a stale drain: charging", starting.charging, true)
check("live current wins over a stale drain: current", starting.mA, 1740)
let stopped = BatteryReader.liveCharge(current: 0, amperage: 1747)
check("no live current wins over a stale charge: charging", stopped.charging, false)
check("no live current wins over a stale charge: current", stopped.mA, 0)
let draining = BatteryReader.liveCharge(current: 0, amperage: -600)
check("a real drain stays a drain: charging", draining.charging, false)
check("a real drain stays a drain: current", draining.mA, -600)
// What an 8 W brick did on a real Mac: asked for 4.52 A the whole time while 1.5 A flowed out of the battery
let weak = BatteryReader.liveCharge(current: 4520, amperage: 0, battery: -1505)
check("the battery's own current beats the asked one: still charging", weak.charging, true)
check("the battery's own current beats the asked one: current", weak.mA, -1505)
let tapering = BatteryReader.liveCharge(current: 4520, amperage: 4400, battery: 310)
check("near full the battery takes less than it's offered", tapering.mA, 310)
let held = BatteryReader.liveCharge(current: 0, amperage: 1747, battery: 12)
check("holding: sensor noise isn't a charge", held.mA, 0)
let heldDrain = BatteryReader.liveCharge(current: 0, amperage: 0, battery: -900)
check("holding under a heavy load: the drain shows at once, not a minute later", heldDrain.mA, -900)

// CHIE self-test. macOS refreshes the battery reading about once a minute, so one from before the pause proves nothing
do {
    let t0 = Date()
    func verdict(after s: TimeInterval, reading: TimeInterval?, onAC: Bool = true, cableGone: Bool = false,
                 charging: Bool, watts: Double) -> CHIETest.Verdict {
        CHIETest.verdict(started: t0, now: t0.addingTimeInterval(s), readingAt: reading.map { t0.addingTimeInterval($0) },
                         onAC: onAC, cableGone: cableGone, charging: charging, watts: watts)
    }
    check("CHIE: too early to judge", verdict(after: 10, reading: 8, charging: false, watts: 0), .wait)
    check("CHIE: a reading from before the pause still says charging — wait", verdict(after: 25, reading: -30, charging: true, watts: 20), .wait)
    check("CHIE: a drain from before plugging in isn't the key cutting the adapter", verdict(after: 25, reading: -30, charging: false, watts: -9), .wait)
    check("CHIE: a reading from the first seconds isn't settled either", verdict(after: 25, reading: 5, charging: false, watts: 0), .wait)
    check("CHIE: a fresh reading, charging held", verdict(after: 50, reading: 30, charging: false, watts: 0), .inhibit)
    check("CHIE: a fresh reading, still charging", verdict(after: 50, reading: 30, charging: true, watts: 20), CHIETest.Verdict.none)
    check("CHIE: a fresh reading, adapter there but the battery runs the Mac", verdict(after: 50, reading: 30, charging: false, watts: -9), .adapter)
    check("CHIE: a weak charger that still charges isn't an adapter cut", verdict(after: 50, reading: 30, charging: true, watts: -9), CHIETest.Verdict.none)
    check("CHIE: the adapter dropped with the cable in", verdict(after: 25, reading: -30, onAC: false, charging: false, watts: -9), .adapter)
    check("CHIE: the cable was pulled — that says nothing", verdict(after: 25, reading: -30, onAC: false, cableGone: true, charging: false, watts: -9), .restart)
    check("CHIE: no reading time on this Mac — wait out a refresh", verdict(after: 60, reading: nil, charging: true, watts: 20), .wait)
    check("CHIE: and then judge", verdict(after: 91, reading: nil, charging: true, watts: 20), CHIETest.Verdict.none)
    check("CHIE: a reading that never refreshes doesn't hang the test", verdict(after: 91, reading: -30, charging: false, watts: 0), .inhibit)
}

let charger = PowerPort(connected: true, transports: ["CC"])
// What a real Smart M80C showed at 65 W
let monitor = PowerPort(connected: true, transports: ["CC", "USB2", "DisplayPort"])
let tbMonitor = PowerPort(connected: true, transports: ["CC", "USB2", "CIO"])
let dock = PowerPort(connected: true, transports: ["CC", "USB3"])
let yubikey = PowerPort(connected: true, transports: ["CC", "USB2"])
let empty = PowerPort(connected: false, transports: [])
func canCut(_ ports: [PowerPort], adapterOn: Bool = true, onAC: Bool = true, wallFor: TimeInterval = 60) -> Bool {
    AdapterCut.allowed(ports, adapterOn: adapterOn, onAC: onAC, wallFor: wallFor)
}
check("a plain charger can be cut", canCut([charger, empty]), true)
check("a monitor on the power cable blocks the cut", canCut([monitor, empty]), false)
check("a Thunderbolt monitor blocks the cut", canCut([tbMonitor, empty]), false)
check("a monitor on another port blocks the cut", canCut([charger, monitor]), false)
check("a dock blocks the cut", canCut([dock, empty]), false)
check("a YubiKey on another port doesn't block it", canCut([charger, yubikey]), true)
check("no cut on battery", canCut([empty, yubikey], onAC: false, wallFor: 0), false)
check("no cut right after plugging in", canCut([charger], wallFor: 5), false)
check("a monitor that appears mid-drain ends the cut", canCut([monitor], adapterOn: false, onAC: false, wallFor: 0), false)
check("the drain goes on while the cable is in", canCut([charger], adapterOn: false, onAC: false, wallFor: 0), true)
check("pulling the cable ends the cut", canCut([empty, empty], adapterOn: false, onAC: false, wallFor: 0), false)
check("a YubiKey left in doesn't keep the cut going", canCut([yubikey, empty], adapterOn: false, onAC: false, wallFor: 0), false)
check("a Mac without these ports keeps draining", canCut([], adapterOn: false, onAC: false, wallFor: 0), true)

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
