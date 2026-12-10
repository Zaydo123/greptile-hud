import AudioToolbox
import CoreAudio
import Foundation
import SwiftUI

/// Thin CoreAudio wrappers for the default input/output device's volume and mute.
enum WCoreAudio {
    static func scope(_ input: Bool) -> AudioObjectPropertyScope {
        input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static func name(_ device: AudioDeviceID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name) == noErr, let n = name else { return "Audio Device" }
        return n.takeRetainedValue() as String
    }

    private static func getFloat(_ device: AudioDeviceID, _ a: AudioObjectPropertyAddress) -> Float? {
        var addr = a
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    private static func setFloat(_ device: AudioDeviceID, _ a: AudioObjectPropertyAddress, _ value: Float) -> Bool {
        var addr = a
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue else { return false }
        var v = Float32(value)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    /// Volume addresses to try, best first: virtual main volume, main element, then channels 1 & 2.
    private static func volumeAddresses(_ input: Bool) -> [AudioObjectPropertyAddress] {
        [address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope(input)),
         address(kAudioDevicePropertyVolumeScalar, scope(input), kAudioObjectPropertyElementMain),
         address(kAudioDevicePropertyVolumeScalar, scope(input), 1),
         address(kAudioDevicePropertyVolumeScalar, scope(input), 2)]
    }

    static func volume(_ device: AudioDeviceID, input: Bool) -> Float? {
        let addrs = volumeAddresses(input)
        if let v = getFloat(device, addrs[0]) { return v }
        if let v = getFloat(device, addrs[1]) { return v }
        let channels = addrs[2...].compactMap { getFloat(device, $0) }
        return channels.isEmpty ? nil : channels.reduce(0, +) / Float(channels.count)
    }

    @discardableResult
    static func setVolume(_ device: AudioDeviceID, input: Bool, _ value: Float) -> Bool {
        let v = min(1, max(0, value))
        let addrs = volumeAddresses(input)
        if setFloat(device, addrs[0], v) { return true }
        if setFloat(device, addrs[1], v) { return true }
        var any = false
        for a in addrs[2...] where setFloat(device, a, v) { any = true }
        return any
    }

    static func canSetVolume(_ device: AudioDeviceID, input: Bool) -> Bool {
        volumeAddresses(input).contains { a in
            var addr = a
            var settable: DarwinBoolean = false
            return AudioObjectHasProperty(device, &addr) && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
        }
    }

    static func isMuted(_ device: AudioDeviceID, input: Bool) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, scope(input))
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr ? v != 0 : nil
    }

    @discardableResult
    static func setMuted(_ device: AudioDeviceID, input: Bool, _ muted: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope(input))
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue else { return false }
        var v = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    static func watchedDeviceAddresses(input: Bool) -> [AudioObjectPropertyAddress] {
        volumeAddresses(input) + [address(kAudioDevicePropertyMute, scope(input))]
    }
}

/// Live state of the default output (or input) device. Listens for changes only while shown.
@MainActor
final class WAudioDevice: WSampler {
    static let output = WAudioDevice(input: false)
    static let input = WAudioDevice(input: true)

    let isInput: Bool
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false
    @Published private(set) var name = ""
    @Published private(set) var available = false
    @Published private(set) var canSetVolume = false
    /// Volume to restore when "muting" an input device that has no mute control.
    private var savedVolume: Float?

    private var device: AudioDeviceID?
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var listenedDevice: AudioDeviceID?

    private init(input: Bool) { isInput = input }

    override func begin() {
        installSystemListener()
        attachToDefaultDevice()
    }

    override func end() {
        detachDevice()
        if let block = systemListener {
            var addr = WCoreAudio.address(isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        }
        systemListener = nil
    }

    func refresh() {
        guard let device else {
            available = false
            return
        }
        available = true
        name = WCoreAudio.name(device)
        volume = WCoreAudio.volume(device, input: isInput) ?? 0
        canSetVolume = WCoreAudio.canSetVolume(device, input: isInput)
        if let m = WCoreAudio.isMuted(device, input: isInput) {
            muted = m || (savedVolume != nil && volume == 0)
        } else {
            muted = savedVolume != nil && volume == 0
        }
    }

    func setVolume(_ v: Float) {
        if device == nil { attachToDefaultDevice() }
        guard let device else { return }
        let clamped = min(1, max(0, v))
        WCoreAudio.setVolume(device, input: isInput, clamped)
        if clamped > 0, muted, WCoreAudio.isMuted(device, input: isInput) == true {
            WCoreAudio.setMuted(device, input: isInput, false)
        }
        savedVolume = nil
        refresh()
    }

    func nudge(_ delta: Float) { setVolume(volume + delta) }

    func toggleMute() {
        if device == nil { attachToDefaultDevice() }
        guard let device else { return }
        let target = !muted
        if WCoreAudio.setMuted(device, input: isInput, target) {
            if !target, let saved = savedVolume { WCoreAudio.setVolume(device, input: isInput, saved); savedVolume = nil }
        } else if target {
            // No mute control (common for built-in mics): drop the volume to 0 and remember it.
            savedVolume = max(0.05, WCoreAudio.volume(device, input: isInput) ?? 0.5)
            WCoreAudio.setVolume(device, input: isInput, 0)
        } else {
            WCoreAudio.setVolume(device, input: isInput, savedVolume ?? 0.6)
            savedVolume = nil
        }
        refresh()
        if !isActive { detachDevice() }
    }

    private func installSystemListener() {
        guard systemListener == nil else { return }
        var addr = WCoreAudio.address(isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultDevice() }
        }
        systemListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
    }

    private func attachToDefaultDevice() {
        detachDevice()
        device = WCoreAudio.defaultDevice(input: isInput)
        if let device, isActive {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            deviceListener = block
            listenedDevice = device
            for a in WCoreAudio.watchedDeviceAddresses(input: isInput) {
                var addr = a
                if AudioObjectHasProperty(device, &addr) {
                    AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, block)
                }
            }
        }
        refresh()
    }

    private func detachDevice() {
        if let d = listenedDevice, let block = deviceListener {
            for a in WCoreAudio.watchedDeviceAddresses(input: isInput) {
                var addr = a
                if AudioObjectHasProperty(d, &addr) {
                    AudioObjectRemovePropertyListenerBlock(d, &addr, DispatchQueue.main, block)
                }
            }
        }
        deviceListener = nil
        listenedDevice = nil
    }

    var symbol: String {
        if isInput { return muted ? "mic.slash.fill" : "mic.fill" }
        if muted || volume < 0.001 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

/// Draggable capsule slider that works in non-key panels.
struct WSlider: View {
    var value: Double
    var tint: Color = .accentColor
    var vertical = false
    var thickness: CGFloat = 8
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let length = vertical ? geo.size.height : geo.size.width
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Color.primary.opacity(0.13))
                    .frame(width: vertical ? thickness : nil, height: vertical ? nil : thickness)
                Capsule().fill(tint)
                    .frame(width: vertical ? thickness : max(thickness, length * value),
                           height: vertical ? max(thickness, length * value) : thickness)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: vertical ? .bottom : .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let pos = vertical ? (geo.size.height - g.location.y) : g.location.x
                onChange(min(1, max(0, pos / max(1, length))))
            })
        }
    }
}
