# Credits and licenses

CaretakerCoop 0.4.11 is a modified GPL-3.0-only project. The distribution includes the [GNU GPL version 3](LICENSE) and `source.zip` with the Rust, Python and Lua source, build scripts, dependency lockfile and tests. Retain the license, credits and corresponding source when redistributing this build. No warranty is provided.

## Gameplay integration

Copyright (c) 2026 Bemno. [Caretakers Multiplayer 0.2.63](https://github.com/Bemno/Caretakers-Multiplayer/tree/826523957baff90fe8eda2134dccc46dbfb0f9e8) is the upstream GPLv3 mod. Upstream credits include meigrafd and Vxlancity. On 2026-12-16 CaretakerCoop adapted upstream Lua modules for four seats, player-specific inventory and animation, boat ownership, event routing, world synchronization and isolated save profiles. `crew.lua` and `session.lua` integrate parts of the upstream character and module setup. On 2026-12-17 CaretakerCoop adapted upstream `gear.lua` for per-seat held equipment and cable endpoints, with mesh and transform checks. The same revision of upstream `death.lua` provided the character state capture and revival routines adapted on 2026-12-17 in `recovery.lua`. The entry point, file bridge, Rust networking, installer, launcher and tests are specific to this project. The upstream native extension, network service, updater and installer are excluded.

The [NotTheLastCaretaker](https://github.com/MrSkelee/NotTheLastCaretaker/tree/e1e1fc44b6d0b5c7b8ba7fc762c301a58abafca6) and [VoyageCoop](https://github.com/Bentlybro/VoyageCoop/tree/3f4adecf98ef66edfde6e2da25982145cab649ac) MIT projects were reviewed as references.

## Runtime components

- Optional [Epic Online Services SDK 1.20.1.3](https://github.com/EOS-Contrib/eos_plugin_for_unity/tree/5079d0ff3c5dafc463f53272f93504e054089702/Assets/Plugins/Windows/x64) by Epic Games. Online mode retrieves the Windows runtime, its license and third-party notices separately into the user's Epic configuration directory. The official release includes a limited, distributable game client configuration. The SDK itself is downloaded separately. See [Epic's agreements](https://dev.epicgames.com/services/terms/agreements).

- [UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0), MIT, copyright (c) 2022 Narknon. The unmodified [development ZIP](https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/zDEV-UE4SS_v4.0.0.zip) is bundled as `ue.zip`. Its license is at `ue4ss/LICENSE` inside the archive. Expected SHA-256 is `02401c207b8fecfa0f38e8bf4df1d83ee87d7e190af2f02ca5d4bc7cd7c2ef8c`. The installer configures the extracted settings and enabled mods.
- Rust crate versions and checksums are pinned in `Cargo.lock`. Their licenses, Python runtime notices, Tk terms and PyInstaller license with bootloader exception accompany the binary in `Notices`. Lupa is used only for development tests.
- The Last Caretaker, Steam and Unreal Engine belong to their respective owners. This unofficial project is independent of them. The package excludes game binaries, game assets, saves and generated SDK data.
