# Subnautica 2 DualSense Mod

[Русская версия](README_RU.md)

**Public beta · v1.0.0-beta · Windows x64**

> [!WARNING]
> **Early Access & AI-Generated Code Disclaimer**
> This mod was created using AI, and the author has no prior modding/programming experience and doesn't fully understand how everything works under the hood. While the mod is in early access, I cannot recommend downloading or using it—use it entirely at your own risk!
> 
> **Help Wanted (Bug Hunting & Feedback):** If you decide to test it anyway, I would really appreciate your help finding bugs, broken triggers, or missing events! Please report any issues or ideas in the [Issues](https://github.com) tab—every report helps improve the mod.
> 
> **Future Steam DSX v3.1+ Support:** Currently, this mod is built for the free **DualSenseX v1.4.9**. With enough community support via [DonationAlerts](https://donationalerts.com), I plan to purchase the Steam version of **DSX** and release an upgraded version of the mod with native **HD Haptics** and **Controller Speaker** support!

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Controls & Trigger Mapping](#controls--trigger-mapping)
- [Requirements](#requirements)
- [Installation](#installation)
- [Settings Overlay & Profiles](#settings-overlay--profiles)
- [Reporting Bugs](#reporting-bugs)
- [Building from Source](#building-from-source)
- [Support the Author](#support-the-author)

## Overview

This mod adds DualSense adaptive triggers and controller grip rumble to Subnautica 2. UE4SS observes gameplay, a small Windows DLL sends trigger effects to DualSenseX over localhost UDP, and Unreal Engine handles grip rumble.

The beta targets the Steam version of the game on Windows and uses the legacy DualSenseX v1.4.9 protocol. Game updates can change the hooks used by the mod. Project source is available under the [MIT license](LICENSE).

## Features

- Drive the Tadpole with the triggers and get a +25% speed-cap boost at full press when the game grants authority over the vehicle.
- Feel short, paired trigger kicks and strong grip rumble on health loss or solid vehicle impacts. Tadpole triggers use their normal resistance during everyday driving.
- Get tool-specific feedback, gentle engine rumble and short pulses for nearby predator roars, PDA alerts and dialogue.
- Tune effects individually in English or Russian and save or share settings as JSON.

## Controls & Trigger Mapping

### Tadpole vehicle controls

| Input or event | Action and feedback |
| --- | --- |
| **R2** | Forward gas. Full press engages the +25% kickdown. |
| **L2** | Reverse or brake. Full press also engages the +25% kickdown. |
| **Left Stick X** | Steer left or right. Left Stick Y is disabled while piloting the Tadpole with trigger driving enabled. |
| **Right Stick** | Look around with the camera. |
| **Driving** | The triggers stay in Normal during cruising and full throttle. Gentle grip rumble scales with throttle while moving. |
| **Collision or damage** | Both triggers kick for about 220 ms alongside a strong grip-rumble burst. Vehicle collisions qualify at 2 m/s or more into the surface. Any local player or vehicle health loss also qualifies. |

Kickdown engages at the end of trigger travel (98–100%) to allow for controller calibration.

### Tools & world feedback

| Tool or event | Feedback |
| --- | --- |
| **Scanner** | Light R2 resistance when equipped, with continuous R2 feedback while scanning. |
| **Habitat Builder** | Light R2 resistance when equipped, with continuous R2 feedback during construction or deconstruction. It returns to light resistance when the action finishes, is cancelled or R2 is released. |
| **Sonic Resonator v1 / v2** | Light R2 resistance when equipped, with continuous R2 feedback during active use. |
| **Survival Multitool** | A short, 120 ms R2 kick on a strike. |
| **Aquaglider** | Gentle grip rumble while actively propelling. |
| **Collector Leviathan and predator roars** | Detected roars within about 100 m produce deep grip rumble and a brief pulse on both triggers. |
| **PDA alerts and dialogue** | A brief tactile trigger pulse for detected voice and dialogue cues. |

### Mod hotkeys

| Shortcut | Action |
| --- | --- |
| **Ctrl + F2** | Toggle the EN/RU settings overlay. The game pauses while it is open if the current session allows pausing. |
| **Ctrl + F1** | Run a one-second R2 resistance test. |
| **Ctrl + R** | Reload all mods through UE4SS. This requires UE4SS hot reload to be enabled. |

## Requirements

- Subnautica 2 on Steam, Windows 10 or 11 x64, and a DualSense controller connected by USB or Bluetooth.
- UE4SS **v4.0.0 zDEV**. The development setup used build `30afe5ff`. [UE4SS releases](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0)
- **DualSenseX v1.4.9** with its UDP listener enabled. Use its Xbox 360 emulation with ViGEmBus to give the game an XInput controller for grip rumble. [DualSenseX v1.4.9 download](https://github.com/Paliverse/DualSenseX/releases/tag/1.4.9) · [DualSenseX setup and driver links](https://github.com/Paliverse/DualSenseX#download-and-install)

## Installation

1. Close the game. In Steam, open **Subnautica 2 → Manage → Browse local files**. From the game’s install folder, open `Subnautica2\Binaries\Win64`.
2. Extract the UE4SS `zDEV-UE4SS_v4.0.0.zip` into that `Win64` directory. Check that `dwmapi.dll` and the `ue4ss` directory sit next to `Subnautica2-Win64-Shipping.exe`. [UE4SS installation guide](https://docs.ue4ss.com/installation-guide.html)
3. Download `Subnautica2-DualSense-Mod-v1.0.0-beta.zip` from [GitHub Releases](https://github.com/danik546783/Subnautica2-DualSense-Mod/releases). Extract the archive’s `Subnautica2DualSense` folder into `Win64\ue4ss\Mods`.
4. Open `ue4ss\Mods\mods.txt` and add or enable `Subnautica2DualSense : 1`. Copy the supplied `mods.txt` only if you have no existing list. If UE4SS uses a custom Mods directory or a controlling mod list, install and enable the mod there.
5. Launch DualSenseX, enable its UDP listener and connect the controller. Start the game, load a save and press **Ctrl + F1**. R2 should resist for one second, then resume its gameplay state. Press **Ctrl + F2** to open the settings.

The bridge sends to `127.0.0.1`. It reads `C:\Temp\DualSenseX\DualSenseX_PortNumber.txt` first, then `%LOCALAPPDATA%\DSX\DSX_UDP_PortNumber.txt`, and falls back to UDP port `6969`. If you change the port, restart the game before testing it again.

To use **Ctrl + R**, set `EnableHotReloadSystem = 1` and `HotReloadKey = R` under `[General]` in `ue4ss\UE4SS-settings.ini`. Hot reload affects all UE4SS mods. Restart the game when replacing the bridge DLL. [UE4SS Lua mod guide](https://docs.ue4ss.com/guides/creating-a-lua-mod.html#applying-code-changes)

## Settings Overlay & Profiles

Press **Ctrl + F2** to open or close the settings window. Use **EN** or **RU** at the top to switch languages immediately. The mod restores the cursor and resumes the game on closing if it paused the session.

| Preset | Feel |
| --- | --- |
| **Comfort Soft** | Lighter feedback. Collision and damage trigger force **4/8**. |
| **Balanced** | Default tuning. Collision and damage trigger force **7/8**. |
| **Immersive Heavy** | Stronger feedback. Collision and damage trigger force **8/8**. |

Select a preset or adjust the sliders, then click **Save / Apply**. **Export JSON…** saves the current selection so you can share or back it up. **Import JSON…** loads a profile into the window. Click **Save / Apply** to use it in-game.

The mod saves your preferences to `Subnautica2DualSense/config.json`. Set **Collision & Damage Trigger Kick** to **0** for no impact resistance. **Collision & Damage Rumble** controls the grip motors independently.

## Reporting Bugs

Open a **Bug report** under [Issues](https://github.com/danik546783/Subnautica2-DualSense-Mod/issues). Include the mod version, game build, UE4SS version and build SHA, DualSenseX version, USB or Bluetooth connection, and whether you were playing solo or in co-op. Describe the steps, the expected feedback and what you felt instead.

For feedback issues, include what happened with **Ctrl + F1** and attach the relevant `Subnautica2DualSense` lines from `Win64\ue4ss\UE4SS.log`. [Bug report template](.github/ISSUE_TEMPLATE/bug_report.md)

## Building from Source

Use **CMake 3.22+**, Visual Studio **2022 or newer** with **Desktop development with C++**, and a Windows SDK. Open Developer PowerShell for Visual Studio and run these commands from the repository root.

```powershell
cmake -S . -B build -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
cmake --install build --config Release --prefix build/package
```

The staged mod is in `build/package/mods/Subnautica2DualSense`. For a normal install, copy that folder into `ue4ss\Mods` and enable it as described above. For development, you can add `+ModsFolderPaths = C:/path/to/subnautica2mod/build/package/mods` under `[Overrides]` in `UE4SS-settings.ini` and place the mod entry in that staging directory’s `mods.txt`.

## Support the Author

Donations help fund development for **Steam DSX v3.1+**, including HD Haptics and controller speaker support, which are planned for a future release. [Support the author on DonationAlerts](https://www.donationalerts.com/r/djkidxd)
