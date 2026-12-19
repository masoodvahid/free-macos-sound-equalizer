import AudioToolbox
import CoreAudio
import Foundation

let unknownAudioObject = AudioObjectID(kAudioObjectUnknown)

struct CoreAudioError: LocalizedError {
    let operation: String
    let status: OSStatus

    var errorDescription: String? {
        "\(operation) failed (OSStatus \(status)\(fourCC))"
    }

    /// Many Core Audio errors are four-char codes such as 'who?' or '!dat'.
    private var fourCC: String {
        let value = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "" }
        return " '" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    guard status == noErr else { throw CoreAudioError(operation: operation(), status: status) }
}

/// Small, typed wrappers around the AudioObject property API.
enum AudioSystem {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T>(_ object: AudioObjectID,
                        _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        initial: T) throws -> T {
        var addr = address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        try check(status, "Reading property \(selector) of object \(object)")
        return value
    }

    static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        try check(status, "Reading string property \(selector) of object \(object)")
        guard let string = value?.takeRetainedValue() else {
            throw CoreAudioError(operation: "Reading string property \(selector)", status: kAudioHardwareUnspecifiedError)
        }
        return string as String
    }

    static func defaultOutputDevice() throws -> AudioDeviceID {
        let id: AudioDeviceID = try read(systemObject, kAudioHardwarePropertyDefaultOutputDevice, initial: unknownAudioObject)
        guard id != unknownAudioObject else {
            throw CoreAudioError(operation: "Finding the default output device", status: kAudioHardwareBadDeviceError)
        }
        return id
    }

    static func deviceUID(_ device: AudioDeviceID) throws -> String {
        try readString(device, kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(_ device: AudioDeviceID) -> String {
        (try? readString(device, kAudioObjectPropertyName)) ?? "Unknown device"
    }

    static func nominalSampleRate(_ device: AudioDeviceID) throws -> Double {
        try read(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
    }

    /// Total channel count of a device in the given scope (input or output).
    static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> UInt32 {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }

        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + $1.mNumberChannels }
    }

    /// System output volume (0...1) and mute state, as shown by the macOS volume slider.
    /// Returns nil for devices without software volume (e.g. some HDMI/USB outputs).
    static func outputVolume(_ device: AudioDeviceID) -> (volume: Float, muted: Bool)? {
        let scope = kAudioDevicePropertyScopeOutput

        func scalar(_ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement) -> Float? {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
            guard AudioObjectHasProperty(device, &addr) else { return nil }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
            return value
        }

        var volume = scalar(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, element: kAudioObjectPropertyElementMain)
            ?? scalar(kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain)
        if volume == nil {
            let channels = [scalar(kAudioDevicePropertyVolumeScalar, element: 1),
                            scalar(kAudioDevicePropertyVolumeScalar, element: 2)].compactMap { $0 }
            if !channels.isEmpty { volume = channels.reduce(0, +) / Float(channels.count) }
        }
        guard let volume else { return nil }

        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: scope,
                                                  mElement: kAudioObjectPropertyElementMain)
        var muted: UInt32 = 0
        if AudioObjectHasProperty(device, &muteAddr) {
            var size = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &muted)
        }
        return (min(max(volume, 0), 1), muted != 0)
    }

    /// Core Audio's object ID for a process (needed to exclude our own output from the tap).
    static func processObject(for pid: pid_t) throws -> AudioObjectID {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = unknownAudioObject
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &pid,
                                                &size, &object)
        try check(status, "Translating PID \(pid) to an audio process object")
        return object
    }
}

/// Watches the default output device and the sample rate of the current device.
/// Calls `onChange` on the main queue.
final class OutputDeviceWatcher {
    private let onChange: () -> Void
    private let queue = DispatchQueue.main
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var sampleRateBlock: AudioObjectPropertyListenerBlock?
    private var watchedDevice = unknownAudioObject

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange

        var addr = AudioSystem.address(kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onChange() }
        if AudioObjectAddPropertyListenerBlock(AudioSystem.systemObject, &addr, queue, block) == noErr {
            defaultDeviceBlock = block
        }
    }

    /// Follow sample-rate changes of the device we are currently playing through.
    func watchSampleRate(of device: AudioDeviceID) {
        guard device != watchedDevice else { return }
        removeSampleRateListener()

        var addr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onChange() }
        if AudioObjectAddPropertyListenerBlock(device, &addr, queue, block) == noErr {
            sampleRateBlock = block
            watchedDevice = device
        }
    }

    private func removeSampleRateListener() {
        if let block = sampleRateBlock, watchedDevice != unknownAudioObject {
            var addr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
            _ = AudioObjectRemovePropertyListenerBlock(watchedDevice, &addr, queue, block)
        }
        sampleRateBlock = nil
        watchedDevice = unknownAudioObject
    }

    deinit {
        removeSampleRateListener()
        if let block = defaultDeviceBlock {
            var addr = AudioSystem.address(kAudioHardwarePropertyDefaultOutputDevice)
            _ = AudioObjectRemovePropertyListenerBlock(AudioSystem.systemObject, &addr, queue, block)
        }
    }
}
