import Foundation

enum TouchChoice: Int, CaseIterable {
    case ignore, glance, nuzzle, meow, approach, annoyed, doze, wake, play

    fileprivate static func sample(_ weights: [(TouchChoice, Double)], draw: Double) -> TouchChoice {
        var remainder = draw * weights.reduce(0) { $0 + $1.1 }
        for (action, weight) in weights where weight > 0 {
            remainder -= weight
            if remainder <= 0 { return action }
        }
        return weights.last(where: { $0.1 > 0 })?.0 ?? .ignore
    }
}

enum TouchInput: Equatable { case tap, stroke }

struct TemperamentModel: Decodable {
    private let version: Int
    private let hiddenWeights: [[Double]]
    private let hiddenBias: [Double]
    private let outputWeights: [[Double]]
    private let outputBias: [Double]

    init?(at path: URL) {
        guard let data = try? Data(contentsOf: path),
              let model = try? JSONDecoder().decode(Self.self, from: data),
              model.version == 1,
              model.hiddenWeights.count == 14, model.hiddenWeights.allSatisfy({ $0.count == 12 && $0.allSatisfy(\.isFinite) }),
              model.hiddenBias.count == 14, model.hiddenBias.allSatisfy(\.isFinite),
              model.outputWeights.count == TouchChoice.allCases.count,
              model.outputWeights.allSatisfy({ $0.count == 14 && $0.allSatisfy(\.isFinite) }),
              model.outputBias.count == TouchChoice.allCases.count, model.outputBias.allSatisfy(\.isFinite) else { return nil }
        self = model
    }

    static func bundled() -> Self? {
        Bundle.main.url(forResource: "Temperament", withExtension: "json").flatMap { Self(at: $0) }
    }

    func distribution(_ values: [Double], allowed: [TouchChoice],
                      input: TouchInput = .tap) -> [(TouchChoice, Double)] {
        precondition(values.count == 12)
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        let hidden = zip(hiddenWeights, hiddenBias).map { row, bias in tanh(dot(row, values) + bias) }
        let receptive = TouchMemory.receptiveness(values)
        let logits = allowed.map { action -> Double in
            let i = action.rawValue
            let score = dot(outputWeights[i], hidden) + outputBias[i]
            switch action {
            case .ignore: return score - receptive * (input == .stroke ? 0.85 : 0.55)
            case .nuzzle where input == .stroke: return score + receptive * 0.8
            default: return score
            }
        }
        guard let maximum = logits.max() else { return [(.ignore, 1)] }
        let weights = logits.map { exp($0 - maximum) }
        let total = weights.reduce(0, +)
        return zip(allowed, weights).map { ($0, $1 / total) }
    }

    func decide(_ values: [Double], allowed: [TouchChoice],
                input: TouchInput = .tap, draw: Double) -> TouchChoice {
        TouchChoice.sample(distribution(values, allowed: allowed, input: input), draw: draw)
    }
}

struct TouchMemory {
    private var lastTap: TimeInterval = -.infinity
    private var lastResponse: TimeInterval = -.infinity
    private var lastAnnoyed: TimeInterval = -.infinity
    private var tension: Double = 0
    private var familiarity: Double = 0.45

    mutating func contact(at now: TimeInterval, asleep: Bool, depth: Double, paused: Bool, working: Bool,
                          moving: Bool, meowAgo: TimeInterval, hover: TimeInterval) -> [Double] {
        let gap = max(0, now - lastTap)
        let closeTogether = exp(-gap / 1.25)
        tension = min(1, tension * exp(-gap / 7) + 0.062 + 0.23 * closeTogether)
        if gap > 4 { familiarity = min(0.78, familiarity + 0.025) }
        lastTap = now
        return [asleep ? 1 : 0, tension, min(1, gap / 4), min(1, (now - lastResponse) / 16),
                depth, paused ? 1 : 0, working ? 1 : 0, moving ? 1 : 0, familiarity,
                min(1, meowAgo / 30), 1 - min(1, (now - lastAnnoyed) / 12), min(1, hover / 2)]
    }

    mutating func responded(_ choice: TouchChoice, at now: TimeInterval) {
        guard choice != .ignore else { return }
        lastResponse = now
        if choice == .annoyed {
            lastAnnoyed = now
            familiarity = max(0.28, familiarity - 0.04)
        }
    }

    fileprivate static func receptiveness(_ values: [Double]) -> Double {
        let asleep = values[0], tension = values[1], working = values[6], moving = values[7]
        return (1 - asleep) * max(0, 1 - 2.5 * tension) * (1 - 0.25 * working) * (1 - 0.2 * moving)
    }

    static func fallback(_ values: [Double], allowed: [TouchChoice], input: TouchInput,
                         draw: Double) -> TouchChoice {
        let asleep = values[0] > 0
        let tension = values[1], depth = values[4], working = values[6], moving = values[7]
        let recentAnnoyance = values[10]
        let receptive = receptiveness(values)
        let weights = allowed.map { action -> (TouchChoice, Double) in
            let weight: Double
            switch action {
            case .ignore:
                weight = asleep ? 2.25 + 4 * depth + 2 * tension
                    : 1.25 + 2.3 * tension + 0.8 * working + 0.5 * moving
            case .glance: weight = 0.45 + 2.1 * receptive
            case .nuzzle: weight = 0.22 + (input == .stroke ? 1.9 : 1.2) * receptive
            case .annoyed: weight = 0.03 + pow(tension, 2.6) * (5.8 - 3 * recentAnnoyance)
            case .doze: weight = 0.75 + 0.8 * tension
            case .wake: weight = 0.4 + (1 - depth) * 2.4
            case .meow, .approach, .play: weight = 0
            }
            return (action, weight)
        }
        return TouchChoice.sample(weights, draw: draw)
    }
}
