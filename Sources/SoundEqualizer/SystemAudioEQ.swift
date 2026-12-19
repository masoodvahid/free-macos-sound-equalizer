import CoreAudio
import EQDSP
import Foundation

/// System-wide EQ built on Core Audio Process Taps (macOS 14.2+). No kernel or virtual driver.
///
/// Signal path:
///   every app (except Sound Equalizer) ──► global process tap (original audio muted while tapped)
///        └─► private aggregate device = [real output device + tap]
///              └─► realtime IOProc (C): tap input → EQ → real output device
///
/// Stopping destroys the tap, so audio instantly goes back to the normal, unprocessed path.
/// If the app crashes, Core Audio removes the private tap/aggregate automatically.
@available(macOS 14.2, *)
final class SystemAudioEQ {
    struct Settings: Equatable {
        var frequencies: [Float]
        var gains: [Float]
        var q: Float
        var preampDb: Float
        var stereoWidth: Float = 1
    }

    enum EQError: LocalizedError {
        case engineAllocationFailed
        case ownProcessNotRegistered

        var errorDescription: String? {
            switch self {
            case .engineAllocationFailed:
                return "Could not allocate the EQ engine."
            case .ownProcessNotRegistered:
                return "Core Audio has not registered Sound Equalizer yet. Try turning the EQ on again."
            }
        }
    }

    private let engine: OpaquePointer
    private var tapID = unknownAudioObject
    private var aggregateID = unknownAudioObject
    private var ioProcID: AudioDeviceIOProcID?
    private var settings: Settings?

    private(set) var isRunning = false
    private(set) var sampleRate: Double = 48_000

    init() throws {
        guard let engine = eq_engine_create() else { throw EQError.engineAllocationFailed }
        self.engine = engine
    }

    deinit {
        stop()
        eq_engine_destroy(engine)
    }

    /// Publishes new EQ settings to the audio thread (lock-free, safe while running).
    func apply(_ settings: Settings) {
        self.settings = settings
        let count = Int32(min(settings.frequencies.count, settings.gains.count))
        settings.frequencies.withUnsafeBufferPointer { freqs in
            settings.gains.withUnsafeBufferPointer { gains in
                eq_engine_set_params(engine, freqs.baseAddress, gains.baseAddress, count,
                                     settings.q, settings.preampDb, settings.stereoWidth, sampleRate)
            }
        }
    }

    // MARK: - Metering (UI thread)

    /// Fills `buffer` with the latest post-EQ mono samples. Returns a counter that only advances while audio flows.
    func copyAnalysis(into buffer: inout [Float]) -> UInt32 {
        buffer.withUnsafeMutableBufferPointer {
            eq_engine_copy_analysis(engine, $0.baseAddress, UInt32($0.count))
        }
    }

    /// Linear peak (since last call) and RMS levels for left/right.
    func readLevels() -> (peak: [Float], rms: [Float]) {
        var peak: [Float] = [0, 0]
        var rms: [Float] = [0, 0]
        peak.withUnsafeMutableBufferPointer { p in
            rms.withUnsafeMutableBufferPointer { r in
                eq_engine_read_levels(engine, p.baseAddress, r.baseAddress)
            }
        }
        return (peak, rms)
    }

    func start(outputDevice: AudioDeviceID) throws {
        stop()
        do {
            try createTapAndAggregate(outputDevice: outputDevice)

            // Coefficients depend on the sample rate the aggregate actually runs at.
            if let rate = try? AudioSystem.nominalSampleRate(aggregateID), rate > 0 {
                sampleRate = rate
            }
            if let settings { apply(settings) }

            // The aggregate lists the output device's own inputs (e.g. a headset mic) before the tap.
            let deviceInputs = AudioSystem.channelCount(outputDevice, scope: kAudioObjectPropertyScopeInput)
            eq_engine_set_input_channel_offset(engine, deviceInputs)
            eq_engine_reset_state(engine)

            var procID: AudioDeviceIOProcID?
            try check(eq_engine_install_ioproc(engine, aggregateID, &procID), "Creating the audio callback")
            ioProcID = procID

            try check(AudioDeviceStart(aggregateID, procID), "Starting audio processing")
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != unknownAudioObject {
            if let procID = ioProcID {
                _ = AudioDeviceStop(aggregateID, procID)
                _ = AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != unknownAudioObject {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = unknownAudioObject
        tapID = unknownAudioObject
        isRunning = false
    }

    // MARK: - Private

    private func createTapAndAggregate(outputDevice: AudioDeviceID) throws {
        let outputUID = try AudioSystem.deviceUID(outputDevice)

        // Our own output must be excluded, otherwise we would tap our processed audio (feedback loop).
        let ownProcess = try AudioSystem.processObject(for: getpid())
        guard ownProcess != unknownAudioObject else { throw EQError.ownProcessNotRegistered }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess])
        tapDescription.uuid = UUID()
        tapDescription.name = "Sound Equalizer System Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped // original audio is silenced only while we play the EQ'd copy

        var newTap = unknownAudioObject
        try check(AudioHardwareCreateProcessTap(tapDescription, &newTap), "Creating the system audio tap")
        tapID = newTap

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Sound Equalizer Engine",
            kAudioAggregateDeviceUIDKey: "SoundEqualizer-Aggregate-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                ],
            ],
        ]

        var newAggregate = unknownAudioObject
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregate),
                  "Creating the private aggregate device")
        aggregateID = newAggregate
    }
}
