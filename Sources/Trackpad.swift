import Foundation

// The optional four-finger shortcut is isolated here. Apple's MultitouchSupport
// interface is private and may change. Do not load it for users who leave it off.
// ABI reference: https://github.com/calftrail/TrackMagic/blob/master/MultitouchSupport.h
private typealias Device = UnsafeRawPointer
private typealias FrameHandler = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32) -> Void
private struct TouchAPI {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias Dimensions = @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias Register = @convention(c) (Device, FrameHandler) -> Void
    typealias Start = @convention(c) (Device, Int32) -> Int32
    typealias Stop = @convention(c) (Device) -> Int32
    typealias Running = @convention(c) (Device) -> Bool

    static let shared = TouchAPI()
    let devices: CreateList
    let dimensions: Dimensions
    let subscribe: Register
    let unsubscribe: Register
    let start: Start
    let stop: Stop
    let running: Running

    private init?() {
        // Keep the system image loaded for the lifetime of the callback trampoline.
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let lib = dlopen(path, RTLD_NOW | RTLD_LOCAL),
              let create = dlsym(lib, "MTDeviceCreateList"),
              let size = dlsym(lib, "MTDeviceGetSensorSurfaceDimensions"),
              let register = dlsym(lib, "MTRegisterContactFrameCallback"),
              let unregister = dlsym(lib, "MTUnregisterContactFrameCallback"),
              let begin = dlsym(lib, "MTDeviceStart"),
              let end = dlsym(lib, "MTDeviceStop"),
              let active = dlsym(lib, "MTDeviceIsRunning") else { return nil }
        devices = unsafeBitCast(create, to: CreateList.self)
        dimensions = unsafeBitCast(size, to: Dimensions.self)
        subscribe = unsafeBitCast(register, to: Register.self)
        unsubscribe = unsafeBitCast(unregister, to: Register.self)
        start = unsafeBitCast(begin, to: Start.self)
        stop = unsafeBitCast(end, to: Stop.self)
        running = unsafeBitCast(active, to: Running.self)
    }
}

// Touch records belong to the device thread and are valid only inside the callback.
// Reduce a frame to four active contact positions. Ignore normal typing, mouse, and
// one/two/three-finger input without reading their positions.
enum FrameReader {
    static func contacts(_ data: UnsafeRawPointer?, count: Int32) -> [Contact] {
        guard let data, (4...16).contains(count) else { return [] }
        var contacts: [Contact] = []
        contacts.reserveCapacity(4)
        for i in 0..<Int(count) {
            let p = data.advanced(by: i * 96)
            let state = p.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            if state != 3 && state != 4 { continue }
            guard contacts.count < 4 else { return [] }
            let x = p.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = p.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard (0...1).contains(x) && (0...1).contains(y) else { return [] }
            let id = p.loadUnaligned(fromByteOffset: 16, as: Int32.self)
            contacts.append(Contact(id: id, x: x, y: y))
        }
        return contacts.count == 4 ? contacts : []
    }
}

private final class FrameRouter: @unchecked Sendable {
    static let shared = FrameRouter()
    private let lock = NSLock()
    private var detectors = [UInt: PinchDetector]()
    private var handler: ((PinchAction) -> Void)?

    func configure(devices: [Device], handler: ((PinchAction) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        detectors.removeAll()
        for device in devices { detectors[UInt(bitPattern: device)] = PinchDetector() }
        self.handler = handler
    }

    func receive(_ device: Device, _ data: UnsafeRawPointer?, _ count: Int32, _ time: TimeInterval) {
        let key = UInt(bitPattern: device)
        lock.lock()
        defer { lock.unlock() }
        guard let callback = handler, let action = detectors[key]?.consume(
            FrameReader.contacts(data, count: count), at: time
        ) else { return }
        DispatchQueue.main.async { callback(action) }
    }
}

private let readFrame: FrameHandler = { device, data, count, time, _ in
    if let device { FrameRouter.shared.receive(device, data, count, time) }
}

@MainActor
final class Trackpad {
    private var retainedList: CFArray?
    private var active: [Device] = []
    private var started = Set<Device>()
    private var generation: UInt = 0
    var onGesture: ((PinchAction) -> Void)?

    func start() -> Bool {
        stop()
        guard let api = TouchAPI.shared, let list = api.devices()?.takeRetainedValue() else { return false }
        retainedList = list
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index), !active.contains(device) else { continue }
            var width: Int32 = 0, height: Int32 = 0
            // Reject small or narrow input surfaces such as mice and Touch Bars.
            guard api.dimensions(device, &width, &height) == 0,
                  width > 6500, height > 4000 else { continue }
            api.subscribe(device, readFrame)
            if !api.running(device) {
                guard api.start(device, 0) == 0 else {
                    api.unsubscribe(device, readFrame)
                    continue
                }
                started.insert(device)
            }
            active.append(device)
        }
        guard !active.isEmpty else { retainedList = nil; return false }
        let ticket = generation
        FrameRouter.shared.configure(devices: active) { [weak self] action in
            guard let self, self.generation == ticket else { return }
            self.onGesture?(action)
        }
        return true
    }

    func stop() {
        generation &+= 1
        guard !active.isEmpty, let api = TouchAPI.shared else { return }
        FrameRouter.shared.configure(devices: [], handler: nil)
        for device in active {
            api.unsubscribe(device, readFrame)
            if started.contains(device) { _ = api.stop(device) }
        }
        active.removeAll()
        started.removeAll()
        retainedList = nil
    }
}
