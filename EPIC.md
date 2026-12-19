# Online games in CaretakerCoop 0.4.18

## Players

Update each PC to [0.4.18](https://github.com/sirvldc/CaretakerCoop/releases/tag/v0.4.18) before you play. **Online** and **Public** are enabled by default. See [Host and Join](README.md#play-over-the-internet) for instructions. There are no configuration fields to fill in. Epic Connect authenticates a device user automatically. Two launchers under one Windows account may reuse the same identity.

On first use the launcher downloads Epic's Windows runtime, its license and notices to `%LOCALAPPDATA%\CaretakerCoop\Epic`. It checks each file against a pinned SHA-256 digest. The x64 SDK version is 1.20.1.3. If setup fails, check internet access and retry. Never disable security software to install a mod.

The directory uses [public EOS lobbies](https://dev.epicgames.com/docs/epic-online-services/multiplayer/lobbies-and-sessions/security-considerations?lang=en-US) to show up to 100 compatible results. The listing contains a game name, random identifier and Epic owner identity. It does not contain the world file or session key. Guests request a seat over Epic P2P, then receive the world through the game connection. Public hosting permits strangers to do this. Turn off **Public** for trusted groups. Public games always use Epic relays. A private game also uses relays unless players opt in to **Direct P2P (shares IP)** before connecting. Both players should select it only if they trust each other with their IP addresses. No router setup is required. Epic can still use a relay if a direct route fails. The launcher reports the connection type from the SDK. It does not show a geographic region.

The [Epic P2P interface](https://dev.epicgames.com/docs/api-ref/interfaces/p-2-p?lang=en-US) offers [relay control](https://dev.epicgames.com/docs/api-ref/enums/eos-e-relay-control?lang=en-US). The launcher cannot select a relay city. Ping includes game-thread scheduling, the local bridge and both network directions.

### Crew display

Your optional display name is shared with the other seats after you join. Epic does not verify this name. Use up to 16 ASCII letters, numbers, spaces, underscores or hyphens. Public discovery separates 0.4.18 from older protocol versions.

## Recovery

- Leave **Auto migration** enabled on each participant for automatic takeover. The host chooses one guest with a verified checkpoint. The successor's Epic product user ID travels inside the encrypted session. When the old host exits, the backup relaunches as seat 1 and followers switch to the new relay socket with a rotated key. After an unexpected disconnect, the backup waits 35 seconds and followers probe the new host before restarting. A network partition or simultaneous failures can still interrupt play. Progress since the last checkpoint can be lost.
- If automatic takeover fails, exit the old session everywhere first. One guest uses **Take over** and the newest received checkpoint, starts a new Epic session and shares the new game name or private invitation.

## Developer builds

A plain source build has **Setup** for a developer's own deployment. Use a dedicated product and player client in the [Epic Developer Portal](https://dev.epicgames.com/portal). The distribution policy requires a user and allows only the lobby actions `connect`, `readLobby` and `findLobbies`. Test with two distinct device users. Keep server policies and administrator credentials out of the client.

For a distribution build, prepare a separate DPAPI-protected `.local/dist-client/client.dat` using the same schema as Setup, then run `python tools/package.py --public-player`. The builder embeds this dedicated configuration in the EXE and includes `player.cfg` in the portable folder. Anyone can extract the player configuration, including its client secret. See [Epic's guidance on game client values](https://forums.unrealengine.com/t/knowledge-base-should-i-encrypt-eos-sdk-configuration-values-such-as-the-client-secret-in-my-game-client-build/2857561). Never commit the configuration to source or use personal credentials. The ordinary build excludes the configuration.

## Reproduce the local checks

Build the Rust bridge as described in [TESTING.md](TESTING.md), then run the following from the source directory.

```powershell
python tests/epic_local.py target/release/caretaker-coop.exe
```

Add `--sdk` to also initialize and shut down the pinned runtime in `.local/eos-interface/runtime`. The packet test uses an in-memory ordered service with four native Rust processes. It exercises invitation parsing, initial world copies, private inventory routing, queue pressure, checkpoints and reconnects. Neither test logs into a live deployment.

## Live relay tests

The opt-in tests below contact Epic and create or reuse device identities under Windows and Ubuntu on WSL. They require a configured Windows launcher, Ubuntu with Python 3.11 or later and the matching Linux x64 SDK in `.local/eos-interface/runtime/libEOSSDK-Linux-Shipping.so` (SHA-256 `7e499189a490e7ed39f13cd752a95642ea7ef56da037d326e12eb26d39ac20ae`). The guest SDK receives its settings through a local process pipe. The test checks the SDK's reported network type, so a direct connection cannot pass.

```powershell
python tests/epic_live.py --live
python tests/epic_steam.py --live
python tests/epic_steam.py --crash
python tests/epic_steam.py --steam
python tests/epic_steam.py --steam-crash
```

The first command uses generated bytes. The last four use the preview executable under `dist` by default. Append `--release` to test the packaged Windows release. They require the installed mod and a disposable `test1` profile with a checkpoint. Both `--steam` and `--steam-crash` launch and restart the game. They use separate co-op profiles. Close the promoted game normally after the checkpoint is confirmed. Keep SDK files, developer settings and test profiles out of source control.

## Public game regression tests

Run `python tests/rooms.py` offline to exercise room IDs and seat assignment. The following Windows commands require the distribution build, its dedicated build configuration, the installed mod, Ubuntu as above and Voyage closed. They briefly publish test games containing generated data. They do not start Steam.

```powershell
python tests/rooms.py --live
python tests/epic_steam.py --crash --release --public-test
```
