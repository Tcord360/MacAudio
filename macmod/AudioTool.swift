// Audio Switcher as a MacMod's plug-in. Built by macmod/build_module.sh.
//
// The speakers and microphones are listed in the tool's submenu of the MacMod's menu and, by
// default, under a speaker icon of their own in the menu bar, so one click switches them.

import Cocoa
import SwiftUI
import Combine

@MainActor
@objc(MMAudioTool)
final class AudioTool: NSObject, MacModPlugin, NSMenuDelegate {
    static let id = "audio"
    let toolID = AudioTool.id
    let title = "Audio Switcher"
    let symbol = "speaker.wave.2"
    let blurb = "Pick your speaker or microphone and set each app's volume from the menu bar."
    let canStopLive = true

    private let switcher = AudioSwitcher()
    private let mixer = AppMixer()
    private var started = false
    private var statusItem: NSStatusItem?
    private var bag = Set<AnyCancellable>()

    func attach(host: MacModHost) { ModHost.host = host }

    func start() {
        guard !started else { return }
        started = true
        switcher.start()
        mixer.start()
        switcher.$showMenuBarIcon
            .receive(on: DispatchQueue.main)
            .sink { [weak self] show in self?.setStatusItem(visible: show) }
            .store(in: &bag)
        switcher.$defaultOutput
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &bag)
    }

    func stop() {
        guard started else { return }
        started = false
        bag.removeAll()
        switcher.stop()
        mixer.stop()
        setStatusItem(visible: false)
    }

    var statusText: String { started ? switcher.statusText : "Off" }
    var needsAttention: Bool { false }

    func buildMenu(_ menu: NSMenu) {
        switcher.refresh()
        fill(menu, compact: false)
    }

    func makeSettingsController() -> NSViewController {
        NSHostingController(rootView: AudioSettingsView(switcher: switcher, mixer: mixer))
    }

    // MARK: Menu bar icon

    private func setStatusItem(visible: Bool) {
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
            updateIcon()
        } else if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let name = switcher.currentOutput?.symbol(for: .output) ?? "speaker.slash"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Audio Switcher")
        image?.isTemplate = true
        button.image = image
        button.toolTip = switcher.statusText
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        switcher.refresh()
        fill(menu, compact: true)
    }

    // MARK: Menu contents

    private func fill(_ menu: NSMenu, compact: Bool) {
        addSection(menu, title: "Output", direction: .output)
        if switcher.canSetVolume { menu.addItem(volumeItem()) }
        if switcher.canMute {
            let mute = ModMenu.item("Mute", target: self, action: #selector(toggleMute))
            mute.state = switcher.isMuted ? .on : .off
            menu.addItem(mute)
        }
        menu.addItem(.separator())
        addMixer(menu)
        menu.addItem(.separator())
        addSection(menu, title: "Input", direction: .input)
        if let busy = switcher.busyBluetoothMic {
            menu.addItem(ModMenu.disabled("An app is using \(busy.name), so sound quality is low"))
            menu.addItem(ModMenu.disabled("Choose another microphone in that app"))
        }
        let protect = ModMenu.item("Keep Headphone Sound High Quality", target: self, action: #selector(toggleProtect))
        protect.state = switcher.avoidBluetoothMic ? .on : .off
        menu.addItem(protect)
        if switcher.keptInputUID != nil {
            let keep = ModMenu.item("Keep This Microphone", target: self, action: #selector(toggleKeep))
            keep.state = .on
            menu.addItem(keep)
        }
        menu.addItem(.separator())
        menu.addItem(ModMenu.item("Sound Settings…", target: self, action: #selector(openSoundSettings)))
        if compact {
            menu.addItem(ModMenu.item("Audio Switcher Settings…", target: self, action: #selector(openSettings)))
        }
    }

    private func addSection(_ menu: NSMenu, title: String, direction: AudioDirection) {
        menu.addItem(ModMenu.disabled(title))
        let list = switcher.visible(direction)
        if list.isEmpty { menu.addItem(ModMenu.disabled(direction == .output ? "No speakers" : "No microphones")) }
        let current = direction == .output ? switcher.defaultOutput : switcher.defaultInput
        for device in list {
            let lowers = direction == .input && device.isBluetooth
            let item = ModMenu.item(lowers ? "\(device.name) (lowers sound quality)" : device.name, target: self,
                                    action: direction == .output ? #selector(pickOutput(_:)) : #selector(pickInput(_:)))
            item.representedObject = device.uid
            item.state = device.id == current ? .on : .off
            item.image = NSImage(systemSymbolName: device.symbol(for: direction), accessibilityDescription: nil)
            item.indentationLevel = 1
            menu.addItem(item)
        }
    }

    private func addMixer(_ menu: NSMenu) {
        mixer.refresh()
        menu.addItem(ModMenu.disabled("Apps"))
        if let message = mixer.accessMessage {
            if mixer.access == .denied {
                menu.addItem(ModMenu.item(message + "…", target: self, action: #selector(openPrivacy)))
            } else {
                menu.addItem(ModMenu.disabled(message))
            }
        }
        if mixer.access == .hostTooOld || mixer.access == .unsupported { return }
        if mixer.mixable.isEmpty { menu.addItem(ModMenu.disabled("No apps are using sound")) }
        for app in mixer.mixable { menu.addItem(appItem(app)) }
        if !mixer.mixable.isEmpty {
            let exclude = NSMenuItem(title: "Exclude an App", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for app in mixer.mixable {
                let item = ModMenu.item(app.name, target: self, action: #selector(excludeApp(_:)))
                item.representedObject = app.id
                sub.addItem(item)
            }
            exclude.submenu = sub
            menu.addItem(exclude)
        }
    }

    private func appItem(_ app: MixerApp) -> NSMenuItem {
        let icon = NSImageView(image: NSRunningApplication.runningApplications(withBundleIdentifier: app.id).first?.icon
                               ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: app.name)
        name.font = .menuFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let slider = NSSlider(value: mixer.volume(of: app.id), minValue: 0, maxValue: 1,
                              target: self, action: #selector(appVolumeChanged(_:)))
        slider.isContinuous = true
        slider.controlSize = .small
        slider.identifier = NSUserInterfaceItemIdentifier(app.id)
        let stack = NSStackView(views: [icon, name, slider])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 20, bottom: 3, right: 14)
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            name.widthAnchor.constraint(equalToConstant: 100),
        ])
        let item = NSMenuItem()
        item.view = stack
        return item
    }

    private func volumeItem() -> NSMenuItem {
        let slider = NSSlider(value: Double(switcher.volume), minValue: 0, maxValue: 1,
                              target: self, action: #selector(volumeChanged(_:)))
        slider.isContinuous = true
        slider.controlSize = .small
        let low = NSImageView(image: NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: nil) ?? NSImage())
        let high = NSImageView(image: NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil) ?? NSImage())
        for v in [low, high] { v.contentTintColor = .secondaryLabelColor; v.symbolConfiguration = .init(scale: .small) }
        let stack = NSStackView(views: [low, slider, high])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 4, right: 14)
        stack.frame = NSRect(x: 0, y: 0, width: 240, height: 26)
        let item = NSMenuItem()
        item.view = stack
        return item
    }

    private func device(_ sender: NSMenuItem) -> AudioDevice? {
        guard let uid = sender.representedObject as? String else { return nil }
        return switcher.devices.first { $0.uid == uid }
    }

    @objc private func pickOutput(_ sender: NSMenuItem) {
        if let d = device(sender) { switcher.use(d, as: .output); updateIcon() }
    }
    @objc private func pickInput(_ sender: NSMenuItem) {
        if let d = device(sender) { switcher.use(d, as: .input) }
    }
    @objc private func volumeChanged(_ sender: NSSlider) { switcher.volume = sender.floatValue }
    @objc private func appVolumeChanged(_ sender: NSSlider) {
        if let id = sender.identifier?.rawValue { mixer.setVolume(sender.doubleValue, of: id) }
    }
    @objc private func excludeApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        mixer.setExcluded(id, name: sender.title, true)
    }
    @objc private func openPrivacy() { mixer.openPrivacySettings() }
    @objc private func toggleMute() { switcher.isMuted.toggle() }
    @objc private func toggleProtect() { switcher.avoidBluetoothMic.toggle() }
    @objc private func toggleKeep() { switcher.keptInputUID = nil }
    @objc private func openSoundSettings() { switcher.openSoundSettings() }
    @objc private func openSettings() { ModHost.openSettings(Self.id) }
}
