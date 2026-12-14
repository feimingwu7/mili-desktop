import AppKit
import ImageIO

enum WaterCatMetrics {
    static let panelSize = CGSize(width: 200, height: 152)
    static let ledgeClearance: CGFloat = 116
    static let feet: CGFloat = 11
}

enum WaterPose {
    case idle, stroll, ready, leap, landing, peek, cling, edgeCrawl, nuzzle, follow, sit, sleep
    case glance, play, stretch, groom, roll, tailFlick, knead, scratch, yawn, bat, loaf
    case sniff, greet, startled, consider, turn, zoom, nestKnead, nestTurn
}

enum WaterVoice: String {
    case meow = "miao"
    case trill = "mrrp"
    case startled = "0.0"
    case curious = "0.o"
}

struct WaterSprite {
    let image: CGImage
    private let opacity: [UInt8]
    private static let samples = 80

    init(_ image: CGImage) {
        self.image = image
        let side = Self.samples
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { buffer in
            if let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            }
        }
        opacity = Swift.stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    func hit(_ point: CGPoint) -> Bool {
        guard (0..<1).contains(point.x), (0..<1).contains(point.y) else { return false }
        let side = Self.samples
        let x = Int(point.x * CGFloat(side))
        let y = side - 1 - Int(point.y * CGFloat(side))
        return opacity[y * side + x] >= 50
    }
}

/// Premultiplied sprite rasters are sampled once at startup. The display loop only
/// draws finished frames, instead of cutting and shearing individual legs at 60 Hz.
private enum RunRenderer {
    private static let width = 360
    private static let height = 224
    static let frameCount = 32

    private struct Raster {
        let pixels: [UInt8]
        let art: CGRect

        init(_ image: CGImage) {
            let w = RunRenderer.width
            let h = RunRenderer.height
            let size = CGSize(width: image.width, height: image.height)
            let fit = min(322 / size.width, 193 / size.height)
            let placement = CGRect(x: (CGFloat(w) - size.width * fit) / 2, y: 13,
                                   width: size.width * fit, height: size.height * fit)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            bytes.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: placement)
            }
            pixels = bytes
            art = placement
        }

        func read(_ x: Float, _ y: Float) -> SIMD4<Float> {
            guard x >= 0, y >= 0, x < Float(RunRenderer.width - 1), y < Float(RunRenderer.height - 1) else {
                return .zero
            }
            let left = Int(x), top = Int(y)
            let fx = x - Float(left), fy = y - Float(top)
            let index = (top * RunRenderer.width + left) * 4
            let below = index + RunRenderer.width * 4
            func pixel(_ p: Int) -> SIMD4<Float> {
                SIMD4<Float>(Float(pixels[p]), Float(pixels[p + 1]), Float(pixels[p + 2]), Float(pixels[p + 3]))
            }
            return ((1 - fx) * pixel(index) + fx * pixel(index + 4)) * (1 - fy)
                 + ((1 - fx) * pixel(below) + fx * pixel(below + 4)) * fy
        }
    }

    // Normalized landmarks follow tail tip/root, back and shoulder, eyes and nose,
    // followed by two forepaws and two hind paws. Artwork is ordered gather, push,
    // fully extended, and landing. Keeping these aligned preserves a single outline.
    private static let joints: [[SIMD2<Float>]] = [
        [[0.105, 0.104], [0.261, 0.311], [0.421, 0.394], [0.687, 0.501], [0.854, 0.499], [0.905, 0.555],
         [0.626, 0.923], [0.762, 0.904], [0.411, 0.940], [0.500, 0.939]],
        [[0.092, 0.526], [0.282, 0.523], [0.420, 0.449], [0.711, 0.456], [0.869, 0.282], [0.929, 0.309],
         [0.763, 0.730], [0.829, 0.676], [0.217, 0.943], [0.366, 0.924]],
        [[0.100, 0.288], [0.302, 0.390], [0.425, 0.515], [0.702, 0.562], [0.845, 0.317], [0.892, 0.386],
         [0.911, 0.786], [0.968, 0.709], [0.087, 0.900], [0.147, 0.838]],
        [[0.106, 0.101], [0.270, 0.320], [0.435, 0.429], [0.698, 0.617], [0.872, 0.517], [0.918, 0.576],
         [0.565, 0.943], [0.838, 0.936], [0.119, 0.802], [0.278, 0.866]]
    ]

    private struct JointFlow {
        private static let spacing = 6
        private static let columns = (RunRenderer.width - 1) / spacing + 2
        private static let rows = (RunRenderer.height - 1) / spacing + 2
        private let nodes: [SIMD4<Float>]

        init(a: Raster, b: Raster, aJoints: [SIMD2<Float>], bJoints: [SIMD2<Float>], t: Float) {
            func map(_ point: SIMD2<Float>, from raster: Raster) -> SIMD2<Float> {
                SIMD2(Float(raster.art.minX) + point.x * Float(raster.art.width),
                      Float(RunRenderer.height) - Float(raster.art.maxY) + point.y * Float(raster.art.height))
            }
            let points = zip(aJoints, bJoints).map { left, right in
                let pa = map(left, from: a)
                let pb = map(right, from: b)
                let mid = pa + (pb - pa) * t
                let da = pa - mid, db = pb - mid
                return (mid, SIMD4(da.x, da.y, db.x, db.y))
            }
            var offsets = [SIMD4<Float>]()
            offsets.reserveCapacity(Self.columns * Self.rows)
            for row in 0..<Self.rows {
                for col in 0..<Self.columns {
                    let pos = SIMD2<Float>(Float(col * Self.spacing), Float(row * Self.spacing))
                    var offset = SIMD4<Float>.zero
                    var total: Float = 0
                    for (joint, movement) in points {
                        let delta = pos - joint
                        let distance = delta.x * delta.x + delta.y * delta.y
                        let weight = 1 / (distance + 46) / (distance + 46)
                        total += weight
                        offset += weight * movement
                    }
                    offsets.append(offset / total)
                }
            }
            nodes = offsets
        }

        func delta(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let col = x / Self.spacing, row = y / Self.spacing
            let fx = Float(x % Self.spacing) / Float(Self.spacing)
            let fy = Float(y % Self.spacing) / Float(Self.spacing)
            let current = row * Self.columns + col
            let below = current + Self.columns
            return (nodes[current] * (1 - fx) + nodes[current + 1] * fx) * (1 - fy)
                 + (nodes[below] * (1 - fx) + nodes[below + 1] * fx) * fy
        }
    }

    private static func blendOutline(_ a: SIMD4<Float>, _ b: SIMD4<Float>, time t: Float) -> SIMD4<Float> {
        let mix: Float
        // Shallow-opacity flecks from a departing paw fade before the next paw
        // arrives. Within the common painted silhouette textures crossfade normally.
        if a.w > b.w + 82 {
            mix = max(t, blendCurve(t / 0.70))
        } else if b.w > a.w + 82 {
            mix = min(t, blendCurve((t - 0.30) / 0.70))
        } else {
            mix = t
        }
        return a + (b - a) * mix
    }

    private static func blendCurve(_ t: Float) -> Float {
        let v = min(1, max(0, t))
        return v * v * (3 - 2 * v)
    }

    static func build(base: [CGImage], illustrated: [CGImage]) -> [WaterSprite] {
        let fallback = base.map(Raster.init)
        let extra = illustrated.map(Raster.init)
        let w = width, h = height
        let color = CGColorSpaceCreateDeviceRGB()
        let columns = (0..<w).map { col -> (x: Float, xHead: Float, xTail: Float, diagonal: Float) in
            let x = Float(col) / Float(w)
            let xHead = blendCurve((x - 0.56) * 5.2)
            let xTail = 1 - blendCurve((x - 0.12) * 5.5)
            let diagonal: Float = if x < 0.305 || (0.522..<0.705).contains(x) { 1 } else { -1 }
            return (x, xHead, xTail, diagonal)
        }
        let rows = (0..<h).map { row -> (y: Float, ankle: Float, trunk: Float) in
            let y = 1 - Float(row) / Float(h)
            let ankle = 1 - blendCurve((y - 0.065) * 4.25)
            return (y, ankle, blendCurve((y - 0.30) * 3.5))
        }

        return (0..<frameCount).compactMap { frame in
            let t = Float(frame) / Float(frameCount)
            let angle = 2 * Float.pi * t
            let forward = sin(angle)
            let contact = sin(angle * 2 + 0.42)
            let gather = cos(angle * 2 - 0.30)
            let tipEase = sin(angle * 2 - 1.0)
            let cheek = sin(angle * 2 - 0.85)
            let headHeight = 3.7 * cheek
            let tailHeight = 10.9 * sin(angle * 2 - 1.42) + 3.3 * forward
            let tailSlide = 5.8 * sin(angle * 2 - 1.72)
            let breath = 5.5 * contact
            let foreA = max(0, cos(angle + 0.22)) * 8.4
            let foreB = max(0, cos(angle - .pi + 0.22)) * 8.4
            let basePhase = t * Float(fallback.count)
            let baseI = Int(basePhase) % fallback.count
            let baseBlend = blendCurve(basePhase - floor(basePhase))
            let baseA = fallback[baseI], baseB = fallback[(baseI + 1) % fallback.count]
            let extraPhase = t * Float(extra.count)
            let extraBlend = blendCurve(extraPhase - floor(extraPhase))
            let extraIndex = extra.isEmpty ? 0 : Int(extraPhase) % extra.count
            let partner = extra.isEmpty ? 0 : (extraIndex + 1) % extra.count
            let extraA = extra.isEmpty ? nil : extra[extraIndex]
            let extraB = extra.isEmpty ? nil : extra[partner]
            let flow: JointFlow? = if let extraA, let extraB {
                JointFlow(a: extraA, b: extraB, aJoints: joints[extraIndex], bJoints: joints[partner], t: extraBlend)
            } else { nil }
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            for (row, height) in rows.enumerated() {
                for (col, point) in columns.enumerated() {
                    let y = height.y
                    let ankle = height.ankle
                    let tail = point.xTail * height.trunk
                    let head = point.xHead * height.trunk
                    let body = (1 - ankle) * (1 - tail * 0.9) * (1 - head * 0.75)
                    let stride = point.diagonal * forward * ankle * (11 + 3.5 * abs(forward))
                    let lift = ankle * ankle * (point.diagonal > 0 ? foreA : foreB)
                    let bodySlide = (point.x - 0.49) * breath * 3.4 * body
                    let dx = stride + bodySlide + tailSlide * tail + head * (2.7 * cheek + 2.2 * forward)
                    let dy = lift + body * (gather * (1.4 + 5.8 * y) - 2.2 * point.x)
                        + head * headHeight + tail * tailHeight 
                    let result: SIMD4<Float>
                    if let extraA, let extraB, let flow {
                        let offsets = flow.delta(col, row)
                        let x = Float(col) - dx * 0.23
                        let y = Float(row) + (dy - tipEase * head * 1.7) * 0.26
                        let drawnA = extraA.read(x + offsets.x, y + offsets.y)
                        let drawnB = extraB.read(x + offsets.z, y + offsets.w)
                        result = blendOutline(drawnA, drawnB, time: extraBlend)
                    } else {
                        let x = Float(col) - dx
                        let y = Float(row) + dy
                        result = blendOutline(baseA.read(x, y), baseB.read(x, y), time: baseBlend)
                    }
                    let p = (row * w + col) * 4
                    bytes[p] = UInt8(clamping: Int(result.x + 0.5))
                    bytes[p + 1] = UInt8(clamping: Int(result.y + 0.5))
                    bytes[p + 2] = UInt8(clamping: Int(result.z + 0.5))
                    bytes[p + 3] = UInt8(clamping: Int(result.w + 0.5))
                }
            }
            guard let data = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                       bytesPerRow: w * 4, space: color,
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                       provider: data, decode: nil, shouldInterpolate: true,
                                       intent: .defaultIntent) else { return nil }
            return WaterSprite(image)
        }
    }
}

/// Two fixed, softly blended regions near the left-hand edge alternately reach
/// and grip. The face stays registered to the original watercolor drawing.
private enum EdgeRenderer {
    static func build(_ image: CGImage) -> [WaterSprite] {
        let height = 236
        let width = max(2, Int((CGFloat(height) * CGFloat(image.width) / CGFloat(image.height)).rounded()))
        let space = CGColorSpaceCreateDeviceRGB()
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        var source = [UInt8](repeating: 0, count: width * height * 4)
        let ready = source.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space, bitmapInfo: format.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ready else { return [] }

        func smooth(_ value: Float) -> Float {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        func sample(_ x: Float, _ y: Float) -> SIMD4<Float> {
            guard x >= 0, y >= 0, x < Float(width - 1), y < Float(height - 1) else { return .zero }
            let left = Int(x), row = Int(y)
            let horizontal = x - Float(left), vertical = y - Float(row)
            func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
                let offset = (y * width + x) * 4
                return SIMD4(Float(source[offset]), Float(source[offset + 1]),
                             Float(source[offset + 2]), Float(source[offset + 3]))
            }
            let top = pixel(left, row) * (1 - horizontal) + pixel(left + 1, row) * horizontal
            let bottom = pixel(left, row + 1) * (1 - horizontal) + pixel(left + 1, row + 1) * horizontal
            return top * (1 - vertical) + bottom * vertical
        }

        let gripWeights = (0..<width).map { column -> Float in
            let x = Float(column) / Float(width)
            return 1 - smooth((x - 0.055) / 0.23)
        }
        let pawWeights = (0..<height).map { row -> (Float, Float) in
            let y = Float(row) / Float(height)
            return (1 - smooth(abs(y - 0.46) / 0.19), 1 - smooth(abs(y - 0.75) / 0.20))
        }

        let frameCount = 20
        return (0..<frameCount).compactMap { frame in
            let phase = Float(frame) / Float(frameCount) * 2 * .pi
            let reach = sin(phase)
            let pull = sin(phase + 0.72)
            var pixels = [UInt8](repeating: 0, count: source.count)
            for (y, paws) in pawWeights.enumerated() {
                let pawMotion = paws.0 - paws.1
                for (x, grip) in gripWeights.enumerated() {
                    let lift = reach * grip * pawMotion * 13
                    let shift = pull * grip * pawMotion * 2.5
                    let trunk = (1 - grip) * sin(phase * 2 + 0.6) * 1.35
                    let rgba = sample(Float(x) - shift, Float(y) + lift + trunk)
                    let offset = (y * width + x) * 4
                    pixels[offset] = UInt8(clamping: Int(rgba.x + 0.5))
                    pixels[offset + 1] = UInt8(clamping: Int(rgba.y + 0.5))
                    pixels[offset + 2] = UInt8(clamping: Int(rgba.z + 0.5))
                    pixels[offset + 3] = UInt8(clamping: Int(rgba.w + 0.5))
                }
            }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let illustration = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                             bytesPerRow: width * 4, space: space, bitmapInfo: format,
                                             provider: provider, decode: nil, shouldInterpolate: true,
                                             intent: .defaultIntent) else { return nil }
            return WaterSprite(illustration)
        }
    }
}

struct WatercolorArt {
    let standing: WaterSprite
    let gait: [WaterSprite]
    let runningFrames: [WaterSprite]
    let peeking: WaterSprite
    let sleeping: WaterSprite
    let nest: WaterSprite
    let clinging: WaterSprite
    let edgeSteps: [WaterSprite]
    let actions: [WaterPose: WaterSprite]
    let tail: CGImage?
    let torso: CGImage?
    let eyelids: [LidPatch]

    struct LidPatch {
        let image: CGImage
        let rect: CGRect
    }

    private struct LidRecord: Decodable {
        let name: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    init?(directory: URL) {
        func load(_ name: String) -> CGImage? {
            let url = directory.appendingPathComponent(name).appendingPathExtension("png")
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
        }
        guard let standing = load("Standing"), let peeking = load("Peeking"),
              let sleeping = load("Sleeping"), let nest = load("Nest"), let clinging = load("Clinging"),
              let trotting = load("Trotting"), let alternate = load("TrottingAlt") else { return nil }
        self.standing = WaterSprite(standing)
        self.peeking = WaterSprite(peeking)
        self.sleeping = WaterSprite(sleeping)
        self.nest = WaterSprite(nest)
        self.clinging = WaterSprite(clinging)
        edgeSteps = EdgeRenderer.build(clinging)
        gait = [WaterSprite(trotting), WaterSprite(alternate)]
        let illustrated = ["RunGather", "RunPush", "RunStretch", "RunLand"].compactMap { load($0) }
        runningFrames = RunRenderer.build(base: [trotting, alternate], illustrated: illustrated.count == 4 ? illustrated : [])
        let artNames: [(WaterPose, String)] = [
            (.stretch, "Stretch"), (.groom, "Groom"), (.roll, "Roll"),
            (.scratch, "Scratch"), (.knead, "Knead"), (.yawn, "Yawn")
        ]
        var poses: [WaterPose: WaterSprite] = [:]
        for (pose, name) in artNames {
            guard let image = load(name) else { return nil }
            poses[pose] = WaterSprite(image)
        }
        actions = poses
        let edge = Int(CGFloat(standing.width) * 0.29)
        tail = standing.cropping(to: CGRect(x: 0, y: 0, width: edge + 4, height: standing.height))
        torso = standing.cropping(to: CGRect(x: edge, y: 0, width: standing.width - edge, height: standing.height))
        let info = directory.appendingPathComponent("Eyelids.json")
        let lidRecords = (try? Data(contentsOf: info)).flatMap { try? JSONDecoder().decode([LidRecord].self, from: $0) } ?? []
        eyelids = lidRecords.compactMap { record in
            guard let image = load(record.name) else { return nil }
            return LidPatch(image: image, rect: CGRect(x: record.x, y: record.y, width: record.width, height: record.height))
        }
    }
}

final class WaterCatPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class WaterCatView: NSView {
    private let art: WatercolorArt
    private var state = Snapshot()
    private var outgoing: Snapshot?
    private var previousClock: TimeInterval?
    private var transitionAge: TimeInterval = 0
    private var transitionDuration: TimeInterval = 0.14
    weak var cat: WatercolorCat?

    private struct Snapshot {
        var pose: WaterPose = .idle
        var age: TimeInterval = 0
        var right = true
        var pace: CGFloat = 0
        var blink: CGFloat = 0
        var voice: WaterVoice?
        var toss: CGFloat = 0
        var nestFrame: CGRect?
        var cadence: Double = 0

        var gait: Bool { pose == .stroll || pose == .follow || pose == .zoom }
        var isRunning: Bool { gait && pace > 0.055 }
        var phase: CGFloat { CGFloat(cadence) * 2 * .pi }
        var atWall: Bool { pose == .cling || pose == .edgeCrawl }
        var mirrored: Bool { atWall ? right : pose != .peek && !right }
    }

    init(art: WatercolorArt) {
        self.art = art
        super.init(frame: CGRect(origin: .zero, size: WaterCatMetrics.panelSize))
    }

    required init?(coder: NSCoder) { nil }

    func show(_ pose: WaterPose, age: TimeInterval, facingRight: Bool, pace: CGFloat, blink: CGFloat,
              voice: WaterVoice? = nil, toss: CGFloat = 0, nestFrame: CGRect? = nil,
              motionTime: TimeInterval? = nil) {
        let old = state
        let changed = old.pose != pose || old.right != facingRight
        let elapsed: TimeInterval
        if let motionTime, let last = previousClock, motionTime >= last {
            elapsed = min(0.07, motionTime - last)
        } else if old.pose == pose && age >= old.age {
            elapsed = min(0.07, age - old.age)
        } else {
            elapsed = 1 / 60
        }
        previousClock = motionTime
        let desiredPace = max(0, min(1, pace))
        let adjustedPace = old.pace + (desiredPace - old.pace) * min(1, CGFloat(elapsed) * 12)
        let inGait = pose == .stroll || pose == .follow || pose == .zoom
        let running = inGait && adjustedPace > 0.055
        var cadence = old.cadence
        if running {
            let steps = (pose == .zoom ? 2.0 : 1.6) + Double(adjustedPace) * 1.2
            cadence += elapsed * steps
        } else if pose == .edgeCrawl {
            cadence += elapsed * (0.80 + Double(adjustedPace) * 1.55)
        }
        let directionChanged = old.right != facingRight
        if changed || old.isRunning != running {
            // Transitions between two running modes continue on the same gait phase.
            if !(old.isRunning && running && !directionChanged) {
                outgoing = old
                transitionAge = 0
                if directionChanged {
                    transitionDuration = 0.175
                } else {
                    switch pose {
                    case .startled: transitionDuration = 0.10
                    case .leap, .landing: transitionDuration = 0.15
                    case .sleep, .nestTurn, .nestKnead: transitionDuration = 0.23
                    default: transitionDuration = 0.18
                    }
                }
            }
        } else {
            transitionAge += elapsed
            if transitionAge >= transitionDuration { outgoing = nil }
        }

        state = Snapshot(pose: pose, age: age, right: facingRight, pace: adjustedPace, blink: blink,
                         voice: voice, toss: toss, nestFrame: nestFrame, cadence: cadence)
        needsDisplay = true
    }

    private func transitionProgress() -> CGFloat {
        let x = min(1, CGFloat(transitionAge / transitionDuration))
        return x * x * (3 - 2 * x)
    }

    private func runningFrame(for state: Snapshot) -> WaterSprite? {
        guard state.isRunning && !art.runningFrames.isEmpty else { return nil }
        let fraction = state.cadence.truncatingRemainder(dividingBy: 1)
        let index = Int(fraction * Double(art.runningFrames.count)) % art.runningFrames.count
        return art.runningFrames[index]
    }

    private func sprite(for state: Snapshot) -> WaterSprite {
        if let running = runningFrame(for: state) { return running }
        switch state.pose {
        case .peek: return art.peeking
        case .cling: return art.clinging
        case .edgeCrawl:
            guard !art.edgeSteps.isEmpty else { return art.clinging }
            let fraction = state.cadence.truncatingRemainder(dividingBy: 1)
            return art.edgeSteps[Int(fraction * Double(art.edgeSteps.count)) % art.edgeSteps.count]
        case .sleep: return art.sleeping
        case .nestTurn: return art.standing
        case .nestKnead: return art.actions[.knead] ?? art.standing
        case .leap, .play, .bat, .startled:
            let index = Int(state.age * 10) % art.gait.count
            return art.gait[index]
        default: return art.actions[state.pose] ?? art.standing
        }
    }

    private func frame(for sprite: WaterSprite, state s: Snapshot, turnWidth: CGFloat = 1) -> CGRect {
        let size = CGSize(width: sprite.image.width, height: sprite.image.height)
        let width: CGFloat
        if s.nestFrame != nil { width = 119 }
        else if s.atWall { width = 126 }
        else if s.pose == .peek { width = 142 }
        else if s.pose == .sleep || s.pose == .loaf { width = 137 }
        else if s.isRunning { width = 164.5 } // The sampled running canvas includes a margin.
        else { width = 150 }
        let fit = min(width / size.width, (s.isRunning ? 117 : 112) / size.height)
        let a = CGFloat(s.age)
        let direction: CGFloat = s.right ? 1 : -1
        let breath = sin(a * 2.4) * 0.009
        var hop: CGFloat = 0
        var lean: CGFloat = 0
        var stretch = 1 + breath
        var squashX: CGFloat = turnWidth
        switch s.pose {
        case .stroll, .follow, .zoom:
            if s.isRunning {
                hop = -5.7 + (1 - cos(s.phase * 2)) * (0.7 + s.pace * 0.75)
                stretch = 1 + sin(s.phase * 2) * s.pace * 0.013
            }
        case .nuzzle:
            let press = max(0, sin(a * 4.6))
            lean = direction * press * 13
            stretch = 1 - press * 0.05
        case .glance:
            let lift = glanceLift(at: a)
            hop = lift * 2
            lean = direction * lift * 5
            stretch += lift * 0.045
        case .peek: hop = -max(0, 1 - a / 0.32) * 9
        case .cling: lean = direction * max(0, 1 - a / 0.48) * 12
        case .edgeCrawl:
            lean = direction * sin(s.phase * 2) * 0.85
            stretch = 1 + sin(s.phase * 2 + 0.5) * 0.017
        case .ready:
            stretch = 1 - 0.15 * min(1, a * 4.6)
            squashX *= 1 + 0.055 * min(1, a * 4.6)
        case .landing:
            let settle = exp(-a * 9) * cos(a * 13)
            stretch = 1 - 0.18 * settle
            squashX *= 1 + 0.06 * settle
        case .leap:
            stretch = 1.05 + 0.05 * sin(a * 5.3)
            squashX *= 1 + 0.035 * sin(a * 7)
        case .sleep: stretch = 1 + sin(a * 2) * 0.023
        case .stretch: stretch = 0.94 + max(0, sin(a * 1.7)) * 0.04
        case .groom: hop = max(0, sin(a * 7)) * 1.5
        case .knead, .nestKnead:
            lean = sin(a * 9) * 2.4
            stretch = 1 - max(0, sin(a * 9)) * 0.05
        case .scratch: hop = abs(sin(a * 13)) * 2.5
        case .play, .bat:
            hop = max(0, sin(a * 9)) * 7
            lean = direction * max(0, sin(a * 5)) * 8
        case .sit: hop = 1
        case .sniff:
            let inhale = max(0, sin(a * 8.3)) * exp(-a * 0.26)
            lean = direction * (3 + inhale * 5)
            stretch = 0.985 - inhale * 0.047
        case .greet:
            let rise = sin(min(1, a / 0.88) * .pi)
            hop = rise * 4.0
            stretch = 1 + rise * 0.09
            lean = direction * rise * 3.0
        case .startled:
            let spring = max(0, sin(min(1, a / 0.48) * .pi))
            hop = spring * 12
            stretch = 1 + spring * 0.14
            squashX *= 1 - spring * 0.07
        case .consider:
            let settle = min(1, a * 3)
            stretch = 1 - settle * 0.12 + sin(a * 7) * 0.025
            lean = direction * settle * 7.5
        case .turn:
            let pivot = max(0, sin(min(1, a / 0.58) * .pi))
            squashX *= 1 - pivot * 0.24
            hop = pivot * 4.0
            stretch = 1 + pivot * 0.06
        case .nestTurn:
            let circle = a * 5.4
            lean = sin(circle) * 6
            hop = (1 - cos(circle)) * 1.55
            squashX *= 0.89 + 0.11 * abs(cos(circle))
        case .idle, .roll, .tailFlick, .yawn, .loaf: break
        }
        let drawnWidth = size.width * fit * squashX
        return CGRect(x: bounds.midX - drawnWidth / 2 + lean, y: WaterCatMetrics.feet + hop,
                      width: drawnWidth, height: size.height * fit * stretch)
    }

    func hitsCat(_ point: CGPoint) -> Bool {
        if nestRimClip()?.contains(point) == true { return false }
        func hit(_ state: Snapshot) -> Bool {
            let active = sprite(for: state)
            let rect = frame(for: active, state: state)
            var sample = point
            if state.mirrored { sample.x = rect.midX * 2 - sample.x }
            let (angle, pivot) = rotation(for: state, in: rect)
            if angle != 0 {
                let unrotate = CGAffineTransform(translationX: pivot.x, y: pivot.y)
                    .rotated(by: -angle)
                    .translatedBy(x: -pivot.x, y: -pivot.y)
                sample = sample.applying(unrotate)
            }
            return active.hit(CGPoint(x: (sample.x - rect.minX) / rect.width,
                                      y: (sample.y - rect.minY) / rect.height))
        }
        if hit(state) { return true }
        if let outgoing, transitionProgress() < 0.65 { return hit(outgoing) }
        return false
    }

    private func nestRimClip() -> CGRect? {
        guard let nestFrame = state.nestFrame else { return nil }
        let catFrame = frame(for: sprite(for: state), state: state)
        let rimTop = min(nestFrame.minY + nestFrame.height * 0.35, catFrame.minY + 1.25)
        guard rimTop > catFrame.minY else { return nil }
        let contact = CGRect(x: nestFrame.minX, y: catFrame.minY, width: nestFrame.width,
                             height: rimTop - catFrame.minY)
        return contact.intersection(catFrame)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        let s = state
        if s.nestFrame == nil && s.pose != .peek && !s.atWall && s.pose != .leap && s.pose != .follow {
            let lightness = 0.13 - Double(s.pace) * 0.04
            context.setFillColor(CGColor(red: 0.22, green: 0.17, blue: 0.20, alpha: lightness))
            context.fillEllipse(in: CGRect(x: bounds.midX - 39, y: 7, width: 78, height: 7))
        }
        drawSprite(in: context)
        if let nestFrame = s.nestFrame, let rimClip = nestRimClip(), !rimClip.isEmpty {
            context.saveGState()
            context.clip(to: rimClip)
            context.draw(art.nest.image, in: nestFrame)
            context.restoreGState()
        }
        if s.pose == .sleep {
            let rise = CGFloat(s.age.truncatingRemainder(dividingBy: 2.4)) / 2.4
            let x = bounds.midX + (s.right ? 29 : -53) + (s.right ? 1 : -1) * rise * 10
            drawLabel("💤", at: CGPoint(x: x, y: 96 + rise * 18), size: 17 + rise * 2, alpha: 1 - rise * 0.68)
        } else if let voice = s.voice, s.age < 1.25 {
            let x = bounds.midX + (s.right ? 25 : -56)
            drawLabel(voice.rawValue, at: CGPoint(x: x, y: 111), size: 11, alpha: min(1, (1.25 - s.age) * 4))
        }
        if s.pose == .bat {
            let p = CGFloat(s.age.truncatingRemainder(dividingBy: 0.8)) / 0.8
            let center = bounds.midX + (s.right ? 1 : -1) * (62 + p * 18)
            context.setFillColor(CGColor(red: 0.72, green: 0.83, blue: 0.98, alpha: 1 - p * 0.7))
            context.fillEllipse(in: CGRect(x: center, y: 15 + sin(p * .pi) * 14, width: 5, height: 5))
        }
    }

    private func drawLabel(_ value: String, at origin: CGPoint, size: CGFloat, alpha: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.94, green: 0.89, blue: 0.97, alpha: alpha)
        ]
        let text = NSAttributedString(string: value, attributes: attributes)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 3
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        text.draw(at: origin)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSprite(in context: CGContext) {
        guard let outgoing else {
            draw(state, in: context, alpha: 1, turnWidth: 1)
            return
        }
        let progress = transitionProgress()
        let turning = state.mirrored != outgoing.mirrored
        let turnWidth: CGFloat = turning ? 1 - 0.31 * sin(progress * .pi) : 1
        if progress <= 0.01 {
            draw(outgoing, in: context, alpha: 1, turnWidth: 1)
        } else if progress >= 0.99 {
            draw(state, in: context, alpha: 1, turnWidth: 1)
        } else {
            // The isolated group retains opacity where both watercolor shapes overlap.
            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(outgoing, in: context, alpha: 1 - progress, turnWidth: turnWidth)
            context.setBlendMode(.plusLighter)
            draw(state, in: context, alpha: progress, turnWidth: turnWidth)
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    private func glanceLift(at age: CGFloat) -> CGFloat {
        let rise = min(1, age / 0.22)
        let settle = min(1, max(0, (age - 0.35) / 0.55))
        return (1 - cos(rise * .pi)) * (1 + cos(settle * .pi)) / 4
    }

    private func rotation(for s: Snapshot, in rect: CGRect) -> (angle: CGFloat, pivot: CGPoint) {
        let age = CGFloat(s.age)
        let tilt: CGFloat
        switch s.pose {
        case .nuzzle: tilt = -max(0, sin(age * 4.6)) * 0.082
        case .roll: tilt = sin(age * 4.2) * 0.10
        case .sleep: tilt = s.toss
        case .glance: tilt = glanceLift(at: age) * 0.10
        case .sniff: tilt = -max(0, sin(age * 8.3)) * 0.05
        case .greet: tilt = max(0, sin(min(1, age / 0.88) * .pi)) * 0.045
        case .startled: tilt = 0.10 * sin(min(1, age / 0.60) * .pi)
        case .consider: tilt = -max(0, sin(age * 5.3)) * 0.06
        case .nestTurn: tilt = sin(age * 5.4) * 0.087
        default: tilt = 0
        }
        let pivotX = s.pose == .glance ? rect.minX + rect.width * 0.31 : rect.midX
        return (tilt, CGPoint(x: pivotX, y: rect.minY))
    }

    private func draw(_ s: Snapshot, in context: CGContext, alpha: CGFloat, turnWidth: CGFloat) {
        let active = sprite(for: s)
        let rect = frame(for: active, state: s, turnWidth: turnWidth)
        context.saveGState()
        context.setAlpha(alpha)
        if s.mirrored {
            context.translateBy(x: rect.midX * 2, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        let age = CGFloat(s.age)
        let (tilt, pivot) = rotation(for: s, in: rect)
        if tilt != 0 {
            context.translateBy(x: pivot.x, y: pivot.y)
            context.rotate(by: tilt)
            context.translateBy(x: -pivot.x, y: -pivot.y)
        }
        if (s.pose == .tailFlick || s.pose == .greet || s.pose == .sniff),
           let tail = art.tail, let torso = art.torso {
            let pivot = rect.minX + rect.width * 0.29
            let tailTilt: CGFloat
            switch s.pose {
            case .greet: tailTilt = -max(0, sin(min(1, age / 0.93) * .pi)) * 0.24
            case .sniff: tailTilt = sin(age * 8 - 0.8) * 0.11 * exp(-age * 0.28)
            default: tailTilt = -max(0, sin(age * 9)) * 0.15
            }
            context.saveGState()
            context.translateBy(x: pivot, y: rect.minY + 3)
            context.rotate(by: tailTilt)
            context.translateBy(x: -pivot, y: -(rect.minY + 3))
            context.draw(tail, in: CGRect(x: rect.minX, y: rect.minY, width: rect.width * 0.296, height: rect.height))
            context.restoreGState()
            context.draw(torso, in: CGRect(x: pivot, y: rect.minY, width: rect.width * 0.71, height: rect.height))
        } else {
            context.draw(active.image, in: rect)
        }
        if s.blink > 0, active.image === art.standing.image {
            context.setBlendMode(.normal)
            for (index, patch) in art.eyelids.enumerated() {
                let blink = index == 0 ? s.blink : max(0, min(1, s.blink * 1.15 - 0.15))
                context.setAlpha(alpha * blink)
                context.draw(patch.image, in: CGRect(x: rect.minX + patch.rect.minX * rect.width,
                                                     y: rect.minY + patch.rect.minY * rect.height,
                                                     width: patch.rect.width * rect.width,
                                                     height: patch.rect.height * rect.height))
            }
        }
        context.restoreGState()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        cat?.press(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        cat?.drag(to: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseUp(with event: NSEvent) {
        guard let window else { return }
        cat?.release(at: window.convertPoint(toScreen: event.locationInWindow))
    }
}

final class NestView: NSView {
    private let bed: WaterSprite
    var requestNap: (() -> Void)?
    var inUse = false { didSet { if oldValue != inUse { needsDisplay = true } } }

    init(bed: WaterSprite) {
        self.bed = bed
        super.init(frame: CGRect(x: 0, y: 0, width: 206, height: 89))
        toolTip = "米粒的小窝 · 点一下让她去睡觉"
    }

    required init?(coder: NSCoder) { nil }

    var imageRect: CGRect {
        let fit = min(184.0 / CGFloat(bed.image.width), 72.0 / CGFloat(bed.image.height))
        let width = CGFloat(bed.image.width) * fit, height = CGFloat(bed.image.height) * fit
        return CGRect(x: bounds.midX - width / 2, y: 6, width: width, height: height)
    }

    var cushionY: CGFloat { imageRect.minY + imageRect.height * 0.29 }

    func hitsNest(at point: CGPoint) -> Bool {
        let rect = imageRect.insetBy(dx: -3, dy: -3)
        guard rect.contains(point) else { return false }
        return bed.hit(CGPoint(x: (point.x - rect.minX) / rect.width,
                               y: (point.y - rect.minY) / rect.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 0.21, green: 0.17, blue: 0.24, alpha: 0.17))
        context.fillEllipse(in: CGRect(x: rect.minX + 9, y: rect.minY - 2, width: rect.width - 18, height: 6))
        context.draw(bed.image, in: rect)
        if inUse {
            context.setFillColor(CGColor(red: 0.98, green: 0.85, blue: 0.68, alpha: 0.95))
            context.fillEllipse(in: CGRect(x: rect.maxX - 21, y: rect.minY + 9, width: 4, height: 4))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { requestNap?() }
}
