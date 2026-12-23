import CoreGraphics
import CoreML
import CoreVideo
import Foundation

// MARK: - Turned pieces of a camera frame, as the models want them (DESIGN.md §28)

/// A square on the picture, turned so that what it shows stands upright. Pixels, y down
struct TurnedBox: Equatable, Sendable {
    var center: CGPoint
    var side: CGFloat
    /// Radians, clockwise
    var turn: CGFloat

    /// From the crop (0...1 both ways) to the picture
    func out(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let x = (u - 0.5) * side, y = (v - 0.5) * side
        return CGPoint(x: center.x + x * cos(turn) - y * sin(turn), y: center.y + x * sin(turn) + y * cos(turn))
    }
}

/// Finds the models. Not `Bundle.module`: that one also looks in the folder the app was built in, so a missing bundle goes
/// unnoticed on the developer's Mac, and anywhere else it crashes
enum PlayModels {
    private final class Here {}
    private static let bundle: Bundle? = {
        let name = "Islet_IsletPlay.bundle", code = Bundle(for: Here.self)
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL,
                      Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()]
        return places.lazy.compactMap { $0.flatMap { Bundle(url: $0.appendingPathComponent(name)) } }.first
    }()

    static func url(_ name: String, _ kind: String = "mlmodelc") -> URL? { bundle?.url(forResource: name, withExtension: kind) }
}

/// One of the models in `Resources`, with a buffer for the piece of the picture it reads. Use it from one queue
final class PieceModel {
    private let size: Int
    private let model: MLModel
    private let crop: CVPixelBuffer

    init?(_ name: String, size: Int) {
        guard let url = PlayModels.url(name) else { return nil }
        let how = MLModelConfiguration()
        how.computeUnits = .all
        guard let model = try? MLModel(contentsOf: url, configuration: how) else { return nil }
        self.model = model
        self.size = size
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        guard let b else { return nil }
        crop = b
    }

    func run(_ image: CVPixelBuffer, _ box: TurnedBox) -> MLFeatureProvider? {
        guard cut(image, box),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: crop)]) else { return nil }
        return try? model.prediction(from: input)
    }

    /// The piece that was read last: size × size, blue green red alpha
    func pixels<T>(_ use: (UnsafePointer<UInt8>, _ row: Int) -> T) -> T? {
        CVPixelBufferLockBaseAddress(crop, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(crop, .readOnly) }
        return CVPixelBufferGetBaseAddress(crop).map { use(UnsafePointer($0.assumingMemoryBound(to: UInt8.self)), CVPixelBufferGetBytesPerRow(crop)) }
    }

    /// The turned square. Beyond the picture's edge its last pixels go on
    private func cut(_ image: CVPixelBuffer, _ box: TurnedBox) -> Bool {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        CVPixelBufferLockBaseAddress(crop, [])
        defer {
            CVPixelBufferUnlockBaseAddress(crop, [])
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), n = size
        guard w > 2, h > 2, let to = CVPixelBufferGetBaseAddress(crop)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let row = CVPixelBufferGetBytesPerRow(crop)
        // Fixed point steps through the picture, 16 bits after the point
        let one = 65536.0, a = Double(box.side) / Double(n)
        let start = box.out(0.5 / CGFloat(n), 0.5 / CGFloat(n))
        let dx = Int(cos(Double(box.turn)) * a * one), dy = Int(sin(Double(box.turn)) * a * one)
        let x0 = Int((Double(start.x) - 0.5) * one), y0 = Int((Double(start.y) - 0.5) * one)
        let mx = (w - 2) << 16 | 0xFFFF, my = (h - 2) << 16 | 0xFFFF

        switch CVPixelBufferGetPixelFormatType(image) {
        case kCVPixelFormatType_32BGRA:
            guard let from = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return false }
            let pitch = CVPixelBufferGetBytesPerRow(image)
            for v in 0 ..< n {
                var x = x0 - v * dy, y = y0 + v * dx
                var p = to + v * row
                for _ in 0 ..< n {
                    let cx = min(max(x, 0), mx), cy = min(max(y, 0), my), fx = (cx & 0xFFFF) >> 8, fy = (cy & 0xFFFF) >> 8
                    let q = from + (cy >> 16) * pitch + (cx >> 16) * 4, r = q + pitch
                    for i in 0 ..< 3 {
                        let top = Int(q[i]) * (256 - fx) + Int(q[i + 4]) * fx, low = Int(r[i]) * (256 - fx) + Int(r[i + 4]) * fx
                        p[i] = UInt8((top * (256 - fy) + low * fy) >> 16)
                    }
                    p[3] = 255
                    p += 4
                    x += dx
                    y += dy
                }
            }
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self),
                  let chroma = CVPixelBufferGetBaseAddressOfPlane(image, 1)?.assumingMemoryBound(to: UInt8.self) else { return false }
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(image, 0), pitch2 = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
            for v in 0 ..< n {
                var x = x0 - v * dy, y = y0 + v * dx
                var p = to + v * row
                for _ in 0 ..< n {
                    let cx = min(max(x, 0), mx), cy = min(max(y, 0), my), fx = (cx & 0xFFFF) >> 8, fy = (cy & 0xFFFF) >> 8
                    let q = luma + (cy >> 16) * pitch + (cx >> 16), r = q + pitch
                    let top = Int(q[0]) * (256 - fx) + Int(q[1]) * fx, low = Int(r[0]) * (256 - fx) + Int(r[1]) * fx
                    let l = (top * (256 - fy) + low * fy) >> 16
                    let c = chroma + (cy >> 17) * pitch2 + (cx >> 17) * 2
                    let cb = Int(c[0]) - 128, cr = Int(c[1]) - 128
                    p[0] = UInt8(clamping: l + (464 * cb) >> 8)
                    p[1] = UInt8(clamping: l - (48 * cb + 120 * cr) >> 8)
                    p[2] = UInt8(clamping: l + (403 * cr) >> 8)
                    p[3] = 255
                    p += 4
                    x += dx
                    y += dy
                }
            }
        default: return false
        }
        return true
    }
}
