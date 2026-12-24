// swiftc Sources/PinchDetector.swift Tests/PinchTests.swift -o build/pinch-tests
import Foundation

@main
enum PinchTests {
    // Thumb near the bottom, three fingers on top. All samples are synthetic.
    private static let hand = [
        Contact(id: 42, x: 0.30, y: 0.25),
        Contact(id: 17, x: 0.42, y: 0.69),
        Contact(id: 76, x: 0.54, y: 0.77),
        Contact(id: 11, x: 0.68, y: 0.67)
    ]

    private static func scaled(_ factor: Float, dx: Float = 0, dy: Float = 0) -> [Contact] {
        hand.map {
            Contact(id: $0.id, x: 0.5 + ($0.x - 0.5) * factor + dx,
                    y: 0.52 + ($0.y - 0.52) * factor + dy)
        }
    }

    private struct Stream {
        var detector = PinchDetector()
        var time: TimeInterval = 0
        var events = [PinchAction]()

        mutating func send(_ contacts: [Contact], after delay: TimeInterval = 0.01) {
            time += delay
            if let action = detector.consume(contacts, at: time) { events.append(action) }
        }

        mutating func gesture(_ from: Float, _ to: Float, steps: Int = 25) {
            for step in 0...steps {
                send(scaled(from + (to - from) * Float(step) / Float(steps)))
            }
        }
    }

    static func main() {
        for count in 3...5 {
            for fingers in [Set([count]), Set([4, 5])] {
                var detector = PinchDetector(fingers: fingers)
                var actions = [PinchAction]()
                var partial = false
                for i in 0...30 {
                    let factor: Float = 1 - Float(i) * 0.014
                    var points = scaled(factor)
                    points.append(Contact(id: 87, x: 0.5 + 0.25 * factor, y: 0.52 + 0.06 * factor))
                    if let a = detector.consume(Array(points.prefix(count)), at: Double(i) * 0.015) { actions.append(a) }
                    if (0.15...0.95).contains(detector.progress) { partial = true }
                }
                precondition(actions == (fingers.contains(count) ? [.open] : []))
                precondition(partial == fingers.contains(count))
            }
        }
        normalGestures()
        unevenMovement()
        ignoredMotion()
        interruptedFrames()
        print("Pinch detector tests passed.")
    }

    private static func normalGestures() {
        var stream = Stream()
        for n in 1...3 { stream.send(Array(hand.prefix(n))) }
        stream.gesture(1, 0.54)
        precondition(stream.events == [.open])
        stream.send([])
        stream.gesture(0.54, 1) // A transient dropout must not rearm the detector.
        stream.gesture(1, 0.54)
        precondition(stream.events == [.open])
        for _ in 0..<16 { stream.send([]) }
        stream.gesture(0.54, 1)
        precondition(stream.events == [.open, .close])
        stream.send(hand, after: 0.8) // Some drivers pause between gestures.
        stream.gesture(1, 0.5, steps: 8)
        precondition(stream.events == [.open, .close, .open])

        var slow = Stream()
        for _ in 0..<250 { slow.send(hand) }
        slow.gesture(1, 0.6, steps: 80)
        precondition(slow.events == [.open])
    }

    private static func unevenMovement() {
        // Emulate both hands, an off-center thumb, and one nearly stationary finger.
        for mirror in [false, true] {
            for opening in [false, true] {
                var stream = Stream()
                for i in 0...32 {
                    let t = Float(opening ? i : 32 - i) / 32
                    let compact = scaled(0.46, dx: 0.022, dy: 0.035)
                    var frame = [Contact]()
                    for j in hand.indices {
                        let p = hand[j]
                        let q = j == 2 ? p : compact[j]
                        let jitter: Float = i.isMultiple(of: 2) ? 0.001 : -0.001
                        let x = p.x + (q.x - p.x) * t + jitter
                        let y = p.y + (q.y - p.y) * t - jitter
                        frame.append(Contact(id: p.id, x: mirror ? 1 - x : x, y: y))
                    }
                    frame.swapAt(0, i % 4)
                    if i == 4 || i == 11 { stream.send(Array(frame.prefix(3))) }
                    stream.send(frame, after: i.isMultiple(of: 4) ? 0.016 : 0.008)
                }
                precondition(stream.events == [opening ? .open : .close])
            }
        }
    }

    private static func ignoredMotion() {
        for count in [1, 2, 3, 5] {
            var stream = Stream()
            for i in 0...30 {
                var frame = scaled(1 - Float(i) / 60)
                frame.append(Contact(id: 8, x: 0.3, y: 0.5))
                stream.send(Array(frame.prefix(count)))
            }
            precondition(stream.events.isEmpty)
        }
        var stationary = Stream(), twoMoving = Stream(), swipe = Stream(), rotation = Stream()
        for i in 0...80 {
            let t = Float(i) / 80
            stationary.send(scaled(1 + 0.009 * sin(Float(i))))
            var frame = scaled(1 - 0.7 * t)
            frame[1] = hand[1]
            frame[2] = hand[2]
            twoMoving.send(frame)
            // Uneven swipe with some incidental convergence.
            swipe.send(scaled(1 - 0.27 * t, dx: 0.24 * t, dy: -0.14 * t))
            let angle = t * 0.9
            rotation.send(hand.map { p in
                let x = (p.x - 0.5) * 1.5, y = p.y - 0.5
                let u = x * cos(angle) - y * sin(angle)
                let v = x * sin(angle) + y * cos(angle)
                return Contact(id: p.id, x: 0.5 + u / 1.5, y: 0.5 + v)
            })
        }
        precondition(stationary.events.isEmpty && twoMoving.events.isEmpty)
        precondition(swipe.events.isEmpty && rotation.events.isEmpty)
    }

    private static func interruptedFrames() {
        for mode in 0...3 {
            var stream = Stream()
            stream.gesture(1, 0.89)
            var next = scaled(0.78)
            switch mode {
            case 0: stream.send(next, after: 0.2)
            case 1: next[0] = Contact(id: 999, x: next[0].x, y: next[0].y)
            case 2: next[0] = next[1]
            default: next[0] = Contact(id: next[0].id, x: .nan, y: .infinity)
            }
            for _ in 0..<10 { stream.send(next) }
            precondition(stream.events.isEmpty)
        }

        var spike = Stream()
        for _ in 0..<12 { spike.send(hand) }
        spike.send(scaled(0.5))
        for _ in 0..<12 { spike.send(hand) }
        precondition(spike.events.isEmpty)
        // Device clock restart discards the old reference frame.
        spike.time = 0
        spike.gesture(0.5, 1)
        precondition(spike.events == [.close])
    }
}
