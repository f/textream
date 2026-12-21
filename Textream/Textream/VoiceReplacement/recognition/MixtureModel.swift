import Accelerate
import Foundation

/// The sounds of speech in general, as a mixture of Gaussians over cepstral frames.
struct SpeakerBackground {
    let weights: [Float]
    /// One row of `CepstralFrames.size` values for each weight.
    let means: [Float]
    let variances: [Float]
}

/// Describes how a voice differs from average speech for each kind of sound. Comparing
/// these differences ignores what all voices share, which a plain envelope does not.
struct MixtureModel: SpeakerModel {
    nonisolated static let name = "mixture-2"
    let identifier = Self.name
    var background = SpeakerBackground.bundled

    // Pulls sounds that were heard only briefly toward the average voice.
    private static let relevance: Float = 4

    func analyze(_ audio: Recording) -> SpeakerEmbedding {
        guard let cepstrum = CepstralFrames(audio) else { return { _, _ in nil } }
        let size = CepstralFrames.size
        let model = background
        let kinds = model.weights.indices
        let offsets = kinds.map { kind in
            log(model.weights[kind]) - 0.5 * model.variances[(kind * size)..<((kind + 1) * size)].reduce(0) { $0 + log($1) }
        }
        let precision = model.variances.map { 1 / $0 }
        // Which kinds of sound each frame holds. Every window reuses this.
        let shares = cepstrum.frames.map { frame -> [(kind: Int, share: Float)] in
            guard !frame.coefficients.isEmpty else { return [] }
            let scores = kinds.map { kind -> Float in
                var distance: Float = 0
                for index in 0..<size {
                    let step = frame.coefficients[index] - model.means[kind * size + index]
                    distance += step * step * precision[kind * size + index]
                }
                return offsets[kind] - 0.5 * distance
            }
            guard let top = scores.max(), top.isFinite else { return [] }
            let relative = scores.map { exp($0 - top) }
            let total = vDSP.sum(relative)
            return kinds.compactMap { relative[$0] / total >= 0.001 ? ($0, relative[$0] / total) : nil }
        }
        return { from, to in
            guard let voiced = cepstrum.voiced(from: from, to: to) else { return nil }
            var counts = [Float](repeating: 0, count: kinds.count)
            var vector = [Float](repeating: 0, count: kinds.count * size)
            for frame in voiced {
                for (kind, share) in shares[frame] {
                    counts[kind] += share
                    for index in 0..<size {
                        vector[kind * size + index] += share * (cepstrum.frames[frame].coefficients[index] - model.means[kind * size + index])
                    }
                }
            }
            for index in vector.indices {
                let kind = index / size
                vector[index] *= sqrt(model.weights[kind] * precision[index]) / (counts[kind] + Self.relevance)
            }
            let norm = sqrt(vDSP.sumOfSquares(vector))
            return norm.isFinite && norm > 0 ? vector.map { $0 / norm } : nil
        }
    }

    func similarity(_ a: [Float], _ b: [Float]) -> Float? {
        // Unrelated voices score near zero and one voice near 0.5 or above. This puts 0.5
        // at the default match threshold.
        SpeakerMatcher.cosine(a, b).map { min(1, 0.88 + 0.4 * ($0 - 0.5)) }
    }
}
