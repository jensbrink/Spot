// Drives BluetoothBase through an AiLink case session with frames from a real case.
import Foundation
import CoreBluetooth

var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { failures += 1; print("FAIL \(line): \(msg)") } }
func h(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }

MainActor.assumeIsolated {
    UserDefaults.standard.removeObject(forKey: "kendte-baser")
    let b = BluetoothBase()
    var events: [BaseEvent] = []
    b.onEvent = { events.append($0) }
    b.activate()
    let m = CBCentralManager.last!
    b.centralManagerDidUpdateState(m)

    // Discovery: a Temprobe, an AiLink case, and an unrelated FFE0 gadget.
    let temprobe = CBPeripheral(); temprobe.name = "BBQB1"
    let box = CBPeripheral(); box.name = "BT24_AAE8"
    let other = CBPeripheral(); other.name = "BT24_1234"
    m.known = [temprobe, box, other]
    b.startDiscovery()
    let maker = Data(h("49 6E 00 55 00 03 00 01 E8 AA 00 ED B6 01"))
    b.centralManager(m, didDiscover: temprobe, advertisementData: [:], rssi: -60)
    b.centralManager(m, didDiscover: box, advertisementData: [CBAdvertisementDataManufacturerDataKey: maker], rssi: -50)
    b.centralManager(m, didDiscover: other, advertisementData: [CBAdvertisementDataManufacturerDataKey: Data(h("01 02 03"))], rssi: -40)
    var listed: [DiscoveredBase] = []
    for case .discovered(let l) in events { listed = l }
    check(listed.count == 2, "two thermometers listed, gadget ignored")
    check(listed.first { $0.id == box.identifier.uuidString }?.kind == .ailink, "case recognised")
    check(listed.first { $0.id == temprobe.identifier.uuidString }?.kind == .temprobe, "temprobe recognised")
    b.stopDiscovery()

    // Connect to the case.
    b.connect(to: box.identifier.uuidString)
    check(m.connects.last == box.identifier, "pending connect without a new scan")
    b.centralManager(m, didConnect: box)
    check(box.discovered.map(\.uuidString) == ["FFE0"], "asks for FFE0")
    let ffe1 = CBCharacteristic("FFE1", [.write, .writeWithoutResponse])
    let ffe2 = CBCharacteristic("FFE2", [.notify])
    let ffe3 = CBCharacteristic("FFE3", [.write, .writeWithoutResponse, .notify])
    box.services = [CBService("FFE0", [ffe1, ffe2, ffe3])]
    b.peripheral(box, didDiscoverServices: nil)
    b.peripheral(box, didDiscoverCharacteristicsFor: box.services![0], error: nil)
    check(box.notifying == ["FFE2", "FFE3"], "subscribes FFE2, FFE3")
    events = []
    b.peripheral(box, didUpdateNotificationStateFor: ffe2, error: nil)
    check(!events.contains { if case .phase(.connected) = $0 { return true }; return false }, "not ready after one")
    b.peripheral(box, didUpdateNotificationStateFor: ffe3, error: nil)
    check(events.contains { if case .phase(.connected) = $0 { return true }; return false }, "connected")
    check(box.writes.first?.0 == "FFE3" && box.writes.first?.1.prefix(3) == [0xA6, 0x11, 0x23], "handshake first")
    check(box.writes.first?.2 == .withoutResponse, "written without response")

    // Writes go one at a time; let the gap pass.
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    check(box.writes.count == 3 && box.writes[1].1 == AiLink.versionQuery, "version and time follow")
    b.send(BaseAlarmSetting(targetC: 60))
    b.stopBeep()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    check(box.writes.count == 3, "no alarm commands to a case")

    // The case's challenge gets the TEA answer.
    ffe3.value = Data(h("A6 11 23 C9 2C CB 63 23 D6 3F 58 54 B9 E5 30 A2 CC AF 47 6D"))
    b.peripheral(box, didUpdateValueFor: ffe3, error: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    check(box.writes.last?.1 == h("A6 11 24 AB 4D D0 8C 37 8E 0C 22 57 AA A8 A9 B9 62 BD 6B 11"), "challenge answered")

    // A status split over two packets.
    events = []
    let s25 = h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4D 16 00 62 B9 B7 54 EC 3F 7A")
    ffe2.value = Data(s25[0..<20]); b.peripheral(box, didUpdateValueFor: ffe2, error: nil)
    check(events.isEmpty, "half a frame: nothing yet")
    ffe2.value = Data(s25[20...]); b.peripheral(box, didUpdateValueFor: ffe2, error: nil)
    var readings: [(Double, Bool)] = []
    func collect() { readings = events.compactMap { if case .reading(let r, let v) = $0 { return (r.internalC, v) }; return nil } }
    collect()
    check(readings.count == 1 && readings[0] == (25, true), "25 degrees")
    check(events.contains { if case .batteries(let x) = $0 { return x == Batteries(probe: 99, base: 100) }; return false }, "batteries")
    ffe2.value = Data(s25); b.peripheral(box, didUpdateValueFor: ffe2, error: nil)
    collect()
    check(readings.count == 1, "same value within a second is held back")
    ffe2.value = Data(h("A7 00 55 19 EB FE 00 B9 D3 54 EA E7 03 47 FC 09 3B 13 B2 BC B7 4E 16 00 62 B9 B7 54 EC 40 7A"))
    b.peripheral(box, didUpdateValueFor: ffe2, error: nil)
    collect()
    check(readings.count == 2 && readings[1].0 == 26, "a change passes at once")
    check(events.filter { if case .batteries = $0 { return true }; return false }.count == 1, "batteries only on change")

    // A status with no probe connected: invalid reading.
    let empty = AiLink.a7([0x02, 0x01, 0x01, 0x00, 0x64, 0x00, 0, 0, 0], cid: h("00 55"), mac: h("E8 AA 00 ED B6 01"))
    ffe2.value = Data(empty); b.peripheral(box, didUpdateValueFor: ffe2, error: nil)
    collect()
    check(readings.last.map { $0.1 == false } == true, "no probe: invalid reading")

    // Probe back in the case: the link drops and waits.
    events = []
    b.centralManager(m, didDisconnectPeripheral: box, error: nil)
    check(events.contains { if case .phase(.searching) = $0 { return true }; return false }, "searching after drop")
    check(m.connects.last == box.identifier, "pending connect kept")

    // A fresh app knows the case's key without scanning.
    let b2 = BluetoothBase(); b2.activate()
    let m2 = CBCentralManager.last!; m2.known = [box]
    b2.centralManagerDidUpdateState(m2)
    b2.connect(to: box.identifier.uuidString)
    check(m2.connects == [box.identifier] && !m2.isScanning, "remembered key: connects directly")

    // A case whose key is unknown (e.g. after reinstall) is found by scanning first.
    let lost = CBPeripheral(); m2.known.append(lost)
    UserDefaults.standard.set(try! JSONEncoder().encode([lost.identifier.uuidString: KnownBases.Entry(kind: .ailink)]), forKey: "kendte-baser")
    let b3 = BluetoothBase(); b3.activate()
    let m3 = CBCentralManager.last!; m3.known = [lost]
    b3.centralManagerDidUpdateState(m3)
    b3.connect(to: lost.identifier.uuidString)
    check(m3.isScanning && m3.connects.isEmpty, "case without key: scans first")
    b3.centralManager(m3, didDiscover: lost, advertisementData: [CBAdvertisementDataManufacturerDataKey: maker], rssi: -50)
    check(m3.connects == [lost.identifier] && !m3.isScanning, "key learned, then connects")

    // A Temprobe session still asks for FFF0.
    let t = CBPeripheral(); m2.known.append(t)
    b2.connect(to: t.identifier.uuidString)
    check(m2.connects.last == t.identifier, "base saved before kinds existed: Temprobe, connects directly")
    b2.centralManager(m2, didConnect: t)
    check(t.discovered.map(\.uuidString) == ["FFF0"], "temprobe asks for FFF0")
}
print(failures == 0 ? "BLE OK" : "\(failures) failures")
