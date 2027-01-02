// Settings page for Audio Switcher: which devices show in the menu, the menu bar icon,
// and the microphone to keep when macOS switches inputs on its own.

import SwiftUI
import UniformTypeIdentifiers

struct AudioSettingsView: View {
    @ObservedObject var switcher: AudioSwitcher
    @ObservedObject var mixer: AppMixer

    var body: some View {
        Form {
            Section {
                LabeledContent("Speaker", value: switcher.currentOutput?.name ?? "None")
                LabeledContent("Microphone", value: switcher.currentInput?.name ?? "None")
                Toggle("Show a speaker icon in the menu bar", isOn: $switcher.showMenuBarIcon)
                Toggle("Play alerts and sound effects on the chosen speaker", isOn: $switcher.moveSystemSounds)
            } footer: {
                Text("The speakers and microphones are also in Audio Switcher's submenu of the MacMod's menu.")
            }

            Section {
                Toggle("Keep headphone sound high quality", isOn: $switcher.avoidBluetoothMic)
                if let busy = switcher.busyBluetoothMic {
                    Label("An app is using \(busy.name). Choose another microphone in that app.",
                          systemImage: "exclamationmark.triangle")
                }
                if switcher.avoidBluetoothMic && switcher.fallbackInput == nil {
                    Text("No built-in or wired microphone is connected, so there is nothing to switch to.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Bluetooth headphones drop to phone-call quality while their own microphone is in use, and no app can prevent that. With this on, the headphones keep playing and your Mac's built-in or a wired microphone records instead. To use the headphones' microphone anyway, pick it from the menu.")
            }

            Section {
                Picker("Keep this microphone", selection: $switcher.keptInputUID) {
                    Text("Off").tag(String?.none)
                    ForEach(switcher.inputs) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                    if let uid = switcher.keptInputUID, !switcher.inputs.contains(where: { $0.uid == uid }) {
                        Text("Not connected").tag(String?.some(uid))
                    }
                }
            } footer: {
                Text("With a microphone kept, Audio Switcher switches back to it whenever it's connected. Picking another microphone from the menu keeps that one instead.")
            }

            MixerSection(mixer: mixer)

            DeviceSection(switcher: switcher, title: "Speakers", direction: .output, devices: switcher.outputs)
            DeviceSection(switcher: switcher, title: "Microphones", direction: .input, devices: switcher.inputs)

            Section {
                Button("Open Sound Settings") { switcher.openSoundSettings() }
            }
        }
        .formStyle(.grouped)
        .onAppear { switcher.refresh(); mixer.refresh() }
    }
}

private struct MixerSection: View {
    @ObservedObject var mixer: AppMixer

    /// Apps using sound now, plus excluded ones that aren't.
    private var rows: [(id: String, name: String)] {
        let open = mixer.apps.map { (id: $0.id, name: $0.name) }
        let closed = mixer.excluded.filter { e in !open.contains { $0.id == e.key } }
            .map { (id: $0.key, name: $0.value) }.sorted { $0.name < $1.name }
        return open + closed
    }

    var body: some View {
        Section {
            if let message = mixer.accessMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                if mixer.access == .denied { Button("Open Privacy Settings") { mixer.openPrivacySettings() } }
                if mixer.access == .notAsked { Button("Allow…") { mixer.requestAccess() } }
            }
            ForEach(rows, id: \.id) { app in
                let excluded = mixer.excluded[app.id] != nil
                HStack {
                    Text(app.name).frame(width: 140, alignment: .leading).lineLimit(1)
                    Slider(value: Binding(get: { mixer.volume(of: app.id) },
                                          set: { mixer.setVolume($0, of: app.id) }), in: 0...1)
                        .labelsHidden()
                        .disabled(excluded)
                    Toggle("Exclude", isOn: Binding(get: { excluded },
                                                    set: { mixer.setExcluded(app.id, name: app.name, $0) }))
                }
            }
            Button("Exclude Another App…") { pickApp() }
        } header: {
            Text("App volumes")
        } footer: {
            Text("The sliders are also in the speaker menu in the menu bar. Excluded apps are left out of the mixer and their sound is never touched.")
        }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        mixer.setExcluded(id, name: url.deletingPathExtension().lastPathComponent, true)
    }
}

private struct DeviceSection: View {
    @ObservedObject var switcher: AudioSwitcher
    let title: String
    let direction: AudioDirection
    let devices: [AudioDevice]

    var body: some View {
        Section {
            if devices.isEmpty {
                Text("None connected").foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                let current = (direction == .output ? switcher.defaultOutput : switcher.defaultInput) == device.id
                HStack {
                    Image(systemName: device.symbol(for: direction)).frame(width: 20)
                    Text(device.name)
                    if current { Text("In use").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if !current { Button("Use") { switcher.use(device, as: direction) } }
                    Toggle("Show in menu", isOn: Binding(
                        get: { !switcher.isHidden(device, direction) },
                        set: { switcher.setHidden(device, direction, !$0) }))
                        .labelsHidden()
                        .help("Show in menu")
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text("Switch off devices you never use to keep them out of the menu. The one in use is always shown.")
        }
    }
}
