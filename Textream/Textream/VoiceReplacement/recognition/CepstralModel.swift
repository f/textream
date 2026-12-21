import Accelerate
import Foundation

/// Mean cepstral envelope and variation over voiced frames, normalized for cosine comparison.
struct CepstralModel: SpeakerModel {
    private struct Frame {
        let rms: Float
        let peak: Float
        let coefficients: [Float]
    }

    func analyze(_ audio: Recording) -> SpeakerEmbedding {
        let rate = audio.rate
        guard rate.isFinite, rate >= 8000, rate <= 384000 else { return { _, _ in nil } }
        let fftLength = vDSP_Length(ceil(log2(rate * 0.025)))
        let frameSize = 1 << Int(fftLength)
        let hop = frameSize / 2
        guard audio.samples.count >= frameSize,
              let fft = vDSP_create_fftsetup(fftLength, FFTRadix(kFFTRadix2)) else { return { _, _ in nil } }
        defer { vDSP_destroy_fftsetup(fft) }

        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: frameSize, isHalfWindow: false)
        let bins = (0...24).map { index in
            Int(700 * (pow(6.5, Double(index) / 24) - 1) * Double(frameSize) / rate)
        }
        let bands = zip(bins, bins.dropFirst()).map { $0..<$1 }
        let basis = (2...15).map { coefficient in
            (0..<24).map { band in cos(Float.pi * Float(coefficient) * (Float(band) + 0.5) / 24) }
        }
        var real = [Float](repeating: 0, count: hop)
        var imag = real
        var power = real
        let frames = stride(from: 0, through: audio.samples.count - frameSize, by: hop).map { offset -> Frame in
            let samples = Array(audio.samples[offset..<(offset + frameSize)])
            let rms = vDSP.rootMeanSquare(samples)
            let peak = vDSP.maximumMagnitude(samples)
            guard rms.isFinite, peak.isFinite, rms > 0.0002 else { return Frame(rms: 0, peak: 0, coefficients: []) }
            // Keep the spectral floor at the same level relative to each voiced frame.
            // Otherwise the same voice can produce different coefficients at different gains.
            let input = vDSP.multiply(0.05 / rms, vDSP.multiply(samples, window))
            real.withUnsafeMutableBufferPointer { realBuffer in
                imag.withUnsafeMutableBufferPointer { imagBuffer in
                    var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                    input.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(hop))
                    }
                    vDSP_fft_zrip(fft, &split, 1, fftLength, FFTDirection(FFT_FORWARD))
                    split.imagp[0] = 0
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(hop))
                }
            }
            let logBands = bands.map { band in
                log(1e-9 + vDSP.mean(power[band]))
            }
            return Frame(rms: rms, peak: peak, coefficients: basis.map { vDSP.dot($0, logBands) })
        }

        let duration = audio.duration
        return { from, to in
            guard from.isFinite, to.isFinite, from >= 0, to > from else { return nil }
            // Frames that cross a turn boundary can mix the two voices.
            let first = min(frames.count, Int(ceil(min(from, duration) * rate / Double(hop))))
            let last = min(frames.count, Int(floor((min(to, duration) * rate - Double(frameSize)) / Double(hop))) + 1)
            guard last - first >= 8 else { return nil }
            return Self.summarize(frames[first..<last], coefficientCount: basis.count)
        }
    }

    private static func summarize(_ frames: ArraySlice<Frame>, coefficientCount: Int) -> [Float]? {
        let peak = frames.lazy.map(\.peak).max() ?? 0
        let rmsFloor = max(0.0002, peak * 0.045)
        var sums = [Float](repeating: 0, count: coefficientCount)
        var squares = sums
        var count = 0
        for frame in frames where frame.rms > rmsFloor {
            for index in sums.indices {
                let value = frame.coefficients[index]
                sums[index] += value
                squares[index] += value * value
            }
            count += 1
        }
        guard count >= 8 else { return nil }
        let vector = sums.indices.flatMap { index -> [Float] in
            let mean = sums[index] / Float(count)
            let variance = max(0, squares[index] / Float(count) - mean * mean)
            return [mean, 0.25 * sqrt(variance)]
        }
        let norm = sqrt(vDSP.sumOfSquares(vector))
        return norm.isFinite && norm > 0 ? vector.map { $0 / norm } : nil
    }
}
