import Accelerate
import Foundation

/// Mean cepstral envelope and variation over voiced frames, normalized. It only
/// matches profiles saved by older builds.
struct CepstralModel: SpeakerModel {
    let identifier = VoicePipeline.firstModel

    // How much each value varies between phrases of one speaker. A plain cosine is
    // dominated by the envelope that all voices share, so strangers score too high.
    private static let spread: [Float] = [
        0.1445, 0.0226, 0.0867, 0.0160, 0.0814, 0.0150, 0.0674,
        0.0102, 0.0533, 0.0086, 0.0473, 0.0078, 0.0498, 0.0089,
        0.0470, 0.0074, 0.0391, 0.0071, 0.0397, 0.0064, 0.0365,
        0.0059, 0.0359, 0.0060, 0.0353, 0.0058, 0.0356, 0.0062,
    ]

    func analyze(_ audio: Recording) -> SpeakerEmbedding {
        guard let cepstrum = CepstralFrames(audio, wholeBins: true) else { return { _, _ in nil } }
        return { from, to in
            guard let voiced = cepstrum.voiced(from: from, to: to) else { return nil }
            let count = Float(voiced.count)
            let vector = (0..<CepstralFrames.size).flatMap { index -> [Float] in
                let values = voiced.map { cepstrum.frames[$0].coefficients[index] }
                let mean = vDSP.sum(values) / count
                let variance = max(0, vDSP.sumOfSquares(values) / count - mean * mean)
                return [mean, 0.25 * sqrt(variance)]
            }
            let norm = sqrt(vDSP.sumOfSquares(vector))
            return norm.isFinite && norm > 0 ? vector.map { $0 / norm } : nil
        }
    }

    func similarity(_ a: [Float], _ b: [Float]) -> Float? {
        guard a.count == Self.spread.count, b.count == a.count else { return nil }
        let distance = a.indices.reduce(Float.zero) {
            let step = (a[$1] - b[$1]) / Self.spread[$1]
            return $0 + step * step
        } / Float(a.count)
        // The weight keeps scores on the scale of the match threshold.
        return distance.isFinite ? max(-1, 1 - 0.04 * distance) : nil
    }
}
