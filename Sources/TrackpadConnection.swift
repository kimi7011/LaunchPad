import Foundation
import IOKit

// Observe the multitouch service itself, without opening HID devices or
// subscribing to unrelated keyboard/mouse input.
@MainActor
private final class TrackpadMonitor {
    private let port: IONotificationPortRef
    private var iterators: [io_iterator_t] = []
    private let changed: () -> Void

    init?(_ changed: @escaping () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        self.changed = changed
        guard let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else { return nil }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard let match = IOServiceMatching("AppleMultitouchDevice"),
                  IOServiceAddMatchingNotification(port, event, match, { context, iterator in
                      MainActor.assumeIsolated {
                          TrackpadMonitor.drain(iterator)
                          guard let context else { return }
                          Unmanaged<TrackpadMonitor>.fromOpaque(context).takeUnretainedValue().changed()
                      }
                  }, context, &iterator) == KERN_SUCCESS else { return nil }
            iterators.append(iterator)
            Self.drain(iterator) // Arm without reporting already-present devices.
        }
        // Delivery and teardown both run on the main thread.
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let device = IOIteratorNext(iterator), device != 0 { IOObjectRelease(device) }
    }

    deinit {
        for iterator in iterators { IOObjectRelease(iterator) }
        IONotificationPortDestroy(port)
    }
}

@MainActor
final class TrackpadConnection {
    typealias Observe = @MainActor (@escaping () -> Void) -> AnyObject?
    typealias Schedule = (TimeInterval, DispatchWorkItem) -> Void

    private let connect: () -> Bool
    private let disconnect: () -> Void
    private let onChange: (Bool) -> Void
    private let observe: Observe
    private let schedule: Schedule
    private var monitor: AnyObject?
    private var pending: DispatchWorkItem?
    private var running = false
    private var available = false

    init(connect: @escaping () -> Bool, disconnect: @escaping () -> Void,
         onChange: @escaping (Bool) -> Void,
         observe: @escaping Observe = { TrackpadMonitor($0) },
         schedule: @escaping Schedule = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }) {
        self.connect = connect
        self.disconnect = disconnect
        self.onChange = onChange
        self.observe = observe
        self.schedule = schedule
    }

    private func observeDevices() {
        running = true
        if monitor == nil { monitor = observe { [weak self] in self?.refresh() } }
    }

    func start() -> Bool {
        observeDevices()
        pending?.cancel()
        pending = nil
        probe(attempt: 0)
        return available
    }

    func resume() {
        observeDevices()
        refresh()
    }

    func stop() {
        guard running else { return }
        running = false
        pending?.cancel()
        pending = nil
        monitor = nil
        disconnect()
        if available { available = false; onChange(false) }
    }

    // A wireless pad can arrive while another pad is already connected.
    // Coalesce notifications and let the multitouch driver settle before probing.
    func refresh() {
        guard running else { return }
        retry(after: 0.8, attempt: 0, confirm: true)
    }

    private func probe(attempt: Int, confirm: Bool = false) {
        available = connect()
        // During a device change or wake, the built-in pad can report success
        // before the wireless pad is ready. Finish the short retry sequence.
        let delays: [TimeInterval] = [2, 4, 8]
        if attempt < delays.count && (!available || confirm) {
            retry(after: delays[attempt], attempt: attempt + 1, confirm: confirm)
        } else if !available || monitor == nil {
            // Slow fallback for missed events or unavailable notifications.
            retry(after: 60, attempt: available ? 0 : delays.count)
        }
    }

    private func retry(after delay: TimeInterval, attempt: Int, confirm: Bool = false) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.pending = nil
            let old = self.available
            self.probe(attempt: attempt, confirm: confirm)
            if old != self.available { self.onChange(self.available) }
        }
        pending = work
        schedule(delay, work)
    }
}
