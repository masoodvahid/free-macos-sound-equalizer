import Accelerate
import SwiftUI

/// Polls the audio engine ~30×/s while the panel is visible and turns the post-EQ signal into
/// a small log-frequency spectrum and L/R level meters. Nothing runs while the panel is closed.
@MainActor
final class InspectorModel: ObservableObject {
    static let bandCount = 28

    @Published private(set) var bands = [Float](repeating: 0, count: bandCount) // 0...1
    @Published private(set) var levelLeft: Float = 0   // 0...1 (-60...0 dBFS)
    @Published private(set) var levelRight: Float = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var systemVolume: Float?   // 0...1, nil if the device has no volume control
    @Published private(set) var isMuted = false
    private var tickCount = 0

    private let analyzer = SpectrumAnalyzer(size: 2048)
    private var samples = [Float](repeating: 0, count: 2048)
    private var lastCounter: UInt32 = 0
    private var silentTicks = 0
    private var timer: Timer?
    private weak var model: EQModel?

    func start(model: EQModel) {
        self.model = model
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshVolume()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        tickCount = 0
        bands = [Float](repeating: 0, count: Self.bandCount)
        levelLeft = 0
        levelRight = 0
        isPlaying = false
    }

    private func tick() {
        // System volume works even when the EQ is off; ~5 reads per second is plenty.
        if tickCount % 6 == 0 { refreshVolume() }
        tickCount &+= 1

        guard let model, model.isEnabled, let engine = model.engine, engine.isRunning else {
            decay()
            isPlaying = false
            return
        }

        let counter = engine.copyAnalysis(into: &samples)
        let flowing = counter != lastCounter
        lastCounter = counter

        let levels = engine.readLevels()
        let left = Self.normalized(dB: Self.decibels(levels.peak[0]), floor: -60)
        let right = Self.normalized(dB: Self.decibels(levels.peak[1]), floor: -60)
        levelLeft = max(left, levelLeft - 0.04)   // fast attack, smooth release
        levelRight = max(right, levelRight - 0.04)

        if flowing {
            let fresh = analyzer.bands(from: samples, sampleRate: engine.sampleRate, count: Self.bandCount)
            bands = zip(fresh, bands).map { new, old in max(new, old - 0.05) }
        } else {
            decay()
        }

        // "Playing" when there is audible signal; tolerate short gaps.
        silentTicks = max(left, right) > 0.02 ? 0 : silentTicks + 1
        isPlaying = flowing && silentTicks < 15
    }

    private func refreshVolume() {
        guard let device = try? AudioSystem.defaultOutputDevice(),
              let state = AudioSystem.outputVolume(device) else {
            systemVolume = nil
            return
        }
        if systemVolume != state.volume { systemVolume = state.volume }
        if isMuted != state.muted { isMuted = state.muted }
    }

    private func decay() {
        bands = bands.map { max(0, $0 - 0.05) }
        levelLeft = max(0, levelLeft - 0.04)
        levelRight = max(0, levelRight - 0.04)
    }

    static func decibels(_ linear: Float) -> Float {
        20 * log10(max(linear, 1e-6))
    }

    static func normalized(dB: Float, floor: Float) -> Float {
        min(max((dB - floor) / -floor, 0), 1)
    }
}

/// Windowed FFT → energy in log-spaced bands from 30 Hz to 18 kHz.
final class SpectrumAnalyzer {
    private let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var window: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var magnitudes: [Float]

    init(size: Int) {
        self.size = size
        log2n = vDSP_Length(log2(Double(size)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
        magnitudes = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Returns `count` values in 0...1 (-72...0 dBFS).
    func bands(from input: [Float], sampleRate: Double, count: Int) -> [Float] {
        guard input.count >= size, sampleRate > 0 else { return [Float](repeating: 0, count: count) }

        var windowed = [Float](repeating: 0, count: size)
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(size))

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                magnitudes.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvmags(&split, 1, mp.baseAddress!, 1, vDSP_Length(size / 2))
                }
            }
        }

        // Full-scale sine with a Hann window and vDSP's ×2 scaling peaks at ≈ (size/2)² → reference level.
        let reference = 10 * log10(Float(size / 2) * Float(size / 2))
        let binWidth = sampleRate / Double(size)
        let low = 30.0, high = min(18_000.0, sampleRate / 2 * 0.95)

        return (0..<count).map { band in
            let f0 = low * pow(high / low, Double(band) / Double(count))
            let f1 = low * pow(high / low, Double(band + 1) / Double(count))
            let b0 = max(1, Int(f0 / binWidth))
            let b1 = min(size / 2 - 1, max(b0, Int(f1 / binWidth)))
            var peak: Float = 0
            for bin in b0...b1 { peak = max(peak, magnitudes[bin]) }
            let dB = 10 * log10(max(peak, 1e-12)) - reference
            return min(max((dB + 72) / 72, 0), 1)
        }
    }
}

// MARK: - Views

struct SoundInspectorView: View {
    @ObservedObject var inspector: InspectorModel
    let isEnabled: Bool
    let sampleRate: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 12) {
                SpectrumBars(values: inspector.bands)
                    .frame(height: 40)
                VStack(alignment: .leading, spacing: 6) {
                    LevelMeter(label: "L", value: inspector.levelLeft)
                    LevelMeter(label: "R", value: inspector.levelRight)
                }
                .frame(width: 96)
            }
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(statusText)
                if isEnabled && sampleRate > 0 {
                    Text("·")
                    Text(String(format: "%.1f kHz", sampleRate / 1000))
                        .monospacedDigit()
                }
                Spacer()
                if let volume = inspector.systemVolume {
                    VolumeIndicator(volume: volume, muted: inspector.isMuted)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sound inspector: \(statusText)")
    }

    private var statusText: String {
        if !isEnabled { return "Equalizer off" }
        return inspector.isPlaying ? "Playing" : "Silent"
    }

    private var statusColor: Color {
        if !isEnabled { return .secondary.opacity(0.5) }
        return inspector.isPlaying ? .green : .secondary.opacity(0.5)
    }
}

/// Current macOS output volume (the value the keyboard volume keys change).
private struct VolumeIndicator: View {
    let volume: Float
    let muted: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .frame(width: 14)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(muted ? Color.secondary.opacity(0.5) : Color.primary.opacity(0.55))
                    .frame(width: 56 * CGFloat(volume))
            }
            .frame(width: 56, height: 4)
            Text(muted ? "Muted" : "\(Int((volume * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
        }
        .help("System volume")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(muted ? "System volume muted" : "System volume \(Int((volume * 100).rounded())) percent")
    }

    private var symbol: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

private struct SpectrumBars: View {
    let values: [Float]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(values.indices, id: \.self) { i in
                    let v = CGFloat(values[i])
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.accentColor.opacity(0.35 + 0.65 * Double(v)))
                        .frame(height: max(2, v * geo.size.height))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct LevelMeter: View {
    let label: String
    let value: Float

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 8)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, CGFloat(value) * geo.size.width))
                }
            }
            .frame(height: 5)
        }
    }

    private var color: Color {
        if value > 0.97 { return .red }      // ≈ -1.8 dBFS and above
        if value > 0.85 { return .orange }
        return .accentColor
    }
}
