import Foundation

struct Contact {
    let id: Int32
    let x: Float
    let y: Float
}

enum PinchAction { case open, close }

/// One detector per trackpad. Times must be in seconds on the device's clock.
/// Keep only a fixed-size reference frame, never the caller's contact array.
struct PinchDetector {
    private struct Frame {
        let ids: SIMD8<Int32>
        let x: SIMD8<Float>
        let y: SIMD8<Float>
        let centerX: Float
        let centerY: Float
        let radius: Float
        let time: TimeInterval

        let count: Int

        init?(_ touches: [Contact], at time: TimeInterval) {
            guard (3...5).contains(touches.count) else { return nil }
            count = touches.count
            var keys = SIMD8<Int32>.zero, u = SIMD8<Float>.zero, v = SIMD8<Float>.zero
            for (i, p) in touches.sorted(by: { $0.id < $1.id }).enumerated() {
                guard (0...1).contains(p.x), (0...1).contains(p.y), i == 0 || keys[i-1] != p.id else { return nil }
                keys[i] = p.id
                u[i] = p.x * 1.5
                v[i] = p.y
            }
            ids = keys
            x = u
            y = v
            centerX = x.sum() / Float(count)
            centerY = y.sum() / Float(count)
            for i in 0..<count {
                u[i] -= centerX
                v[i] -= centerY
            }
            radius = ((u * u + v * v).sum() / Float(count)).squareRoot()
            self.time = time
        }
    }

    private var origin: Frame?
    private var pending: PinchAction?
    private var latched = false
    private var lastContact = -TimeInterval.infinity
    private var lastSample = -TimeInterval.infinity

    private let fingers: Set<Int>
    private(set) var progress: Float = 0

    init(fingers: Set<Int> = [4]) { self.fingers = fingers }

    mutating func consume(_ touches: [Contact], at time: TimeInterval) -> PinchAction? {
        progress = 0
        guard time.isFinite else { return nil }
        if time < lastSample { self = PinchDetector(fingers: fingers) }
        guard time > lastSample else { return nil }

        // Short dropouts occur when a finger briefly loses contact. A sustained
        // release (or a pause in device callbacks) starts an independent gesture.
        let gap = time - lastContact
        if gap > 0.12 && (lastSample > lastContact || time - lastSample > 0.45) {
            latched = false
        }
        lastSample = time
        guard fingers.contains(touches.count), let frame = Frame(touches, at: time) else {
            pending = nil
            return nil
        }
        lastContact = time
        guard !latched else { return nil }

        guard let start = origin, gap <= 0.11, start.count == frame.count, start.ids == frame.ids,
              time - start.time <= 1, start.radius >= 0.045 else {
            origin = frame
            pending = nil
            return nil
        }

        let dx = frame.x - start.x, dy = frame.y - start.y
        let motion = dx * dx + dy * dy
        let meanMotion = motion.sum() / Float(frame.count)
        let change = frame.radius - start.radius
        let distance = abs(change)
        let threshold = max(0.032, max(frame.radius, start.radius) * 0.17)

        // RMS radius ignores translation. Requiring a large enough fraction of
        // total movement to be radial also rejects drifting swipes and rotations.
        guard distance >= threshold * 0.24, distance * distance >= meanMotion * 0.32 else {
            pending = nil
            if time - start.time > 0.18 && meanMotion < 0.012 * 0.012 { origin = frame }
            return nil
        }

        // Require at least three active fingers and allow one to remain still on larger hands.
        let direction: Float = change < 0 ? -1 : 1
        let u = (start.x - start.centerX) + (frame.x - frame.centerX)
        let v = (start.y - start.centerY) + (frame.y - frame.centerY)
        let radial = (u * dx + v * dy) * direction
        let minimum = max(0.012, distance * 0.22)
        var participants = 0
        for i in 0..<frame.count where motion[i] >= minimum * minimum && radial[i] > 0 {
            participants += 1
        }
        guard participants >= max(3, frame.count - 1) else { pending = nil; return nil }

        progress = -direction * min(1, distance / threshold)
        guard distance >= threshold * 0.65 else { pending = nil; return nil }

        // Confirm the direction in two frames. Then suppress reversals until lift.
        let action: PinchAction = change < 0 ? .open : .close
        guard pending == action, distance >= threshold, time - start.time >= 0.04 else {
            pending = action
            return nil
        }
        origin = nil
        pending = nil
        latched = true
        return action
    }
}
