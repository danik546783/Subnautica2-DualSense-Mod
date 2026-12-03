# Subnautica 2 DualSense Mod

## Project layout

- `mods/Subnautica2DualSense/scripts/main.lua` contains the UE4SS gameplay hooks, trigger state and Unreal force feedback.
- `src/DSXBridge.cpp` sends DualSenseX v1.4.9 trigger packets over localhost UDP and implements the Win32 settings window. Keep Winsock initialization outside `DllMain`.
- `mods/Subnautica2DualSense/schema.json` defines the settings and EN/RU labels. Built-in JSON presets live in `mods/Subnautica2DualSense/profiles/`.
- `tests/ProfileTests.cpp` tests profile loading, normalization and Unicode file handling.

## Build and stage

Use MSVC x64 and CMake 3.22 or newer.

```powershell
cmake -S . -B build -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
cmake --install build --config Release --prefix build/package
```

Keep UE4SS header and object dumps, logs, build output and personal `config.json` files outside version control. Inspect only the headers or sections needed when working with a local dump. For releases, package from a clean staging directory so older bridge DLLs and local settings stay out of the archive.
