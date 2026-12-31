# Jarvis Hand Control

<div align="center">

**Turn macOS into a hands-free control surface.**

Use voice, hand gestures, eye tracking, or head movement to move the cursor and control apps on your Mac.

[Features](#-what-you-can-do) · [Quick start](#-quick-start) · [Controls](#%EF%B8%8F-controls) · [Calibration](#-calibration) · [How it works](#-how-it-works) · [Contributing](#-contributing)

</div>

> ⚠️ **Prototype notice:** Jarvis is experimental and recent features are still being tested. Accuracy depends on camera quality, lighting, and posture. System control requires explicit macOS permissions.

## 🔮 Talk to Jarvis

Say "Hey Jarvis" and an animated orb appears in the corner. Ask in the same breath or after he answers "Yes?": the weather ("what's the weather in London"), the time or date, a timer ("set a timer for 5 minutes"), "open Safari", a general question (answered by Claude if you add an API key, otherwise by the on-device Apple model), or "hand gestures", "eye tracking" or "head control". You can drag the orb, or click it to talk. Weather comes from Open-Meteo, so the city name is sent to that service.

### Online answers (optional)

Create a key in the [Anthropic Console](https://console.anthropic.com), copy it, then choose **Mai multe → Cheie API Claude…** in the panel. The key is stored in the macOS Keychain. API use is billed to your account, including web searches. When a key is set, general questions and recent conversation turns are sent to Anthropic.

## 🖥️ Displays

Display 1 is the main display; the others are numbered left to right and detected when you give a command. Say "Hey Jarvis, show displays", "move Safari from display one to display two", "move this to display two" or "set display two as main". The panel has the same options.

## 📊 Briefings

Ask "tell me about …", "who is …" or "explain …". Jarvis answers "For you, sir", builds an on-screen briefing with cards and pictures, narrates them one by one and asks what to explore next. With an API key Claude writes the script; without one, text and images come from Wikipedia. Say "close" or press the button to dismiss it.

## Why Jarvis?

Jarvis is a native macOS experiment that combines several Apple frameworks into one interactive assistant:

- **Say the wake word** — start with "Hey Jarvis".
- **Choose a control mode** — hands, eyes, or head.
- **Control the system** — move, click, drag, resize, scroll, launch apps, and dictate.
- **Tune it to you** — calibrations are saved and build up over time.
- **Keep it local** — the app's code sends no tracking data over the network.

## ✨ What you can do

| Mode | The experience |
|---|---|
| 🖐️ **Hand gestures** | Move, one-hand click, drag, resize, scroll, snap windows, switch tabs, adjust volume, draw commands |
| 👁️ **Eye tracking** | Gaze pointing, blink to click, gaze magnifier, quick drift correction, position profiles |
| 🙂 **Head control** | Head pointer with fine and fast movement, long blink to click |
| 🗣️ **Voice control** | Wake Jarvis, pick modes, open apps, type text, run custom commands |
| 🎛️ **Menu bar panel** | Three mode buttons, calibration, feature toggles, setup guide, help overlay, diagnostics |

### Smart features

- **Lost thread** shows, when you return, the window you were in, what you said just before leaving, and your note.
- **Magnetic cursor** snaps to nearby buttons, links, and fields.
- **Precision mode** slows the pointer for small targets.
- **Multi-monitor support** for pointing and window dragging.
- **Privacy shield** blurs the screens when a second face appears.
- **Media pause** pauses playback when you look away.
- **Quiet mode** mutes sound, by voice or with a finger on your lips.
- **Window memory** saves and restores layouts and finds where you left off.
- **Video profile** turns tab swipes into arrow keys in video players and YouTube.
- **Automatic pause** after a minute with nobody in front of the camera.
- **On-screen indicator** showing the active mode and last action.

## 🚀 Quick start

### Requirements

- macOS 27.3 or later (the project's deployment target)
- Xcode 27.3 or later
- Camera and microphone
- An Apple ID or local signing identity

### Clone and open

```bash
git clone https://github.com/ravisantul/Jarvis_Hand_Controls.git
cd Jarvis_Hand_Controls
open Jarvis_Hand_Control.xcodeproj
```

In Xcode:

1. Select the `Jarvis_Hand_Control` scheme.
2. Choose **My Mac** as the destination.
3. Open **Signing & Capabilities** and select your development team.
4. Build and run with **⌘R**.

Jarvis lives in the menu bar and has no Dock icon. A setup guide opens on first launch.

## 🔐 Permissions

| Permission | Needed for |
|---|---|
| Camera | Hand, eye, and head tracking |
| Microphone | Wake word and voice commands |
| Speech Recognition | Converting speech to text |
| System & App Protection Override | Moving the cursor, clicking, typing, controlling windows |
| Screen Recording | The gaze magnifier only |

To grant control, open **System Settings → Privacy & Security → System & App Protection Override**, click **+**, add the built app, and choose **Override System Protections**. This gives the app full control of your Mac, so only do it for code you trust. Relaunch Jarvis afterwards.

## 🕹️ Controls

### Voice

Commands are in English. Romanian can be selected from the panel for the core commands.

| Say | Action |
|---|---|
| "Hey Jarvis …" | Talk to the assistant |
| "Hand gestures" / "Eye tracking" / "Head control" | Start a mode |
| "Stop Jarvis" or "Exit" | Return to idle |
| "Help" | Show or hide the gestures of the current mode |
| "Open Safari" | Open an application |
| "Type hello world" | Type text at the cursor |
| "This" … "There" | Pick up a window and move it |
| "Precision" / "Magnifier" | Toggle precision mode or the magnifier |
| "Faster" / "Slower" | Change head control speed |
| "Yes" | Confirm quitting an app |
| "Work mode" | Example custom command, editable in `commands.json` |

### Features by voice

| Say | Action |
|---|---|
| "Calibrate" | Calibrate the current mode |
| "Quick check" | 5-point eye drift correction |
| "Save profile" | Save eye calibration for the current sitting position |
| "Calibrate gestures" | Measure your own pinch and fist |
| "Comfort zone" | Map four comfortable hand corners to the screens |
| "Privacy" / "Privacy off" | Privacy shield |
| "Media pause" / "Media pause off" | Pause media when you look away |
| "Quiet mode" | Mute, and run a Shortcut named `Jarvis DND` if present |
| "Save layout" / "Restore layout" | Window positions |
| "Where was I" | Show the lost-thread card, with a button back to your window |
| "Note …" / "Remember …" | Attach a note to the lost thread |
| "Draw" | Draw a circle for a screenshot or a Z to undo |

### Hand gestures

| Gesture | Action |
|---|---|
| Index finger or open palm | Move the cursor |
| Index up: tuck the thumb in, then release | Click (twice for double-click) |
| Index and middle up: tuck the thumb in, then release | Right-click |
| Pinch and move | Drag a window or browser tab |
| Drag to the left, right, or top edge | Snap left, right, or full screen |
| Three fingers, move vertically | Scroll |
| Three fingers, swipe sideways | Switch tabs |
| Rock sign, move vertically | Adjust volume |
| Fist, open, fist again (or say "yes") | Quit the front app |
| Little finger held briefly | Pause or resume |
| Index finger on lips | Quiet mode |

### Two-hand commands

| Right hand | Left hand | Action |
|---|---|---|
| Open palm or index | Index | Click |
| Open palm or index | V sign | Right-click |
| Open palm or index | Fist | Precision mode |
| Pinch | Pinch | Resize the window under the cursor |

### Eye and head

| Mode | Action |
|---|---|
| Eye | Look to move. A long blink magnifies, a second one clicks. |
| Head | Move slowly for precision, quickly for distance. A long blink clicks. |

## 🎯 Calibration

- **Eyes:** follow the red dot on every monitor. Nine shrinking points and a continuous path are followed by a five-point check (about 40 seconds per monitor). Each calibration is combined with earlier ones, and the previous model is kept if it scores better on the check points.
- **Hands:** hand area and gesture thresholds are averaged with earlier values. Trained gesture samples accumulate.
- **Head:** no calibration needed.

Calibrations survive restarts. For best results, use front lighting and calibrate where you normally work.

## 🧠 How it works

```mermaid
flowchart LR
    A[Camera / Microphone] --> B[AVFoundation + Speech]
    B --> C[Vision hand and face analysis]
    C --> D[Gesture, eye, and head controllers]
    D --> E[SystemController]
    E --> F[Cursor, keyboard, windows, and apps]
```

1. **Capture** — `AVFoundation` reads camera and microphone input.
2. **Understand** — `Vision` extracts hand points and face landmarks.
3. **Interpret** — finger positions become gestures; eye images and head pose feed a regression model; filters reduce jitter.
4. **Act** — `CGEvent` and the Accessibility API control the cursor, keyboard, and windows.
5. **Learn** — calibrations, gesture samples, and mouse clicks during eye tracking improve recognition.

## 🗂️ Project map

```text
Jarvis_Hand_Control/
├── Jarvis_Hand_ControlApp.swift   App entry point
├── AppCoordinator.swift           Modes and wiring
├── MainUI.swift                   Menu bar panel, guide, help
├── HandGestureEngine.swift        Camera and hand recognition
├── GestureController.swift        Gesture actions and filtering
├── EyeTracking.swift              Gaze model and calibration
├── HeadTracking.swift             Head pointer
├── WakeWordListener.swift         Voice commands
├── VoiceFeedback.swift            Spoken replies
├── SystemController.swift         Mouse, keyboard, windows, apps
├── Assistant.swift                Orb, dialogue, weather
├── ClaudeClient.swift             Online answers and API key
├── Features.swift                 Privacy, media, layouts
├── LostThread.swift               Lost-thread card
├── Assist.swift                   Magnet, magnifier, custom commands
├── Overlay.swift                  Indicator and diagnostics
├── DataFileLoader.swift           Data file helper
└── Assets.xcassets
```

For a module-level guide, see [Architecture](docs/ARCHITECTURE.md).

## 🔒 Privacy

- Camera frames are processed on your Mac and full frames are not saved.
- Eye calibration **does store small grayscale crops of your eyes**, as numbers, together with head pose and screen points.
- Hand training stores landmark coordinates.
- This data stays in the app's preferences and in `~/Library/Application Support/Jarvis_Hand_Control`. Delete that folder to remove eye data.
- The app's code does not send tracking data over the network. Weather requests send the city name to Open-Meteo. With an API key, general questions are sent to Anthropic.
- Speech may be processed by Apple when on-device recognition is unavailable.
- The microphone stays active while the app is running.
- Lost thread is off by default. When on, the last three spoken phrases are kept in memory and written to `thread.json` when you step away. They may include other people speaking nearby. Use **Delete** on the card to remove them.

## 🛠️ Troubleshooting

| Problem | Try this |
|---|---|
| No voice reply | Check Microphone and Speech Recognition permissions |
| Camera stays off | Check Camera permission and relaunch |
| Cursor does not move | Remove and re-add the app in System & App Protection Override |
| Gestures are unreliable | Improve lighting, face your palm to the camera, open Diagnostics, or retrain |
| Eye cursor drifts | Say "Quick check", or calibrate again in your current position |
| Training is worse | Clear training and record again |
| Window behavior fails | Some apps or fixed-size windows do not expose supported controls |

## 🤝 Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md), open an issue with a reproducible case, and submit a focused pull request.

## ⚖️ License

Jarvis Hand Control is available under the [MIT License](LICENSE).
