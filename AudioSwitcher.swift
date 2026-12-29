// Audio Switcher: lists the Mac's speakers and microphones and makes one the default with a click.
//
// Everything goes through Core Audio's system object: the device list, the default output and
// input device, and the output volume. A listener keeps the list current when headphones,
// AirPods or a display are plugged in or taken away. Optionally a microphone can be "kept":
// when macOS switches the input on its own (it does when AirPods connect), it is switched back.

import Foundation
import CoreAudio
import AudioToolbox
import AppKit

struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let hasOutput: Bool
    let hasInput: Bool
    let transport: UInt32

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// SF Symbol that fits how the device is connected.
    func symbol(for direction: AudioDirection) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return direction == .output ? "headphones" : "mic"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        default: return direction == .output ? "speaker.wave.2" : "mic"
        }
    }
}

enum AudioDirection { case output, input }

enum AudioPrefs {
    static let store = UserDefaults(suiteName: "com.tcord360.macmods.audio") ?? .standard

    static var hidden: Set<String> {
        get { Set(store.stringArray(forKey: "hidden") ?? []) }
        set { store.set(Array(newValue).sorted(), forKey: "hidden") }
    }
    static var showMenuBarIcon: Bool {
        get { store.object(forKey: "showMenuBarIcon") as? Bool ?? true }
        set { store.set(newValue, forKey: "showMenuBarIcon") }
    }
    static var moveSystemSounds: Bool {
        get { store.object(forKey: "moveSystemSounds") as? Bool ?? true }
        set { store.set(newValue, forKey: "moveSystemSounds") }
    }
    static var avoidBluetoothMic: Bool {
        get { store.object(forKey: "avoidBluetoothMic") as? Bool ?? true }
        set { store.set(newValue, forKey: "avoidBluetoothMic") }
    }
    static var keptInputUID: String? {
        get { store.string(forKey: "keptInputUID") }
        set { store.set(newValue, forKey: "keptInputUID") }
    }
}

/// Small typed wrappers around AudioObjectGetPropertyData.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, fallback: T) -> T {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(object, &addr) else { return fallback }
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? value : fallback
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ newValue: T) -> Bool {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(object, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(object, &addr, &settable) == noErr, settable.boolValue else { return false }
        var value = newValue
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        return status == noErr
    }

    static func isSettable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope) -> Bool {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(object, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &addr, &settable) == noErr && settable.boolValue
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// Byte size of a variable-length property (0 when the device doesn't have it).
    static func size(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Int {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr else { return 0 }
        return Int(size)
    }

    static func deviceIDs() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size = UInt32(self.size(system, kAudioHardwarePropertyDevices))
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        let status = ids.withUnsafeMutableBufferPointer {
            AudioObjectGetPropertyData(system, &addr, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr ? Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size)) : []
    }

    /// A device plays or records when it has at least one stream in that direction.
    static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        size(device, kAudioDevicePropertyStreams, scope: scope) >= MemoryLayout<AudioStreamID>.size
    }
}

@MainActor
final class AudioSwitcher: ObservableObject {
    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var defaultOutput: AudioObjectID = 0
    @Published private(set) var defaultInput: AudioObjectID = 0

    @Published var hidden: Set<String> = AudioPrefs.hidden {
        didSet { AudioPrefs.hidden = hidden }
    }
    @Published var showMenuBarIcon: Bool = AudioPrefs.showMenuBarIcon {
        didSet { AudioPrefs.showMenuBarIcon = showMenuBarIcon }
    }
    /// Also move alerts and sound effects to the chosen speaker.
    @Published var moveSystemSounds: Bool = AudioPrefs.moveSystemSounds {
        didSet {
            AudioPrefs.moveSystemSounds = moveSystemSounds
            if moveSystemSounds, defaultOutput != 0 {
                CA.set(CA.system, kAudioHardwarePropertyDefaultSystemOutputDevice, defaultOutput)
            }
        }
    }
    /// The microphone to switch back to when macOS picks another one by itself.
    @Published var keptInputUID: String? = AudioPrefs.keptInputUID {
        didSet { AudioPrefs.keptInputUID = keptInputUID; enforceInput() }
    }
    /// Keep the microphone off Bluetooth headphones, so they stay in high-quality playback.
    /// Using a Bluetooth mic puts the whole headset into call mode, which no app can prevent.
    @Published var avoidBluetoothMic: Bool = AudioPrefs.avoidBluetoothMic {
        didSet {
            AudioPrefs.avoidBluetoothMic = avoidBluetoothMic
            allowedBluetoothUID = nil
            enforceInput()
        }
    }
    /// A Bluetooth mic the user picked by hand; left alone until it disconnects.
    private var allowedBluetoothUID: String?

    private var listener: AudioObjectPropertyListenerBlock?
    private let watched: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice,
    ]

    init() { refresh() }

    var outputs: [AudioDevice] { devices.filter(\.hasOutput) }
    var inputs: [AudioDevice] { devices.filter(\.hasInput) }
    var currentOutput: AudioDevice? { devices.first { $0.id == defaultOutput } }
    var currentInput: AudioDevice? { devices.first { $0.id == defaultInput } }

    func visible(_ direction: AudioDirection) -> [AudioDevice] {
        let list = direction == .output ? outputs : inputs
        let current = direction == .output ? defaultOutput : defaultInput
        // The device in use is always shown, even when hidden, so the menu never lies.
        return list.filter { !hidden.contains(key($0, direction)) || $0.id == current }
    }

    /// Hiding is per direction: a headset's speaker can be hidden while its microphone stays.
    func key(_ device: AudioDevice, _ direction: AudioDirection) -> String {
        (direction == .output ? "out:" : "in:") + device.uid
    }

    func isHidden(_ device: AudioDevice, _ direction: AudioDirection) -> Bool {
        hidden.contains(key(device, direction))
    }

    func setHidden(_ device: AudioDevice, _ direction: AudioDirection, _ hide: Bool) {
        if hide { hidden.insert(key(device, direction)) } else { hidden.remove(key(device, direction)) }
    }

    // MARK: Listening

    func start() {
        guard listener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        listener = block
        for selector in watched {
            var addr = CA.address(selector)
            AudioObjectAddPropertyListenerBlock(CA.system, &addr, DispatchQueue.main, block)
        }
        refresh()
    }

    func stop() {
        guard let block = listener else { return }
        for selector in watched {
            var addr = CA.address(selector)
            AudioObjectRemovePropertyListenerBlock(CA.system, &addr, DispatchQueue.main, block)
        }
        listener = nil
    }

    func refresh() {
        devices = CA.deviceIDs().compactMap { id in
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
                  let name = CA.string(id, kAudioObjectPropertyName),
                  !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            let out = CA.hasStreams(id, kAudioObjectPropertyScopeOutput)
            let inp = CA.hasStreams(id, kAudioObjectPropertyScopeInput)
            guard out || inp else { return nil }
            return AudioDevice(id: id, uid: uid, name: name, hasOutput: out, hasInput: inp,
                               transport: CA.get(id, kAudioDevicePropertyTransportType, fallback: UInt32(0)))
        }
        defaultOutput = CA.get(CA.system, kAudioHardwarePropertyDefaultOutputDevice, fallback: AudioObjectID(0))
        defaultInput = CA.get(CA.system, kAudioHardwarePropertyDefaultInputDevice, fallback: AudioObjectID(0))
        if let uid = allowedBluetoothUID, !inputs.contains(where: { $0.uid == uid }) { allowedBluetoothUID = nil }
        enforceInput()
    }

    private func enforceInput() {
        // Only while the tool is on: a switched-off tool never changes the microphone.
        guard listener != nil, let target = wantedInput, target.id != defaultInput else { return }
        if CA.set(CA.system, kAudioHardwarePropertyDefaultInputDevice, target.id) { defaultInput = target.id }
    }

    /// The microphone to switch to now, or nil to leave the current one.
    private var wantedInput: AudioDevice? {
        if let uid = keptInputUID, let kept = inputs.first(where: { $0.uid == uid }) { return kept }
        guard avoidBluetoothMic, let current = currentInput, current.isBluetooth,
              current.uid != allowedBluetoothUID else { return nil }
        return fallbackInput
    }

    /// The best microphone that leaves Bluetooth headphones alone: the Mac's own, else a USB or
    /// other wired one. Virtual devices and iPhone microphones are never picked automatically.
    var fallbackInput: AudioDevice? {
        let wired: [UInt32] = [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
                               kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeDisplayPort,
                               kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeFireWire,
                               kAudioDeviceTransportTypePCI]
        for transport in wired {
            if let device = inputs.first(where: { $0.transport == transport }) { return device }
        }
        return nil
    }

    /// A Bluetooth mic some app has open right now, even if it isn't the default one. Apps such as
    /// Zoom or Discord can pick a microphone themselves, which lowers the headset's sound.
    var busyBluetoothMic: AudioDevice? {
        inputs.first {
            // A device with both directions counts as running while it only plays, so skip those.
            $0.isBluetooth && !$0.hasOutput
                && CA.get($0.id, kAudioDevicePropertyDeviceIsRunningSomewhere, fallback: UInt32(0)) != 0
        }
    }

    // MARK: Switching

    func use(_ device: AudioDevice, as direction: AudioDirection) {
        switch direction {
        case .output:
            CA.set(CA.system, kAudioHardwarePropertyDefaultOutputDevice, device.id)
            if moveSystemSounds {
                CA.set(CA.system, kAudioHardwarePropertyDefaultSystemOutputDevice, device.id)
            }
        case .input:
            // Picking a microphone by hand is what the user wants now, even a Bluetooth one.
            allowedBluetoothUID = device.isBluetooth ? device.uid : nil
            if keptInputUID != nil, keptInputUID != device.uid { keptInputUID = device.uid }
            CA.set(CA.system, kAudioHardwarePropertyDefaultInputDevice, device.id)
        }
        refresh()
    }

    // MARK: Volume (of the current speaker)

    var canSetVolume: Bool {
        defaultOutput != 0 && CA.isSettable(defaultOutput, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                            scope: kAudioObjectPropertyScopeOutput)
    }

    var volume: Float {
        get {
            CA.get(defaultOutput, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                   scope: kAudioObjectPropertyScopeOutput, fallback: Float32(0))
        }
        set {
            CA.set(defaultOutput, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                   scope: kAudioObjectPropertyScopeOutput, Float32(min(max(newValue, 0), 1)))
            if newValue > 0, isMuted { isMuted = false }
        }
    }

    var canMute: Bool {
        defaultOutput != 0 && CA.isSettable(defaultOutput, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
    }

    var isMuted: Bool {
        get { CA.get(defaultOutput, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, fallback: UInt32(0)) != 0 }
        set { CA.set(defaultOutput, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, UInt32(newValue ? 1 : 0)) }
    }

    var statusText: String {
        let out = currentOutput?.name ?? "No speaker"
        guard let inp = currentInput?.name else { return out }
        return "\(out) · \(inp)"
    }

    func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
