import Foundation

@main @MainActor
struct TrackpadConnectionTests {
    private final class Monitor {
        let changed: () -> Void
        init(_ changed: @escaping () -> Void) { self.changed = changed }
    }

    static func main() {
        var scans = 0, stops = 0
        var devices = 0, detected = 0
        var status: [Bool] = []
        var canObserve = true
        weak var monitor: Monitor?
        var pending: (delay: TimeInterval, item: DispatchWorkItem)?
        let connection = TrackpadConnection(
            connect: { scans += 1; detected = devices; return devices > 0 },
            disconnect: { stops += 1 },
            onChange: { status.append($0) },
            observe: { changed in
                guard canObserve else { return nil }
                precondition(monitor == nil)
                let token = Monitor(changed)
                monitor = token
                return token
            },
            schedule: { delay, item in
                precondition(pending == nil || pending!.item.isCancelled)
                pending = (delay, item)
            })
        func advance(_ delay: TimeInterval) {
            let task = pending!
            precondition(task.delay == delay && !task.item.isCancelled)
            pending = nil
            let before = scans
            task.item.perform()
            precondition(scans == before + 1)
        }

        // Cold login with no device, then a late Bluetooth connection.
        connection.refresh()
        precondition(pending == nil && monitor == nil && scans == 0)
        precondition(!connection.start())
        for delay in [2.0, 4, 8, 60, 60] { advance(delay) }
        precondition(status.isEmpty && scans == 6)
        devices = 1
        let notify = monitor!.changed
        notify()
        notify()
        for delay in [0.8, 2, 4, 8] { advance(delay) }
        precondition(status == [true] && pending == nil)

        // A screen change and a working built-in pad must not hide a second
        // device that takes several seconds to appear.
        notify()
        connection.refresh()
        advance(0.8)
        advance(2)
        advance(4)
        precondition(detected == 1)
        devices = 2
        advance(8)
        precondition(detected == 2 && pending == nil)
        devices = 1
        notify()
        for delay in [0.8, 2, 4, 8] { advance(delay) }
        precondition(status == [true] && pending == nil && detected == 1)

        devices = 0
        notify()
        advance(0.8)
        precondition(status == [true, false])
        advance(2)
        let stale = pending!.item
        devices = 1
        precondition(connection.start()) // User pressed Retry.
        let manualScans = scans
        precondition(stale.isCancelled)
        stale.perform()
        precondition(scans == manualScans)

        // Sleep, disabling gestures or quitting cancels both kinds of work.
        notify()
        connection.stop()
        precondition(monitor == nil && pending!.item.isCancelled && stops == 1)
        notify()
        connection.refresh()
        precondition(pending!.item.isCancelled && scans == manualScans)
        connection.resume()
        precondition(monitor != nil && scans == manualScans)
        for delay in [0.8, 2, 4, 8] { advance(delay) }
        precondition(status.last == true && pending == nil)
        devices = 0
        monitor!.changed()
        advance(0.8)
        connection.stop()
        connection.stop()
        precondition(monitor == nil && pending!.item.isCancelled && stops == 2)

        // A missed arrival notification is recovered by the slow fallback.
        precondition(!connection.start())
        for delay in [2.0, 4, 8] { advance(delay) }
        devices = 1
        advance(60)
        precondition(status.last == true && pending == nil)
        connection.stop()

        // Even if IOKit registration fails, keep looking without a tight loop.
        devices = 0
        canObserve = false
        precondition(!connection.start())
        for delay in [2.0, 4, 8] { advance(delay) }
        devices = 1
        advance(60)
        precondition(status.last == true)
        advance(60)
        connection.stop()
        precondition(pending!.item.isCancelled)
        print("Trackpad late connection, hot plug, backoff, fallback and cancellation passed.")
    }
}
