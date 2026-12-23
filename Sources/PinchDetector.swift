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
        let ids: SIMD4<Int32>
        let x: SIMD4<Float>
        let y: SIMD4<Float>
        let centerX: Float
        let centerY: Float
        let radius: Float
        let time: TimeInterval

        init?(_ touches: [Contact], at time: TimeInterval) {
            guard touches.count == 4 else { return nil }
            for p in touches where !(0...1).contains(p.x) || !(0...1).contains(p.y) { return nil }

            // Contact order can change between callbacks. Sort four values in place.
            var a = touches[0], b = touches[1], c = touches[2], d = touches[3]
            if a.id > b.id { swap(&a, &b) }
            if c.id > d.id { swap(&c, &d) }
            if a.id > c.id { swap(&a, &c) }
            if b.id > d.id { swap(&b, &d) }
            if b.id > c.id { swap(&b, &c) }
            guard a.id < b.id, b.id < c.id, c.id < d.id else { return nil }
            ids = SIMD4(a.id, b.id, c.id, d.id)
            // Account for the wider physical surface of a typical Mac trackpad.
            x = SIMD4(a.x, b.x, c.x, d.x) * 1.5
            y = SIMD4(a.y, b.y, c.y, d.y)
            centerX = x.sum() * 0.25
            centerY = y.sum() * 0.25
            let u = x - centerX, v = y - centerY
            radius = ((u * u + v * v).sum() * 0.25).squareRoot()
            self.time = time
        }
    }

    private var origin: Frame?
    private var pending: PinchAction?
    private var latched = false
    private var lastFour = -TimeInterval.infinity
    private var lastSample = -TimeInterval.infinity

    init() {}

    mutating func consume(_ touches: [Contact], at time: TimeInterval) -> PinchAction? {
        guard time.isFinite else { return nil }
        if time < lastSample { self = PinchDetector() }
        guard time > lastSample else { return nil }

        // Short dropouts occur when a finger briefly loses contact. A sustained
        // release (or a pause in device callbacks) starts an independent gesture.
        let gap = time - lastFour
        if gap > 0.12 && (lastSample > lastFour || time - lastSample > 0.45) {
            latched = false
        }
        lastSample = time
        guard let frame = Frame(touches, at: time) else {
            pending = nil
            return nil
        }
        lastFour = time
        guard !latched else { return nil }

        guard let start = origin, gap <= 0.11, start.ids == frame.ids,
              time - start.time <= 1, start.radius >= 0.045 else {
            origin = frame
            pending = nil
            return nil
        }

        let dx = frame.x - start.x, dy = frame.y - start.y
        let motion = dx * dx + dy * dy
        let meanMotion = motion.sum() * 0.25
        let change = frame.radius - start.radius
        let distance = abs(change)
        let threshold = max(0.032, max(frame.radius, start.radius) * 0.17)

        // RMS radius ignores translation. Requiring a large enough fraction of
        // total movement to be radial also rejects drifting swipes and rotations.
        guard distance >= threshold * 0.65, distance * distance >= meanMotion * 0.32 else {
            pending = nil
            if time - start.time > 0.18 && meanMotion < 0.012 * 0.012 { origin = frame }
            return nil
        }

        // Three active fingers allow an almost stationary middle finger, while
        // excluding a two-finger zoom with two unrelated fingers resting nearby.
        let direction: Float = change < 0 ? -1 : 1
        let u = (start.x - start.centerX) + (frame.x - frame.centerX)
        let v = (start.y - start.centerY) + (frame.y - frame.centerY)
        let radial = (u * dx + v * dy) * direction
        let minimum = max(0.012, distance * 0.22)
        var participants = 0
        for i in 0..<4 where motion[i] >= minimum * minimum && radial[i] > 0 {
            participants += 1
        }
        guard participants >= 3 else { pending = nil; return nil }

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
