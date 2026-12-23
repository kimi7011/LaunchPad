import Foundation

@main
struct FrameTests {
    static func main() {
        var data = Data(count: 96 * 5)
        var detector = PinchDetector()
        var actions: [PinchAction] = []
        for step in 0..<12 {
            data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                let p = buffer.baseAddress!
                let spread = Float(0.26) - Float(step) * 0.012
                for i in 0..<5 {
                    let record = p.advanced(by: i * 96)
                    record.storeBytes(of: Int32(i + 1), toByteOffset: 16, as: Int32.self)
                    record.storeBytes(of: Int32(i == 4 ? 6 : 4), toByteOffset: 20, as: Int32.self)
                    record.storeBytes(of: 0.5 + (i % 2 == 0 ? spread : -spread), toByteOffset: 32, as: Float.self)
                    record.storeBytes(of: 0.5 + (i < 2 ? spread : -spread), toByteOffset: 36, as: Float.self)
                }
                let frame = FrameReader.contacts(p, count: 5)
                precondition(frame.map(\.id) == [1, 2, 3, 4])
                if let gesture = detector.consume(frame, at: Double(step) * 0.015) { actions.append(gesture) }
                p.storeBytes(of: Float.nan, toByteOffset: 32, as: Float.self)
                precondition(FrameReader.contacts(p, count: 4).isEmpty)
                precondition(FrameReader.contacts(p, count: 99).isEmpty)
            }
        }
        precondition(actions == [.open])
        precondition(FrameReader.contacts(nil, count: 4).isEmpty)
        print("Frame tests passed.")
    }
}
