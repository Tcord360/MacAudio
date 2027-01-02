// App Mixer: a volume slider for every app that plays sound.
//
// macOS has no per-app volume, so an app that is turned down is "tapped" (Core Audio process
// taps, macOS 14.2+): its own sound is muted and played again, quieter, on the default speaker
// through a private aggregate device. Apps at 100% and excluded apps are never touched, and
// every tap disappears when the tool stops or MacMod's quits, so the sound just goes back.

import AppKit
import CoreAudio

struct MixerApp: Identifiable, Equatable {
    let id: String          // bundle identifier (or executable name)
    let name: String
    let processes: [AudioObjectID]
    let playing: Bool
    static func == (a: MixerApp, b: MixerApp) -> Bool {
        a.id == b.id && a.name == b.name && a.processes == b.processes && a.playing == b.playing
    }
}

enum MixerAccess { case granted, notAsked, denied, hostTooOld, unsupported }

@MainActor
final class AppMixer: ObservableObject {
    /// Apps that have audio open now, excluded ones included.
    @Published private(set) var apps: [MixerApp] = []
    /// Volume per app, 0...1. Only apps below 100% are stored.
    @Published private(set) var volumes: [String: Double] =
        AudioPrefs.store.dictionary(forKey: "appVolumes") as? [String: Double] ?? [:]
    /// Excluded apps: identifier to name.
    @Published private(set) var excluded: [String: String] =
        AudioPrefs.store.dictionary(forKey: "excludedApps") as? [String: String] ?? [:]
    @Published private(set) var access: MixerAccess = .notAsked

    private var taps: [String: AnyObject] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var running = false
    private var timer: Timer?
    private var listener: AudioObjectPropertyListenerBlock?
    private var watched: [(AudioObjectID, AudioObjectPropertySelector)] = []

    var mixable: [MixerApp] { apps.filter { excluded[$0.id] == nil } }

    func volume(of id: String) -> Double { volumes[id] ?? 1 }

    func setVolume(_ value: Double, of id: String) {
        let v = min(max(value, 0), 1)
        if v > 0.99 { volumes[id] = nil } else { volumes[id] = v }
        AudioPrefs.store.set(volumes, forKey: "appVolumes")
        if v <= 0.99, access == .notAsked { requestAccess() }
        apply()
    }

    func setExcluded(_ id: String, name: String, _ exclude: Bool) {
        excluded[id] = exclude ? name : nil
        AudioPrefs.store.set(excluded, forKey: "excludedApps")
        apply()
    }

    // MARK: Running

    func start() {
        guard !running else { return }
        running = true
        guard #available(macOS 14.2, *) else { access = .unsupported; return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        listener = block
        watch(CA.system, kAudioHardwarePropertyProcessObjectList)
        watch(CA.system, kAudioHardwarePropertyDefaultOutputDevice)
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        if let block = listener {
            for (object, selector) in watched {
                var addr = CA.address(selector)
                AudioObjectRemovePropertyListenerBlock(object, &addr, DispatchQueue.main, block)
            }
        }
        watched = []
        listener = nil
        taps = [:]
        apps = []
    }

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        guard let block = listener, !watched.contains(where: { $0.0 == object && $0.1 == selector }) else { return }
        var addr = CA.address(selector)
        if AudioObjectAddPropertyListenerBlock(object, &addr, DispatchQueue.main, block) == noErr {
            watched.append((object, selector))
        }
    }

    func refresh() {
        guard running, #available(macOS 14.2, *) else { return }
        access = AudioCaptureAccess.current
        let found = AudioProcesses.apps()
        // React at once when an app starts playing, and forget processes that are gone.
        let alive = Set(found.flatMap(\.processes))
        watched.removeAll { $0.0 != CA.system && !alive.contains($0.0) }
        alive.forEach { watch($0, kAudioProcessPropertyIsRunningOutput) }
        for app in found where app.playing { lastPlayed[app.id] = Date() }
        if found != apps { apps = found }
        apply()
    }

    /// Makes the taps match the volumes: one for each playing app that is turned down.
    private func apply() {
        guard running, #available(macOS 14.2, *) else { return }
        guard access == .granted,
              let output = CA.string(CA.get(CA.system, kAudioHardwarePropertyDefaultOutputDevice,
                                            fallback: AudioObjectID(0)), kAudioDevicePropertyDeviceUID)
        else { taps = [:]; return }

        var wanted: [String: MixerApp] = [:]
        for app in mixable where volumes[app.id] != nil {
            // Kept a little after the sound stops, so pauses don't rebuild the tap each time.
            if app.playing || -(lastPlayed[app.id]?.timeIntervalSinceNow ?? -.infinity) < 15 { wanted[app.id] = app }
        }
        for id in taps.keys where wanted[id] == nil { taps[id] = nil }
        for (id, app) in wanted {
            let gain = Float(volume(of: id))
            if let tap = taps[id] as? ProcessTap, tap.processes == app.processes, tap.outputUID == output {
                tap.gain = gain * gain
            } else {
                taps[id] = nil
                // The square makes the slider feel even: half way sounds about half as loud.
                taps[id] = ProcessTap(processes: app.processes, outputUID: output, gain: gain * gain)
            }
        }
    }

    // MARK: Permission

    func requestAccess() {
        AudioCaptureAccess.request { [weak self] in self?.refresh() }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    var accessMessage: String? {
        switch access {
        case .granted: return nil
        case .notAsked: return "Move a slider to allow System Audio Recording"
        case .denied: return "Allow MacMod's under System Audio Recording"
        case .hostTooOld: return "Update MacMod's to change app volumes"
        case .unsupported: return "App volumes need macOS 14.2 or later"
        }
    }
}

/// The "System Audio Recording" permission taps need. Without it a tap delivers silence while
/// still muting the app, so nothing is tapped until it is granted. macOS has no public way to
/// ask about it, hence the two TCC calls.
@MainActor
enum AudioCaptureAccess {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static var current: MixerAccess {
        // The text macOS shows in its prompt has to be in MacMod's own Info.plist.
        guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil else { return .hostTooOld }
        guard let tcc, let symbol = dlsym(tcc, "TCCAccessPreflight") else { return .denied }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notAsked
        }
    }

    static func request(_ done: @escaping @MainActor () -> Void) {
        guard current == .notAsked, let tcc, let symbol = dlsym(tcc, "TCCAccessRequest") else { return }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
    }
}

/// The processes Core Audio knows about, grouped by the app they belong to.
@MainActor
enum AudioProcesses {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = {
        // Browsers and others play sound from helper processes; this names the app behind them.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Responsible.self)
    }()

    @available(macOS 14.2, *)
    static func apps() -> [MixerApp] {
        var addr = CA.address(kAudioHardwarePropertyProcessObjectList)
        var size = UInt32(CA.size(CA.system, kAudioHardwarePropertyProcessObjectList))
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !ids.isEmpty, ids.withUnsafeMutableBufferPointer({
            AudioObjectGetPropertyData(CA.system, &addr, 0, nil, &size, $0.baseAddress!)
        }) == noErr else { return [] }

        var groups: [String: (name: String, processes: [AudioObjectID], playing: Bool)] = [:]
        let own = ProcessInfo.processInfo.processIdentifier
        for object in ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            let pid = CA.get(object, kAudioProcessPropertyPID, fallback: pid_t(0))
            guard pid > 0, pid != own else { continue }
            let parent = responsible?(pid) ?? pid
            // Never tap MacMod's itself: it plays the other apps' sound again.
            guard parent != own,
                  let app = NSRunningApplication(processIdentifier: parent > 0 ? parent : pid),
                  app.activationPolicy != .prohibited,
                  let id = app.bundleIdentifier ?? app.executableURL?.lastPathComponent else { continue }
            var group = groups[id] ?? (app.localizedName ?? id, [], false)
            group.processes.append(object)
            if CA.get(object, kAudioProcessPropertyIsRunningOutput, fallback: UInt32(0)) != 0 { group.playing = true }
            groups[id] = group
        }
        return groups.map { MixerApp(id: $0.key, name: $0.value.name, processes: $0.value.processes.sorted(), playing: $0.value.playing) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Mutes some processes and plays their sound again on one output, scaled by `gain`.
/// Not tied to the main actor: the audio callback runs on its own thread.
@available(macOS 14.2, *)
final class ProcessTap {
    let processes: [AudioObjectID]
    let outputUID: String
    private let level = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var tapID = AudioObjectID(0)
    private var aggregateID = AudioObjectID(0)
    private var ioProc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.tcord360.macmods.audio.tap", qos: .userInteractive)

    var gain: Float {
        get { level.pointee }
        set { level.pointee = newValue }
    }

    init?(processes: [AudioObjectID], outputUID: String, gain: Float) {
        self.processes = processes
        self.outputUID = outputUID
        level.initialize(to: gain)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "MacMod's App Mixer"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return nil }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MacMod's App Mixer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                              kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else { return nil }

        let level = self.level
        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, queue) { _, input, _, output, _ in
            ProcessTap.render(input, output, level.pointee)
        }
        guard status == noErr, AudioDeviceStart(aggregateID, ioProc) == noErr else { return nil }
    }

    /// Copies the tap's stereo sound to the first two output channels.
    private static func render(_ input: UnsafePointer<AudioBufferList>,
                               _ output: UnsafeMutablePointer<AudioBufferList>, _ gain: Float) {
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        // The tap's stream comes after any input streams of the output device itself.
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard inputs.count > 0 else { return }
        let source = inputs[inputs.count - 1]
        let inChannels = Int(source.mNumberChannels)
        guard inChannels > 0, let samples = source.mData?.assumingMemoryBound(to: Float32.self) else { return }
        let inFrames = Int(source.mDataByteSize) / (MemoryLayout<Float32>.size * inChannels)

        let totalChannels = outputs.reduce(0) { $0 + Int($1.mNumberChannels) }
        var channel = 0
        for buffer in outputs {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let out = buffer.mData?.assumingMemoryBound(to: Float32.self) else { channel += count; continue }
            let frames = min(inFrames, Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * count))
            for c in 0..<count where channel + c < 2 {
                let side = min(channel + c, inChannels - 1)
                for f in 0..<frames {
                    var value = samples[f * inChannels + side]
                    // A mono speaker gets both sides.
                    if totalChannels == 1, inChannels > 1 { value = (value + samples[f * inChannels + 1]) / 2 }
                    out[f * count + c] = value * gain
                }
            }
            channel += count
        }
    }

    deinit {
        if aggregateID != 0 {
            if let ioProc {
                AudioDeviceStop(aggregateID, ioProc)
                AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
        // Let a callback that is still running finish before the level goes away.
        let level = self.level
        queue.async { level.deallocate() }
    }
}
