// Settings page for Audio Switcher: which devices show in the menu, the menu bar icon,
// and the microphone to keep when macOS switches inputs on its own.

import SwiftUI

struct AudioSettingsView: View {
    @ObservedObject var switcher: AudioSwitcher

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
                Text("macOS switches the microphone to AirPods or a headset when they connect, which also lowers their sound quality. With a microphone kept, Audio Switcher switches back to it whenever it's connected. Picking another microphone from the menu keeps that one instead.")
            }

            DeviceSection(switcher: switcher, title: "Speakers", direction: .output, devices: switcher.outputs)
            DeviceSection(switcher: switcher, title: "Microphones", direction: .input, devices: switcher.inputs)

            Section {
                Button("Open Sound Settings") { switcher.openSoundSettings() }
            }
        }
        .formStyle(.grouped)
        .onAppear { switcher.refresh() }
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
