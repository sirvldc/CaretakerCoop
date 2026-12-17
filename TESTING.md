# Build and test record

## Reproduce the build

Use Windows x64, a stable Rust toolchain with a working linker and Python 3.12 with Tcl/Tk. From the extracted source tree in PowerShell, run the following.

```powershell
python -m pip install lupa==2.8 pyinstaller==6.22.3
cargo build --locked --release
cargo test --locked
python tests/test_project.py
python tests/rooms.py
python tests/lan.py target/release/caretaker-coop.exe
python tests/outage.py target/release/caretaker-coop.exe
python tests/crew_lan.py target/release/caretaker-coop.exe
python tests/migration.py
python tests/migration.py --crash
python tests/migration.py --retire
python tools/package.py
```

Place the distribution's `ue.zip` next to `launcher.py` for offline loader tests. Otherwise the launcher downloads the pinned archive from the official GitHub release. Cargo and pip need their dependencies cached for offline operation. The packaging script gathers dependency notices from the local Cargo registry and Python environment, creates portable folder and single-file PyInstaller builds, runs each headless `--self-test`, embeds matching source and verifies the output ZIP. Compare `Get-FileHash .\dist\CaretakerCoop-Windows-x64.exe` with `dist/SHA256SUMS.txt`.

The ordinary build is for developers. See [EPIC.md](EPIC.md) for the distribution build and opt-in online commands.

## Public games in 0.4.0 on 2026-12-17

The Windows EXE used a temporary launcher profile without client.dat. It downloaded and verified the runtime, signed in, found the Ubuntu listing and reserved seat 2. Two real bridges exchanged a generated 262,148-byte world and sent messages both ways over Epic. The listing disappeared after shutdown. The Windows worker also published a game. The desktop Join view showed the Ubuntu test listing on automatic refresh.

In a separate test, the Ubuntu transport stopped without a handoff. The packaged Windows backup promoted, rotated the key and restored the matching world. Ubuntu found the same public name under the new owner, reconnected with the rotated session details and sent a message. The online public tests used generated data with the game closed. The earlier Steam test below used a private session. Two physical PCs and four live players have not been verified.

## Local checks on 2026-12-17

The Steam test used two separate profiles with copies of a disposable checkpoint. Both native bridges connected. One game entered the world. The second launch through the game launcher returned 53. Steam logged `WaitingPrevProcess` when asked to launch the second instance. No guest game heartbeat appeared. The test stopped without overriding Steam or modifying the original saves.

A scripted guest sent position, animation and two backpack changes to the running host. Copper went from 9 to 8 and back to 9, with both changes recorded in the game log. The guest bridge received two updated checkpoints of 262,891 and 263,588 bytes. These results cover one real game and one scripted peer. They do not establish that two rendered games agree on movement, animations or world state.

The LAN suite passed planned handoff, forced host loss, standby replacement and retirement. The [Epic preview](EPIC.md) passed the local SDK startup test and a four-bridge simulation including stale-packet rejection after reconnect. The simulation does not contact Epic's relay service.

## Live EOS checks on 2026-12-17

The Windows and Ubuntu SDKs logged in as distinct Connect device users on one machine. Both reported `EOS_NCT_RelayedConnection`. Two native bridges exchanged events in both directions, copied the initial 262,148-byte world and verified a 1,202,148-byte checkpoint. A forced close of the virtual stream exercised reconnect and two-way traffic. A planned retirement generated a promotion with a new key and a verified checkpoint.

In the reverse direction, the packaged Windows worker joined a Linux host over EOS, became its standby, promoted automatically after host departure and accepted the returning player on the rotated invitation. The returning player sent a test event to the promoted host. The game was closed for this test. Four-way successor selection was tested with an in-memory service. These checks cover one PC and two live identities.

An unplanned loss test verified the successor probe, then stopped the Ubuntu transport without a handoff. The packaged guest promoted after the disconnect timeout, and the old host rejoined and sent another event. The separate Steam test repeated unexpected loss with Voyage running. The mod exited the isolated guest, relaunched as seat 1 and applied its empty backpack. After the mod notice and F8 checkpoint request, the old host rejoined as a scripted guest and received the matching 262,167-byte checkpoint. The promoted game logged one remote actor and 40 position and 40 animation messages. Checksums of six original save files and Steam Cloud metadata were unchanged. A populated backpack across migration, two simultaneous rendered games, and different internet connections remain unverified.

## Evidence and scope on 2026-12-16

| Layer | What was exercised |
| --- | --- |
| Rust unit tests | Checks cover frame validation, routing, snapshot chunks, reconnect, overflow rejection, standby selection, timeout handling, retry on transient Windows file locks and propagation of unrelated errors. |
| Automatic migration | A planned host departure and a killed host process both promoted seat 2 and reconnected seats 3 and 4 using a rotated key. The checks compared the latest world copy, local inventory handover file and post-migration traffic. These runs used the real Rust bridges and launcher controller on loopback. |
| Steam migration | With a scripted host and one real Steam guest, the game closed the isolated guest, relaunched as seat 1 and created a new checkpoint. The mod notices were acknowledged at each start. The guest had an empty backpack. F8 triggered an additional save request. A populated inventory and independent games across PCs still need verification. |
| Python and Lua | Synthetic save backup and isolation, installer conflict handling, removal, takeover file staging, launcher status, Lua compilation, session setup, player interpolation and per-seat state, object IDs, file messaging and gameplay handlers using simulated engine objects |
| Real loopback TCP | Host plus three guest bridge processes, invalid invitation and duplicate seat rejection, all directions, targeted inventory, checkpoint replication, rejoin, restart and forced interruption during event exchange |
| Captured traffic | Replayed 2,751 events recorded from an in-game host to the three guest bridges. All 8,241 expected deliveries matched in order, with the six inventory messages restricted to one guest. This verifies transport only. |
| Lua over TCP | Four independent Lua runtimes with simulated reflected objects, four release bridges, deck-relative positions, concurrent container deltas, fabricator jobs, electrical module state, boat claims and restart from a promoted guest's checkpoint |
| Steam host | Development build with a copied world and three scripted clients. UE4SS reported three distinct moving character actors, visible meshes, valid animation instances and accepted automatic checkpoint requests. The captured feed included player, boat, NPC and electrical messages. This predates the final reconnect protocol. |
| Steam guest | After the mod notice cleared, the isolated guest entered VoyageWorld2. An initial partial replay exposed a Windows sharing error in the harness. A full replay then sent 2,751 events and received 921 positions and 57 animation updates from the game. The remote host actor had a visible mesh, valid animation instance and backpack data. The log showed boat, weather, electrical, drop, swarm and NPC activity. This verifies receipt, not correctness of every effect. |
| Four-seat visual test | The guest camera showed three distinct Caretakers moving together, driven by separate loopback processes for seats 1, 3 and 4. All three disappeared after the scripted clients stopped. No additional human players were connected. |
| Guest rejoin | In a second run with the updated bridge, stopping seat 4 changed the live guest roster from 1,3,4 to 1,3. A replacement process received the 262,372-byte checkpoint. The game created a new character for seat 4 and the roster returned to 1,3,4. |
| Windows file sharing | The bridge retries short access and sharing failures for up to 250 ms. A test held an outgoing message open for 100 ms and verified a single delivery, then exercised a network outage. |

Steam build 27024100 reported game 0.11.0.655540 and Unreal 5.8.2-0+UE5. In-world diagnostics produced an object dump of 69,331,912 bytes and 1,652 C++ headers. UE4SS reported four unresolved enum properties in quest comparisons and the door pawn filter. Check reflection against the running game before relying on those fields. Private captures, SDK files and backups stay outside the release.

## Open playtest checks

Record both sides' logs, world ID, seat, build and checkpoint times. Use a disposable world. Keep the invitation out of reports.

1. On two PCs check install, launch, prompt handling, guest world entry, actual appearance, name, walking, swimming, ladders, animation and reconnect. Repeat with four PCs. Compare all player positions from both viewpoints. The local visual test used scripted motion and did not verify independent player inputs.
2. Walk onto a moving boat, switch drivers, dock, jump off and reboard. Drive two boats independently, then disconnect a driver. Check steering, passenger stability and ownership release.
3. Count items before and after splitting stacks, trading, dropping, simultaneous final-item withdrawals, crafting and cancellation, building and deconstruction. Repeat after reconnect. Item-specific metadata and concurrent transfers may diverge.
4. Connect and remove cables, switch loads and compare battery levels. Verify enemies, swarms, damage, loot, quests and world progression on each seat after leaving and returning to a streamed area.
5. Press F8 on the host. Wait for a fresh checkpoint on all machines. Exit, resume, verify inventory and progress, then repeat with a former guest taking over. Test long outages and late joins separately.
6. Verify ordinary Steam startup with the loader inactive and after removal. Recheck original saves against their baseline. Record any crash or divergence before expanding play.

`tests/game_peers.py`, `tests/dual.py` and `tests/replay.py` are local developer utilities for explicitly prepared isolated test profiles. They change test mailboxes and test world copies. The automated test sequence above does not launch Steam or require a real save. To check a private seat 2 recording, pass its `capture.txt` path as the second argument to `tests/lan.py` after the bridge path.

For in-game replay, prepare the disposable guest profile `test2` with the same world as the recorded session. With the game running in that profile and no launcher bridge active, use `python tests/replay.py <capture.txt> <Win64-directory> <matching-checkpoint.sav>`. Appending `--formation` replaces recorded traffic with three scripted players in front of the guest and tests seat 4 leaving and rejoining. Only the local guest is under human control. The simulated characters deliberately ignore obstacles and can pass through geometry. Only use this in a clear area of a throwaway test world.
