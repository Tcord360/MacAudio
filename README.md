# Audio Switcher (MacMod's tool)

A tool for [MacMod's](https://github.com/Tcord360/MacMods) that lets you pick your speaker or microphone from the menu bar, without opening System Settings.

- A speaker icon in the menu bar (can be turned off) lists every speaker and microphone. Click one to use it. The same list is in Audio Switcher's submenu of the MacMod's menu.
- The icon shows how the current speaker is connected: built-in, Bluetooth headphones, AirPlay, or a display.
- A volume slider and Mute for the current speaker.
- Alerts and sound effects move to the chosen speaker too (can be turned off).
- **Keep this microphone**: macOS switches to the AirPods or headset microphone when they connect, which also drops their sound quality. With a microphone kept, Audio Switcher switches back to it whenever it's connected.
- Hide devices you never use (per speaker or microphone). The one in use is always shown.

The list updates by itself when headphones, AirPods or displays are connected or taken away.

## Building

`macmod/build_module.sh` builds `build/macmod/AudioSwitcher.macmod.zip` and `module.json`. On every push to `main`, GitHub Actions builds it and publishes both to the `macmod` release, where MacMod's picks it up.
