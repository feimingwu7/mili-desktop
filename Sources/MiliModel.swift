import Foundation

enum MiliAction: Int, CaseIterable {
    case quiet, nuzzle, peek, play, rest
    case favoritePerch, inspectWindow, greet, zoomies
}

struct MiliHabitSignals {
    var favoritePerch: Double = 0
    var newWindow = false
    var returning = false
    var zoomEnergy: Double = 0

    static let none = Self()

    fileprivate var values: [Double] {
        func level(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0 }
        return [level(favoritePerch), newWindow ? 1 : 0, returning ? 1 : 0, level(zoomEnergy)]
    }
}

struct MiliModel: Decodable {
    private let version: Int
    private let hiddenWeights: [[Double]]
    private let hiddenBias: [Double]
    private let outputWeights: [[Double]]
    private let outputBias: [Double]

    init?(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              let model = try? JSONDecoder().decode(Self.self, from: data),
              model.version == 2,
              model.hiddenWeights.count == 18, model.hiddenBias.count == 18,
              model.hiddenWeights.allSatisfy({ $0.count == 14 && $0.allSatisfy(\.isFinite) }),
              model.hiddenBias.allSatisfy(\.isFinite),
              model.outputWeights.count == MiliAction.allCases.count,
              model.outputWeights.allSatisfy({ $0.count == 18 && $0.allSatisfy(\.isFinite) }),
              model.outputBias.count == MiliAction.allCases.count,
              model.outputBias.allSatisfy(\.isFinite) else { return nil }
        self = model
    }

    static func bundled() -> Self? {
        Bundle.main.url(forResource: "MiliModel", withExtension: "json").flatMap { Self(at: $0) }
    }

    func choose(_ features: [Double], among allowed: [MiliAction], draw: Double? = nil,
                habits: MiliHabitSignals = .none) -> MiliAction {
        precondition(features.count == 10)
        let available = allowed.filter { action in
            switch action {
            case .favoritePerch: return habits.favoritePerch.isFinite && habits.favoritePerch > 0
            case .inspectWindow: return habits.newWindow
            case .greet: return habits.returning
            case .zoomies: return habits.zoomEnergy.isFinite && habits.zoomEnergy > 0
            default: return true
            }
        }
        let inputs = features + habits.values
        let hidden = zip(hiddenWeights, hiddenBias).map { row, bias in tanh(dot(row, inputs) + bias) }
        var scores = zip(outputWeights, outputBias).map { row, bias in dot(row, hidden) + bias }
        // The activity monitor has already checked keyboard inactivity and the action cooldown.
        // A short, unclaimed pause is a chance for small play; special reactions retain priority.
        let briefPause = (0.027...0.16).contains(features[3]) && features[9] < 0.6
        let unclaimed = available.allSatisfy { $0 == .quiet || $0 == .play || $0 == .rest }
        if briefPause, unclaimed, available.contains(.play) {
            scores[MiliAction.play.rawValue] += 1.9 + 0.9 * min(1, max(0, features[6]))
        }
        guard let strongest = available.max(by: { scores[$0.rawValue] < scores[$1.rawValue] }) else { return .quiet }
        guard let draw else { return strongest }
        let maximum = scores[strongest.rawValue]
        let weights = available.map { exp((scores[$0.rawValue] - maximum) / 0.85) }
        var remaining = weights.reduce(0, +) * draw
        for (action, weight) in zip(available, weights) {
            remaining -= weight
            if remaining <= 0 { return action }
        }
        return strongest
    }

    private func dot(_ weights: [Double], _ values: [Double]) -> Double {
        zip(weights, values).reduce(0) { sum, pair in sum + pair.0 * pair.1 }
    }
}
