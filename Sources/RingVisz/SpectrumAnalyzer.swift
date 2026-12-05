import Accelerate
import Foundation

/// FFT → log-spaced frequency bands normalised to 0…1 with auto-gain and attack/release smoothing.
/// Works on the mono mix, or on left and right separately (sharing one gain, so balance is preserved).
final class SpectrumAnalyzer {
    let fftSize = 2048
    let bandCount: Int
    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private var left: [Float]
    private var right: [Float]
    private var mono: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var smoothedMono: [Float]
    private var smoothedLeft: [Float]
    private var smoothedRight: [Float]
    private var peakDB: Float = -30
    var sensitivity: Float = 1.0

    init(bandCount: Int = 48) {
        self.bandCount = bandCount
        fft = vDSP.FFT(log2n: vDSP_Length(log2(Double(fftSize))), radix: .radix2, ofType: DSPSplitComplex.self)!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
        left = [Float](repeating: 0, count: fftSize)
        right = left
        mono = left
        windowed = left
        real = [Float](repeating: 0, count: fftSize / 2)
        imag = real
        power = real
        smoothedMono = [Float](repeating: 0, count: bandCount)
        smoothedLeft = smoothedMono
        smoothedRight = smoothedMono
    }

    /// Bands of the mono (L+R) mix.
    func process(_ buffer: SampleBuffer, sampleRate: Double) -> [Float] {
        buffer.latest(fftSize, left: &left, right: &right)
        vDSP.add(left, right, result: &mono)
        vDSP.multiply(0.5, mono, result: &mono)
        let (db, frameMax) = spectrumDB(mono, sampleRate: sampleRate)
        updateGain(frameMax)
        normalize(db, frameMax: frameMax, into: &smoothedMono)
        return smoothedMono
    }

    /// Bands of the left and right channels.
    func processStereo(_ buffer: SampleBuffer, sampleRate: Double) -> (left: [Float], right: [Float]) {
        buffer.latest(fftSize, left: &left, right: &right)
        let (dbL, maxL) = spectrumDB(left, sampleRate: sampleRate)
        let (dbR, maxR) = spectrumDB(right, sampleRate: sampleRate)
        updateGain(max(maxL, maxR))
        normalize(dbL, frameMax: maxL, into: &smoothedLeft)
        normalize(dbR, frameMax: maxR, into: &smoothedRight)
        return (smoothedLeft, smoothedRight)
    }

    private func spectrumDB(_ input: [Float], sampleRate: Double) -> (db: [Float], max: Float) {
        vDSP.multiply(input, window, result: &windowed)

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }

        let nyquist = sampleRate / 2
        let binHz = nyquist / Double(fftSize / 2)
        let fMin = 45.0, fMax = min(15000.0, nyquist * 0.95)
        var bandsDB = [Float](repeating: -120, count: bandCount)
        var frameMax: Float = -120

        for b in 0..<bandCount {
            let lo = fMin * pow(fMax / fMin, Double(b) / Double(bandCount))
            let hi = fMin * pow(fMax / fMin, Double(b + 1) / Double(bandCount))
            var loBin = Int(lo / binHz), hiBin = Int(hi / binHz)
            loBin = max(1, min(loBin, fftSize / 2 - 1))
            hiBin = max(loBin + 1, min(hiBin, fftSize / 2))
            var sum: Float = 0
            for i in loBin..<hiBin { sum += power[i] }
            let avg = sum / Float(hiBin - loBin)
            // Tilt so highs aren't drowned out by bass (+3.5 dB / octave around 1 kHz).
            let center = sqrt(lo * hi)
            let tilt = Float(3.5 * log2(center / 1000))
            let db = 10 * log10(avg + 1e-12) + tilt
            bandsDB[b] = db
            frameMax = max(frameMax, db)
        }
        return (bandsDB, frameMax)
    }

    /// Auto-gain: follow the loudest band quickly upward, decay slowly.
    private func updateGain(_ frameMax: Float) {
        if frameMax > peakDB { peakDB = frameMax } else { peakDB = max(peakDB - 0.15, -40) }
    }

    private func normalize(_ db: [Float], frameMax: Float, into smoothed: inout [Float]) {
        let range: Float = 42 / sensitivity
        let floorDB = peakDB - range
        let silent = frameMax < -60
        for b in 0..<bandCount {
            var v = silent ? 0 : (db[b] - floorDB) / range
            v = max(0, min(1, v))
            v = v * v  // emphasise peaks
            let s = smoothed[b]
            smoothed[b] = v > s ? s + (v - s) * 0.65 : s + (v - s) * 0.12
        }
    }
}
