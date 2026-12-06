import Foundation

/// Temperatures from the chip's own sensors, read through the HID event system
/// (the same source menu bar monitors use). No admin rights needed. The die
/// sensors aren't labeled by block, so we report the hottest and the average.
struct Temps {
    var chipMax: Double?
    var chipAvg: Double?
    var chipSensors = 0
    var ssd: Double?
    var battery: Double?
}

final class TempReader {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyProp = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

    private let copyProp: CopyProp
    private let copyEvent: CopyEvent
    private let getFloat: GetFloat
    private let services: [(name: String, service: AnyObject)]
    private let client: AnyObject   // the sensors belong to this connection, so it must stay alive

    private static let temperatureEvent: Int64 = 15            // kIOHIDEventTypeTemperature
    private static let temperatureField: Int32 = 15 << 16      // its value field

    /// Loaded at run time: these are private functions, so if they change the
    /// temperature readout disappears and the rest of the app keeps working.
    init?() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func sym<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let create = sym("IOHIDEventSystemClientCreate", Create.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatching.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServices.self),
              let copyProp = sym("IOHIDServiceClientCopyProperty", CopyProp.self),
              let copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEvent.self),
              let getFloat = sym("IOHIDEventGetFloatValue", GetFloat.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // Apple's vendor page 0xff00, usage 5: temperature sensors.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []
        self.client = client
        self.copyProp = copyProp
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        services = list.map { s in (copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String ?? "", s) }
        guard !services.isEmpty else { return nil }
    }

    func read() -> Temps {
        var die: [Double] = [], ssd: [Double] = [], battery: [Double] = []
        for (name, s) in services {
            guard let ev = copyEvent(s, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { continue }
            let v = getFloat(ev, Self.temperatureField)
            guard v > 0, v < 130 else { continue }   // calibration channels report nonsense like -22
            if name.hasPrefix("PMU") && name.contains("tdie") { die.append(v) }
            else if name.hasPrefix("NAND") { ssd.append(v) }
            else if name.lowercased().contains("battery") { battery.append(v) }
        }
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
        return Temps(chipMax: die.max(), chipAvg: avg(die), chipSensors: die.count, ssd: avg(ssd), battery: avg(battery))
    }
}
