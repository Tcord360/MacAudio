# Audio Switcher (MacMod's tool)

A tool for [MacMod's](https://github.com/Tcord360/MacMods) that lets you pick your speaker or microphone from the menu bar, without opening System Settings.

- A speaker icon in the menu bar (can be turned off) lists every speaker and microphone. Click one to use it. The same list is in Audio Switcher's submenu of the MacMod's menu.
- The icon shows how the current speaker is connected: built-in, Bluetooth headphones, AirPlay, or a display.
- A volume slider and Mute for the current speaker.
- **App volumes** (macOS 14.2+): a slider for each app that uses sound, in the speaker icon's menu and in Settings. Exclude apps you want left alone. The first change asks for System Audio Recording permission, which macOS requires to adjust another app's sound; nothing is recorded.
- Alerts and sound effects move to the chosen speaker too (can be turned off).
- **Keep headphone sound high quality** (on by default): Bluetooth headphones drop to call quality while their own microphone is in use. When macOS switches the input to them, Audio Switcher switches it to the Mac's built-in or a wired microphone. Picking the headphones' microphone from the menu still works. The menu warns when an app has opened the headphones' microphone itself.
- **Keep this microphone**: with a microphone kept, Audio Switcher switches back to it whenever it's connected.
- Hide devices you never use (per speaker or microphone). The one in use is always shown.

The list updates by itself when headphones, AirPods or displays are connected or taken away.

## Building

`macmod/build_module.sh` builds `build/macmod/AudioSwitcher.macmod.zip` and `module.json`. On every push to `main`, GitHub Actions builds it and publishes both to the `macmod` release, where MacMod's picks it up.
