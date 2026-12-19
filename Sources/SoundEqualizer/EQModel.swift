import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

/// App state: selected preset, band gains, on/off, and the audio engine lifecycle.
@MainActor
final class EQModel: ObservableObject {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    static let gainRange: ClosedRange<Float> = -12...12
    static let q: Float = 1.41 // ≈ one octave per band

    @Published private(set) var isEnabled = false
    @Published private(set) var selectedPresetID: String
    @Published private(set) var gains: [Float]
    @Published private(set) var outputDeviceName = "—"
    @Published private(set) var errorMessage: String?
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var preventClipping: Bool {
        didSet {
            defaults.set(preventClipping, forKey: Keys.preventClipping)
            pushSettings()
        }
    }
    /// +20 % output level (+1.6 dB). May distort loud material; the soft limiter keeps it from hard clipping.
    @Published var boost: Bool {
        didSet {
            defaults.set(boost, forKey: Keys.boost)
            pushSettings()
        }
    }
    /// Original mid/side stereo widening ("Spatial Sound"). Not Dolby: that is proprietary and licensed.
    @Published var spatial: Bool {
        didSet {
            defaults.set(spatial, forKey: Keys.spatial)
            pushSettings()
        }
    }

    static let boostDb: Float = 20 * log10(1.2) // ≈ +1.58 dB
    static let spatialWidth: Float = 1.6

    private enum Keys {
        static let enabled = "eq.enabled"
        static let presetID = "eq.presetID"
        static let customGains = "eq.customGains"
        static let preventClipping = "eq.preventClipping"
        static let boost = "eq.boost"
        static let spatial = "eq.spatial"
    }

    private let defaults = UserDefaults.standard
    private var customGains: [Float]
    private var eq: SystemAudioEQ?
    private var watcher: OutputDeviceWatcher?
    private var restartTask: Task<Void, Never>?
    private var runningDevice = unknownAudioObject

    init() {
        let defaults = UserDefaults.standard
        let flat = [Float](repeating: 0, count: Self.frequencies.count)
        let storedCustom = (defaults.array(forKey: Keys.customGains) as? [Double])?.map(Float.init)
        let custom = storedCustom?.count == Self.frequencies.count ? storedCustom! : flat
        customGains = custom
        _preventClipping = Published(initialValue: defaults.object(forKey: Keys.preventClipping) as? Bool ?? true)
        _boost = Published(initialValue: defaults.bool(forKey: Keys.boost))
        _spatial = Published(initialValue: defaults.bool(forKey: Keys.spatial))

        let storedPreset = defaults.string(forKey: Keys.presetID) ?? Preset.flatID
        if storedPreset == Preset.customID {
            _selectedPresetID = Published(initialValue: Preset.customID)
            _gains = Published(initialValue: custom)
        } else {
            let preset = Preset.builtIn(id: storedPreset) ?? Preset.builtIn[0]
            _selectedPresetID = Published(initialValue: preset.id)
            _gains = Published(initialValue: preset.gains)
        }

        watcher = OutputDeviceWatcher { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRestart() }
        }
        refreshDeviceName()

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.eq?.stop() }
        }

        if defaults.bool(forKey: Keys.enabled) {
            startEngine()
        }
    }

    // MARK: - Public actions

    /// The running engine, for the Sound Inspector. Nil until the EQ was turned on once.
    var engine: SystemAudioEQ? { eq }

    var selectedPresetName: String {
        Preset.builtIn(id: selectedPresetID)?.name ?? "Custom"
    }

    var selectedPresetNumber: Int? {
        Preset.number(of: selectedPresetID)
    }

    /// Moves to the previous (-1) or next (+1) built-in preset, wrapping around.
    func selectAdjacentPreset(_ delta: Int) {
        let presets = Preset.builtIn
        guard !presets.isEmpty else { return }
        let next: Int
        if let index = presets.firstIndex(where: { $0.id == selectedPresetID }) {
            next = (index + delta % presets.count + presets.count) % presets.count
        } else {
            next = delta >= 0 ? 0 : presets.count - 1
        }
        select(presetID: presets[next].id)
    }

    var preampDb: Float {
        let headroom = preventClipping ? -max(0, gains.max() ?? 0) : 0
        return headroom + (boost ? Self.boostDb : 0)
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            startEngine()
        } else {
            eq?.stop()
            isEnabled = false
            errorMessage = nil
        }
        defaults.set(isEnabled, forKey: Keys.enabled)
    }

    func select(presetID: String) {
        selectedPresetID = presetID
        if presetID == Preset.customID {
            gains = customGains
        } else if let preset = Preset.builtIn(id: presetID) {
            gains = preset.gains
        }
        defaults.set(presetID, forKey: Keys.presetID)
        pushSettings()
    }

    /// Moving any slider switches to the "Custom" preset, starting from the current curve.
    func setGain(_ value: Float, at index: Int) {
        guard gains.indices.contains(index) else { return }
        let clamped = min(max(value, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        guard gains[index] != clamped else { return }

        gains[index] = clamped
        customGains = gains
        defaults.set(customGains.map(Double.init), forKey: Keys.customGains)
        if selectedPresetID != Preset.customID {
            selectedPresetID = Preset.customID
            defaults.set(Preset.customID, forKey: Keys.presetID)
        }
        pushSettings()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openPrivacySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy",
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    func quit() {
        eq?.stop()
        NSApp.terminate(nil)
    }

    // MARK: - Engine

    private var currentSettings: SystemAudioEQ.Settings {
        .init(frequencies: Self.frequencies, gains: gains, q: Self.q, preampDb: preampDb,
              stereoWidth: spatial ? Self.spatialWidth : 1)
    }

    private func pushSettings() {
        eq?.apply(currentSettings)
    }

    private func startEngine() {
        do {
            let device = try AudioSystem.defaultOutputDevice()
            outputDeviceName = AudioSystem.deviceName(device)

            let engine = try eq ?? SystemAudioEQ()
            eq = engine
            engine.apply(currentSettings)
            try engine.start(outputDevice: device)

            watcher?.watchSampleRate(of: device)
            runningDevice = device
            isEnabled = true
            errorMessage = nil
        } catch {
            eq?.stop()
            isEnabled = false
            errorMessage = error.localizedDescription
        }
    }

    /// Output device or sample rate changed: rebuild the tap on the new device (debounced).
    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.refreshDeviceName()
            guard self.isEnabled else { return }

            // Ignore notifications that did not actually change device or rate (avoids restart loops).
            let device = try? AudioSystem.defaultOutputDevice()
            let rate = device.flatMap { try? AudioSystem.nominalSampleRate($0) }
            if device == self.runningDevice, let rate, rate == self.eq?.sampleRate { return }
            self.startEngine()
        }
    }

    private func refreshDeviceName() {
        if let device = try? AudioSystem.defaultOutputDevice() {
            outputDeviceName = AudioSystem.deviceName(device)
        }
    }
}
