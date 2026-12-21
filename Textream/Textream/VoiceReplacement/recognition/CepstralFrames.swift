import Accelerate
import Foundation

/// The cepstral envelope of each short stretch of a recording.
struct CepstralFrames {
    static let size = 14

    // The window the first profiles were recorded with: 2048 samples at 48 kHz. The
    // same duration at every rate keeps profiles comparable between inputs.
    private static let windowSeconds = 2048.0 / 48_000

    struct Frame {
        let rms: Float
        let coefficients: [Float]
    }

    let frames: [Frame]
    private let rate: Double
    private let duration: Double
    private let hop: Int

    /// `wholeBins` moves band edges to FFT bins, as the first model did. The edges then
    /// depend on the sample rate, so only that model's saved profiles should use it.
    init?(_ audio: Recording, wholeBins: Bool = false) {
        let rate = audio.rate
        guard rate.isFinite, rate >= 8000, rate <= 384000 else { return nil }
        let hop = Int((rate * Self.windowSeconds / 2).rounded())
        let frameSize = hop * 2
        let fftLength = vDSP_Length(ceil(log2(Double(frameSize)))) + (wholeBins ? 0 : 2)
        let fftSize = 1 << Int(fftLength)
        let half = fftSize / 2
        guard audio.samples.count >= frameSize,
              let fft = vDSP_create_fftsetup(fftLength, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(fft) }

        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: frameSize, isHalfWindow: false)
        let bins = (0...24).map { index -> Int in
            let bin = 700 * (pow(6.5, Double(index) / 24) - 1) * Double(fftSize) / rate
            return Int(wholeBins ? bin : bin.rounded())
        }
        let bands = zip(bins, bins.dropFirst()).map { $0..<$1 }
        let basis = (2...15).map { coefficient in
            (0..<24).map { band in cos(Float.pi * Float(coefficient) * (Float(band) + 0.5) / 24) }
        }
        var real = [Float](repeating: 0, count: half)
        var imag = real
        var power = real
        frames = stride(from: 0, through: audio.samples.count - frameSize, by: hop).map { offset -> Frame in
            let raw = Array(audio.samples[offset..<(offset + frameSize)])
            // Some interfaces add a constant offset that would otherwise fill the lowest band.
            let samples = vDSP.add(-vDSP.mean(raw), raw)
            let rms = vDSP.rootMeanSquare(samples)
            guard rms.isFinite, rms > 0.0002 else { return Frame(rms: 0, coefficients: []) }
            // Keep the spectral floor at the same level relative to each voiced frame.
            // Otherwise the same voice can produce different coefficients at different gains.
            let input = vDSP.multiply(0.05 / rms, vDSP.multiply(samples, window))
                + [Float](repeating: 0, count: fftSize - frameSize)
            real.withUnsafeMutableBufferPointer { realBuffer in
                imag.withUnsafeMutableBufferPointer { imagBuffer in
                    var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                    input.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(fft, &split, 1, fftLength, FFTDirection(FFT_FORWARD))
                    split.imagp[0] = 0
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            let logBands = bands.map { band in
                log(1e-9 + vDSP.mean(power[band]))
            }
            return Frame(rms: rms, coefficients: basis.map { vDSP.dot($0, logBands) })
        }
        self.rate = rate
        self.hop = hop
        duration = audio.duration
    }

    /// Indices of the voiced frames, or nil when there are too few to describe a voice.
    func voiced(from: Double, to: Double) -> [Int]? {
        guard from.isFinite, to.isFinite, from >= 0, to > from else { return nil }
        // Frames that cross a turn boundary can mix the two voices.
        let first = min(frames.count, Int(ceil(min(from, duration) * rate / Double(hop))))
        let last = min(frames.count, Int(floor((min(to, duration) * rate - Double(hop * 2)) / Double(hop))) + 1)
        guard last - first >= 8 else { return nil }
        // A click or desk bump affects few frames, so it must not set the speech level.
        let levels = frames[first..<last].map(\.rms).sorted()
        let floor = max(0.0002, levels[(levels.count - 1) * 9 / 10] * 0.15)
        let voiced = (first..<last).filter { frames[$0].rms > floor }
        return voiced.count >= 8 ? voiced : nil
    }
}
