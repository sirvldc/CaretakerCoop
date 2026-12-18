# Build and test record

## 0.4.17 release checks

One Windows Steam client on build 27464364 received a scripted LAN peer in a disposable co-op world. The following observations came from game objects or logs, without a second player.

- The native grabber accepted the released end of a shared electrical lead. Both sockets linked again twice. A held cable used four visual segments. This did not test a sender-only lead, arbitrary mooring positions, or pickup by mouse.
- The linked equipment graph retained rifle pose 1 and ADS 0.82. The tracer component became active. The script supplied the aim and shot messages. Normal player input and the complete tool set still need a paired test.
- The forklift wheel rotation changed and the engine audio component reported playing. The paired mine effect messages produced one successful effect and sound request. Sound quality and exact animation appearance were not evaluated.
- In a copy of the pre-combat world the native Archangel was awake and idle. An injected zero-health update stopped ticking and put the controller to sleep. It remained hidden with ranged, intent and special flags clear for more than 15 seconds. A mid-attack kill is unverified.
- Four local Lua clients exercised a 100 m sail, concurrent final-stack withdrawals, construction and checkpoint transfer. A separate local abrupt host-loss test recovered the checkpoint and inventory and resumed traffic. The five-minute timer and F8 were tested with a simulated clock.
- The 31-minute 0.4.16 guest capture ended normally. Eight completed local pause openings coincided with half-second stalls. No sustained decline in frame callback rate or out-of-memory crash was established. Stale removal records grew in a synthetic run. These changes bound stale records and briefly reuse identical equipment meshes. A longer paired test is needed.

## Reproduce the build

Use Windows x64, a stable Rust toolchain with a working linker and Python 3.12 with Tcl/Tk. From the extracted source tree in PowerShell, run the following.

```powershell
python -m pip install lupa==2.8 pyinstaller==6.22.3
cargo build --locked --release
cargo test --locked
python tests/test_project.py
python tests/test_updates.py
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

## Synchronization tests for 0.4.16

Two Steam guest runs on build 27464364 used a scripted LAN host, a copied checkpoint, and a temporary observation hook. The second run used the release gameplay scripts. The harness backed up the original save files, verified their hashes after each run and restored the previous Steam scripts. Private world data and diagnostics stay out of the distribution.

- Replay one loose data lead at the bot healing station and one at the checkpoint. The guest resolved both sockets and created both spans. The second run changed the tips from held to dropped. The station-side fixture checked the socket and visual component, without testing a completed data circuit. Two unplug, drop and replug cycles per run on an existing electrical lead restored the native connected flag, matching cable identity and mutual socket links.
- Send two mooring IDs for one pair of cleats in a single batch. Only the replacement span appeared in the trace. The owner simulates tension. A second constraint on the observer would risk moving the hull.
- Send an eight-second climb with synthetic transforms, omit the first 250 ms of transforms and interrupt the climb flag for 220 ms halfway through. The guest reported one entry and one exit. In the second run the pelvis reached 86.6 cm of drift, then the traversal fallback held the offset at 7.4 cm across eight samples. Each reported an enabled mesh. Screen visibility, hand placement on real rungs and the brief initial transition still need a live visual check.
- Send eight nearby organic and waste drops twice each in one burst. Each run linked eight unique local actors with no timeout. The forklift driver layer linked and collision switched off while occupied and back on at exit.
- The four-seat LAN suite exercised simultaneous withdrawals, construction and sailing. The migration tests passed planned handoff, unexpected host loss and backup retirement. Loopback timing excludes the game and Epic relay.
- For a two-PC check, compare inventory counts on both PCs before and after removing a shared checkpoint lead, then repeat with a newly laid lead. Verify power and data flow after reconnecting, drop a lead on a moving deck, and compare mooring tension and forklift motion in waves. These checks are still open.

## Synchronization tests for 0.4.15

On Steam build 27464364, six separate runs used a real guest and a scripted host with a copied checkpoint. After each run, the test restored the installed scripts and verified the original save hashes. The official 0.4.15 release uses the same gameplay scripts as the final preview. Its public lobby list is separate from the preview and earlier versions.

- The first guest received 105 vehicle messages during a moving-hull replay. The camera was too far away to check the driver's pose. The two close-up runs used a stationary room. The game linked the forklift animation layer, displayed a driver at the controls and reported collision off while driven and back on after exit. Real wheel contact, cargo and suspension on a pitching deck still need a two-player test.
- The second run reproduced a displaced climber even though the game reported a visible mesh. The third detected a 77 cm displacement, switched to the traversal sequence and displayed the animated body beneath the marker. The simulated host used synthetic ladder transforms. Check the ship's actual rungs from both directions.
- The close-up runs showed a blue segment at the remote hand, a separate rope and a released end at the supplied position. Both runs also resolved the recorded boat and quay sockets. The replacement lines are straight, visual-only segments. A rendered line does not prove a native connection, power flow or mooring tension. The last three tests used a copy of the affected guest world. The first restored mutual socket references while the cable still reported a loose end. Calling the socket's cable attachment method separately fixed that discrepancy. In the next two tests, each reconnection was checked against the native cable flag and both socket references. The last camera test also displayed the loose plug and hanging lead at the remote hand. Straight fallback segments can clip through obstructions. The floor position was scripted. Exact agreement after a physics drop on two live PCs is unverified.
- Run the project tests above. The line tests cover free and occupied sockets, a reversed lead, a retracted rope, late hand updates, cleanup and a deck moving beneath a dropped tip. Vehicle tests cover pitch-independent deck height changes, yaw wrap, seat isolation, stale packets, driver exit and timeout. The animation test checks ladder transforms, invalid data and the displaced-body fallback.

For the next live check, leave one end on a battery, carry the other, drop it on a moving deck, then connect it to an extender. Compare the power meter and blue cable on both PCs. Repeat from the opposite seat. Connect each mooring, let go, then check for any leftover line. Drive a loaded forklift across a wave, exit and let the other player take over. Check for cargo movement, a stuck seat or a duplicate vehicle.

## Synchronization tests for 0.4.14

- Steam build 27464364 accepted a host on a copied checkpoint. A second Steam launch returned 0 without starting another game. The second standalone launch and a separate attempt using the installed Unreal executable both exited with code 53. No second game heartbeat was observed. This run does not establish that two live games, two GPUs or two Epic users stay synchronized.
- On the guest replay with the updated bridge, the largest logged axis step was 12.5 cm and the largest logged angle step was 0.9 degrees. There were seven electrical pair confirmations and seven replacement span records. The test shark spawned, its mirror was hidden on death and it was retired. A separate host run confirmed one swarm kill despite repeated requests.
- Steam inventory tests returned two identical shortage receipts for the same seven-battery request against six in stock. Stock returned to six after the separate deposit. The original save hashes matched after all runs.
- Run `python tests/migration.py --steam --crash` with the disposable test1 checkpoint, the correct loader and no active game. The scripted bridge exits without handing off. A real guest restarted as seat 1 and created a new 269,204-byte checkpoint. The game still asks the player to acknowledge the mod notice on launch. Migration can lose progress since the last checkpoint.
- The candidate passed 15 Rust tests, 34 project tests and 10 updater tests. Run `python tests/latency.py target/release/caretaker-coop.exe --burst` to check the order and completeness of 48 frames each way across 100 timed loops plus warmup. Local performance varied with load. The Epic SDK initialized locally. Packet tests used a simulated relay and do not measure live internet latency.
- The separate guest test uses a scripted host, a copied checkpoint and an extra log of the initial hull transform. Check the guest log for actual component state. A visible span in the log cannot establish whether a player sees the right cable shape from every angle.
- The host inventory fixture logs container identities in an isolated profile. Request seven from six batteries twice with the same transaction ID. Both receipts must show zero stock and one missing battery. Return the six with a new transaction and verify the host reports six. Check that the backpack debit and credit, quest progress, helm timeout, dropped crate, remote scrap and copied checkpoint also agree.
- Run the commands above. The four-seat LAN test delays the targeted shortage until after the crate receipt, then checks that the later delivery leaves the total unchanged. The Lua tests cover an out-of-order snapshot, independent cable channels, wrapped yaw, anchor changes and duplicate damage across reconnection.
- Run `python tests/epic_local.py target/release/caretaker-coop.exe --timing --checkpoint-timing` for the simulated relay. The original bridge measured 27.20 ms median and 32.78 ms p95. Two runs after batching writes and pacing 768-byte checkpoint chunks measured 22.32 and 20.51 ms median, with p95 of 29.44 and 26.36 ms. The longest ping during each simulated 96 kB/s checkpoint was 47 ms. These samples exclude the game and real internet routes.
- Regression cases reproduced before the fixes include an invalid yaw renewing the helm lease, a deferred cable retry surviving disconnect, spawners beyond the first 16 never reaching the crew and partial withdrawal corrections expiring during a 20-second stall. The four-seat simulation passed three consecutive runs after the fixes.
- The 0.4.13 updater found 0.4.14 on the public GitHub feed, verified the signature and download hash, ran the EXE self-test and cached the release. The signed package also passed a live Epic relay test with one Steam game and a scripted peer. After unexpected host loss the guest restarted as host, the former host rejoined and the new checkpoint matched on both sides.
- Two independent players running the full game still need to compare their screens. Swap helm control and enter Escape in large waves. Reconnect a mounted cable in both directions. Kill an enemy from each seat and check after respawn. Compete for the last stack and compare both backpacks and the reopened crate. Rejoin and repeat after unexpected host loss using only a disposable save.

## Movement and event ordering in 0.4.13

- On Steam build 27464364 a scripted LAN host drove a real guest through idle ladder use, climbing, swimming flags, a menu interval on a moving deck, position spikes, and a 4.43 second gap. The guest sent the extra motion field and its animation hook read back the ladder inputs. The largest logged hull step along an axis was 10 cm and the largest rotation step was 0.623 degrees.
- The guest log showed seven electrical pair confirmations with replacement spans, four visible torch activations and a shark spawn, death and retirement. A separate Steam host confirmed a guest swarm kill once despite three requests. Original save hashes matched after both isolated runs.
- Run `python tests/test_project.py` for separate ladder inputs, velocity interpolation, stale animation and cable messages, light output, mooring boundaries and swarm drift corrections. Four local players exercised a 100 m simulated trip, a turn, inventory contention, construction, crafting, power and migration. A simulated relay transferred a 385,383-byte checkpoint with a worst measured round trip of 78 ms over 158 probes at 96 kB/s downstream.
- The Steam tests used one game at a time with scripted peers. The harness measured component flags and state changes. It did not assess hand placement, beam appearance, exact physical cable routing or human-to-human internet latency.

## Boat handoff, mounted cables, personal lights and enemy lifetimes in 0.4.12

- Ran the Steam guest on build 27464364 with an isolated checkpoint and a scripted host. The fixture added a log of the starting boat pose, then sent wave motion, a gap and position spikes. The largest logged step along a hull axis was 15 cm and the largest rotation step was 0.675 degrees. The log showed seven confirmed electrical pairs with seven replacement spans, four visible flashlight activations at intensity 6000, and a shark spawn, death and retirement. There were no mod errors. Original save hashes matched afterward.
- Ran `python tests/swarm_world.py --steam` with a scripted guest in a copied world containing Growth enemies. Position samples had to identify the right particle lifetime before the guest asked for removal. The Steam host confirmed one death and ignored duplicate and late requests. The local harness closed only this test profile after collecting the messages.
- Run `python tests/test_project.py` for late pitch and roll, handoff velocity and delayed passenger lift, mounted sockets with missing counterparts, hidden beams and aim wraparound, delayed native shark listings and swarm index reuse. Lua fixtures exercise the mounted socket and personal light sender cases. The Steam guest replay measures the receiving side. Light appearance, hand placement and physical cable shape still need visual comparison across PCs.
- Four Lua VMs and four Rust bridges tested sailing 100 m, turning 90 degrees, helm contention, concurrent withdrawals, construction, fabrication and power. LAN tests covered outages, planned and unplanned migration, and loss of a backup. The simulated relay carried 385,383 bytes through a 96 kB/s downstream with a worst measured round trip of 47 ms over 199 probes. These local results do not predict internet latency.

## Boat, light, cable and enemy replication in 0.4.11

- Ran the Steam guest on build 27464364 with an isolated checkpoint, an instrumented origin log and a scripted LAN host. The fixture sent 110 cm heave, 6 degrees pitch, 10 degrees roll, isolated spikes, a 4.43 second gap and bad positions immediately after the gap. The largest logged step along a hull axis was 13.12 cm. The fixture used zero throttle. Natural storms under power still need a two-player test.
- The guest logged seven confirmed electrical pairs and seven spans, four visible remote beam activations at intensity 6000, and a shark spawn followed by a host death and retirement. The log showed no mod error or crash. Original save hashes matched. The test did not measure perceived brightness, physical route fidelity or damage on a healthless copy.
- Run `python tests/test_project.py` for stale and duplicate boat messages, handheld visibility, quick generator rebuilds, a delayed unplug acknowledgement, cable release and actor death ordering. The mounted wire variants and handheld light sender were checked with Lua fixtures. Real Steam replay supplied the remote beam flag.
- Four Lua VMs and four Rust bridges exercised a 100 m simulated trip, a turn, helm contention, the final inventory stack, construction, fabrication and power. The loopback simulated relay carried a 385,383-byte checkpoint through a 96 kB/s downstream with a worst measured round trip of 79 ms over 150 probes. These local numbers do not predict internet latency.

## Electrical cable hotfix in 0.4.10

The Steam build 27464364 crash in a 0.4.9 guest occurred after an electrical extender changed from connected to held. Matching the UE4SS symbols and same-build object dump located the native call in VoyageMiscBlueprintFunctionLibrary.ConnectCable. Lua could not catch the invalid memory write. The mod no longer calls that function. New remote leads use socket connections and a separate collision-free span. A later guest can request the original player's connections during the sliced scan.

- A guest on the real Steam build loaded a copy of the pre-crash checkpoint. A scripted host alternated a 22.45 m extender pair between connected and held, with a 4.43 second interruption. Seven reciprocal socket connections and seven spans were logged, four remote beam activations, no mod errors and no crash. The peak reported hull step was 11.88 cm. This does not verify how every beam or route appears to a second human.
- The Lua cable test cycles 25 connections and removals, checks ownership and replacement sockets, and checks targeted late join delivery. A second crash signature from the earlier 0.4.8 session was a D3D12 device hang. Its cause is still undetermined.

## Checkpoint stalls and electrical links in 0.4.9

The 0.4.8 session showed repeated motion gaps during autosaves. A guest released its hull after one second and a later frame moved the boat 5.85 metres. The new sender schedules background checkpoint chunks separately from the initial world transfer. The receiver waits for a verified complete save. The boat keeps a limited pose during short gaps. Explicit departures still release the seat.

- Run `python tests/epic_local.py target/release/caretaker-coop.exe --timing --checkpoint-timing`. The test limits one simulated downstream to 96 kB/s, sends a synthetic 385,383-byte checkpoint and measures ping during the copy. A local comparison of the released 0.4.8 bridge and the revised sender gave worst round trips of 4,047 ms and 63 ms respectively. The regression rejects stalls of 500 ms or more. This measures queueing in a controlled simulation. Internet and Epic routing add their own delay.
- The ordinary `--timing` run checks a larger 1,226,023-byte checkpoint. Both tests verify matching bytes on three guests, reconnect, stale packet rejection and promotion. Rust tests also cover an autosave superseding an unfinished transfer.
- The Lua regression tests cover a 5.85 metre return after a gap, driver takeover, stale pose batches with inventory events, headlamp direction and attachment loss, missing mooring lines, held leads and removal of a fallback connection when either endpoint changes.

- Replays of the observed dock solar panel, virtual input and barge attachment cover both host and guest roles. Additional cases switch a wire from backpack to pistol, reverse its ends, and connect it to the player. A model test sends 20 pose changes for one dismantler and expects one mesh until the item changes socket. A missing plastic pallet can be recovered only after a matching attachment message for the boat.

Two disposable Steam guest runs used the same copied dock checkpoint with a scripted LAN host. The fixture sent 32 seconds of wave motion (110 cm heave, 6 degrees pitch, 10 degrees roll), four isolated spikes, a 4.43 second interruption and a 585 cm offset on return. The largest logged step fell from 59.40 cm in the first candidate to 12.50 cm with speed-aware correction. Both runs created the remote spotlight, a hand-held lead at the dock solar panel and a mooring span. Neither logged loss of hull ownership, death or a script error. Seven original save and Steam Cloud file hashes still matched after restoring the installed scripts. These checks do not measure perceived brightness, validate a second human player's view, or reproduce a hardware GPU crash.

The 0.4.8 session ended with a Direct3D 12 GPU crash. Its cause is unknown. A separate log pattern showed 571 attempts to reattach one storage box. A Lua test repeats those checks on attached and detached boxes. A stopped-channel test also verifies that a stale Steam restart skips world loading until the launcher prepares the channel again.

## Storms, backup reloads and electrical links in 0.4.8 on 2026-12-17

Steam build 27464364, UE 5.8.2. These checks used one real Steam game at a time with a scripted peer on this PC. Temporary probes ran on disposable copies with separate profiles. The probes and save files are excluded from the release.

- Triggered death in a copied guest world, selected **Continue From Last Backup** and observed the old world suspend at 16:11:17. The new session resumed on seat 2 at 16:11:28. Peer position and headlamp updates resumed. One successful reload cannot rule out every UE4SS crash.
- Sent a guest 32 seconds of oscillating heave, pitch and roll, including four isolated position errors of 27.67 to 46.10 metres. The largest logged correction was 3.51 cm and the largest angular step was 0.367 degrees. The passenger stayed on deck. Natural storms and sustained host divergence still need two players.
- Toggled a real equipped headlight and observed the outgoing flag. A guest created a visible spotlight for seat 1 with intensity 6000. This verifies the component and the protocol, not the perceived brightness from another PC.
- Sent guest unplug, hold and reconnect messages to a Steam host for existing battery, solar and boat recycler leads. Sampled the native actors and confirmed that the same sockets reconnected. The host created the remote held lead visual.
- A guest request disconnected a mounted turbine output from its extender for seven seconds and then reconnected it. The host confirmed both socket states. A visible replacement had both ends attached and tracked the socket through changes of deck height. The straight replacement is a visual aid. It does not reconstruct the original clamps, guarantee resource accounting or verify battery charging across a save and reload.
- Run `python tests/test_project.py` for the callback, storm, cable and generator regressions, including stale disconnects and occupied destinations. Use `cargo test --locked` to check that guests cannot send generator changes directly to other guests.

## Enemy deaths and deck passengers in 0.4.7 on 2026-12-17

Steam build 27464364. Both opt-in tests below require a local test1 co-op checkpoint, current scripts and a closed game. Each starts one real Steam game on a copy with two loopback bridges. The other player is scripted. Use the same test checkpoint layout to reproduce the coordinates and target species. Close the test game after the checks to run the final assertions.

- Run `python tests/swarm_world.py --steam` in a world with nearby Growth enemies. Wait for the host log to report three swk messages. With the original removal path the slot remained active after three attempts. In the retest the game reported a death for slot 0, lifetime 1. The host announced removal and then lifetime 26 in that slot. Three requests (duplicate and late replay included) caused one accepted kill. A nest can legitimately refill immediately.
- Run `python tests/guest_world.py --steam` and stand on deck. After 40 seconds open Escape for at least 10 seconds, resume and close the test game. The scripted host moves the boat 1.5 m and back. The Steam guest logged 308.2 cm of cumulative correction and a maximum residual of 0.0 cm at log precision after applying corrections. This measures the pawn relative to the deck, not camera smoothness or continuous sailing in rough water. The same run exercised shark creation and removal, a missing basketball and throw, an incoming cable visual and creation of a single missing attached crate.
- The Lua regression suite covers hand, body, deck and replug transitions for a battery lead. It also exercises host and guest swarm code with separate fake handlers, including late join, ambient death, ID reuse, duplicate requests, failed scans and refused removal. Rust tests check message routing.
- Still needs a real pair of players for guest weapon attribution across enemy types, cable physics and power flow, full cargo and inventory comparisons and long-distance sailing with the menu open. The Steam runs were separate. Migration tests with simulated game processes do not demonstrate seamless in-game takeover.

## Steam build 27464364 and connection routes in 0.4.6

UE4SS detected Unreal 5.8. The launcher, public discovery bucket and Rust protocol target the new Steam build together. Restart the launcher on every PC. No claim is made for mixing builds.

- On Windows, one actual Steam instance on a disposable co-op profile exchanged messages with a scripted guest through two Rust bridges. The second run of the test used the final scripts. The guest recorded 246 consecutive packets with an identical position, deck and facing over nine seconds in Escape. Movement resumed afterward. To reproduce, run `python tests/quest_world.py --steam --sync`, wait for both test items to be removed (at least 65 seconds after the first pose), open Escape for several seconds, return, press F8 and exit after the checkpoint completes.
- The guest sent a crate, DA_Prop_PlasticPallet and DA_ItemLoot_Trash_BunkBed_01. The game created each item, simulated the throw, attached it to the barge and removed it. A separate Lua test checks matching existing loose objects, delayed streaming, avoiding a second claim, a saved object with a different ID and refusing an ambiguous distant pair. The bunk bed is a proxy for the mattress report. A loose mattress has not been positively identified.
- The game rendered the guest, tool, grinding sparks and the overhead name and distance. It received ladder entry and exit, swim, hand targets and effects. The test also checked quest tasks, plastic progress, a backpack debit and credit, an anchored helm timeout and a checkpoint. The seven original save and Steam Cloud file hashes were unchanged.
- `python tests/epic_live.py --live --direct` permits direct routing on both test endpoints. Without `--direct` both require a relay. In a same-PC Windows and WSL run with two EOS identities, 20 round trips per route had medians of 26.4 ms direct and 86.0 ms relayed. This measures the test transport, not latency between two households. The SDK reported connection types. No relay city was identified.
- Still needs separate live clients for real ladder motion, waterline jitter, cable endpoint placement, picking up existing loose items and sailing under load. A scripted receiver cannot validate those visuals or prove every physics interaction agrees.

## Teammate names and gameplay in 0.4.5 on 2026-12-17

- One Steam client and a scripted peer ran on a disposable checkpoint. Before pressing F7, the name Deckhand appeared through the cabin wall at 3 m and 21 m. The game applied hand targets, started and stopped the requested grinding effect, attached a tool and an electrical socket, and recorded a grounded deck position. These checks cover receipt of scripted poses. Confirm real tool use, cable motions and wall visibility across two PCs.
- The same run exercised a guest debit and credit, quest progress, an anchored helm handoff and timeout, crate flight, landing and scrap, and a matching F8 checkpoint. The seven original save and Steam metadata hashes matched afterward.
- In a separate disposable Steam world, a temporary local fixture set the test character to zero health. F6 at the death screen restored 10 HP, walking mode and camera control on the anchored deck without reloading. Input changed the recorded position and the guest received the next checkpoint. The fixture is excluded from distribution. Recovery at sea and death on a moving hull still need live testing.
- Four bridge processes with simulated game inventories reproduced a race where three guests each kept three extra units after two withdrawals while the host emptied the stack. Five consecutive runs of the corrected test conserved inventory. The Lua suite also checks a partially accepted construction delivery, a missing backpack, a moving deck, missing hull, duplicate scrap and rejoin, early landing, obstructed respawn and default-on markers.
- Run `python tests/epic_local.py path/to/caretaker-coop.exe --timing` to sample 100 round trips after ten warmups. One same-PC comparison using the simulated ordered relay measured 48.90 ms median and 78.88 ms p95 with the 0.4.4 worker, then 12.69 ms and 20.44 ms with shorter sleeps. Later runs reached 25.54 ms median. The measurement excludes Voyage and internet routing. Actual gameplay ping includes both.
- For local diagnostics, run `python tools/watch_session.py "path/to/Voyage/Binaries/Win64" .local/watch --hours 1`. It copies mod log lines and records numerical seat metrics. Keep logs private because they can include local paths. Create an empty `stop` file in the output directory to end capture early.

## Crew, physics and withdrawals in 0.4.4 on 2026-12-17

- Run `python tests/latency.py path/to/caretaker-coop.exe` for the encrypted loopback benchmark. With ten warmups and 100 round trips per binary, 0.4.3 measured 25.63 ms median and 32.34 ms p95. The Windows notification build measured 8.35 ms median and 13.14 ms p95. The benchmark includes file exchange and excludes Voyage, rendering, Epic and the internet.
- `tests/outage.py` reproduces an early read after file creation by holding the writer open before the first byte and after flushing. The bridge waits for a complete message, delivers it once and resumes traffic in both directions after a dropped connection.
- `tests/crew_lan.py` ran four release bridges with independent Lua VMs and simulated inventories. Two players each took the last eight units. Exactly one received eight, and all four kept their previous five each. Two requests for five out of seven then increased total holdings by exactly seven. A builder drew three parts from seat four after two helpers lacked them. A simulated driver sent 101 hull samples over 100 metres with a 90 degree heading change and a competing driver. The other three receivers agreed on the final position, velocity, controls and owner.
- `tests/test_project.py` exercises stale and duplicate receipts, compass directions, stale crew cards, repeated scrap, F8 teardown and same-location crate respawn with simulated actors. The launcher preview showed four simulated seats, including an overdue movement update.
- `python tests/quest_world.py --steam --sync` ran one Steam instance and a scripted peer on a copied checkpoint. The game attached the peer's repair tool and electrical socket, showed the compass above the action, applied quest and inventory changes, resumed an anchored helm and transferred an identical F8 checkpoint. The game simulated a thrown loot crate, welded it to the deck and removed it on a remote scrap message. The seven original save and Steam metadata hashes matched.
- No second rendered player participated. Check contested withdrawals with real UI timing, player blocking, thrown impacts, live cable connections, respawn after death, moving deck passengers, construction placement and deconstruction on separate PCs. Matching by item count cannot preserve every per-item attribute. Anonymous crate history is session-local and can miss moved or streamed-out objects.

## Synchronization in 0.4.3 on 2026-12-17

The overlap tests in `tests/gameplay.lua` reproduced four failures on the previous handlers. An unpolled crate withdrawal disappeared during a refresh, a malformed pose stole the helm, a completion was dropped before its quest loaded, and unsolicited building parts were credited. Run `python tests/test_project.py Gameplay.test_overlap` to exercise the fixes.

The four-VM LAN test now edits the reflected crate through both guest polls. The builder starts with ten parts, two nearer helpers have none and the fourth player has seven. The final counts must be 13, 0, 0 and 4. These use Lua stand-ins and real Rust processes. The test does not render a finished module.

With the current scripts installed and Voyage closed, run `python tests/quest_world.py --steam --sync` against a **disposable** test1 checkpoint at the dock with the anchored barge, three completed quests, Rags to Riches at zero plastic and rubber, and a stack of at least two items. This copies the world, starts one Steam game and scripts a local peer. Wait at least 45 seconds in the world, inspect the journal and backpack, then exit normally. Assertions check records under the printed test directory.

On the test PC, the host accepted one task call from two messages. Plastic progressed from 0 to 4 to 10, rubber stayed at 0 and the mandatory Vessel of Tomorrow departure was still open. The teammate withdrew and returned an electric cable (49, 48, 49). An unrelated material reply added nothing. The anchored barge followed six peer updates and resumed host snapshots after timeout. The received checkpoint matched the host file, and all seven original save and Cloud file hashes were unchanged. This leaves underway sailing, simultaneous last-item withdrawal, interrupted material delivery, module placement and a full multi-PC playthrough open.

## Launcher update tests

The offline tests use temporary signing keys and cover numeric release ordering, incomplete releases, HTTPS redirects, corrupted data, downgrades, self-test failure and offline fallback. Official builds use the [GitHub releases API](https://docs.github.com/en/rest/releases/releases#list-releases), SHA-256 and [Windows CNG](https://learn.microsoft.com/en-us/windows/win32/api/bcrypt/nf-bcrypt-bcryptverifysignature) with a pinned ECDSA P-256 public key. Update signatures are separate from Windows Authenticode. Only the standalone EXE is an update payload for either installation format.

For official releases use `python tools/package.py --public-player --sign-update`. Publish the generated update.json alongside the EXE, portable ZIP and SHA256SUMS.txt on the matching numeric vX.Y.Z tag. The private key in .local/release-signing is protected by Windows DPAPI for the signing user. Keep it private and backed up with its Windows profile. Replacing it breaks the update chain. Forks must initialize their own key once using tools/sign_update.py --initialize, change the public key and repository in updates.py and distribute their own initial launcher. Plain development builds skip updates.

Before publishing a patch release, run `python tests/update_package.py --dist`. After publication, use `--github` instead. Both simulate a launcher one patch behind in an isolated cache, run the signed EXE's actual self-test and simulate an outage. Append `--open` to launch the downloaded GUI for inspection. The tests require the matching release files under dist.

## Desktop and quest verification on 2026-12-17

With the 0.4.0 launcher running from source, a test fixture restricted the discovery bucket and accepted identities to two test peers. The Windows Join screen found the Ubuntu host, reserved a seat and started the Steam guest with the same world hash. A second ordinary Voyage launch with a separate user directory exited with code 53. Only one rendered world started. The Ubuntu endpoint then provided scripted traffic.

The host transport stopped without a handoff. The guest closed automatically about 47 seconds later and the launcher restarted Steam as seat 1. The mod notice required acknowledgement on both launches. The old host rediscovered the game, reconnected with the rotated session details and received a matching 263,692-byte checkpoint. Game logs reported a visible remote actor with a valid animation instance. The peer received boat, NPC, charge, cable, position, animation, swarm and weather messages. Delivery alone cannot confirm the resulting gameplay on another screen.

The guest and promoted host each showed level 2 with 328 XP and an empty backpack. The quest journal showed Vessel of Tomorrow and Rags to Riches open. From Darkness, Light, Where Waters Wait and Light the Way Home were completed. The vessel had four optional tasks checked and its departure task open. The recycler showed iron 15/10, plastic 0/10 and rubber 0/10. Both runs loaded the same quest flags.

**Reproduced and fixed for 0.4.1** A scripted Epic peer sent an iron task that was already complete and a plastic task completion. CompleteTask reported success but the 0.4.0 journal stayed at 0/10 plastic. The new Lua code reads active recycling Blueprint instances scoped to that quest. A new Steam run with two loopback bridges received plastic 4 followed by 2, showed 4/10, then reached 10/10 on a remote completion. Rubber remained at zero. The host checkpoint, the peer copy and the world reloaded from that copy matched byte for byte (263,213 bytes). The reloaded HUD still showed 10/10. Six single-player files and Steam Cloud metadata matched their pre-test hashes. A temporary install also verified the 0.4.0 script backup and upgrade.

To reproduce with Voyage closed, use the development prerequisites in [EPIC.md](EPIC.md), a preinstalled mod and a disposable test1 checkpoint. Run `python tests/steam_room.py --desktop`, join the printed QA room and acknowledge the game notice. Create empty files named `loss` and later `finish` in the printed test directory to stop the host and then end peer traffic. Close the game and launcher. For the recycling check, run `python tests/quest_world.py --steam` using a copy with plastic and rubber at zero. Create `partial` then `complete` in the printed directory while observing the HUD. Request a checkpoint, wait for the transfer, then close Voyage. Run the same command with the previous quest directory name as an additional argument to load the guest checkpoint. These are opt-in real-game tests. Use only disposable profiles.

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
