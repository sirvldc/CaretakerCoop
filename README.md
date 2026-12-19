# CaretakerCoop 0.4.18

**Updating from 0.4.2 or newer?** Close Voyage and reopen the launcher on each PC. Confirm everyone sees **0.4.18** before hosting or joining.

[**Download the Windows launcher**](https://github.com/sirvldc/CaretakerCoop/releases/download/v0.4.18/CaretakerCoop-Windows-x64.exe) · [Release files and checksums](https://github.com/sirvldc/CaretakerCoop/releases/tag/v0.4.18) · [Report a bug](https://github.com/sirvldc/CaretakerCoop/issues)

Play with up to three friends online or on a trusted LAN. The launcher includes the Rust networking bridge, Lua mod and UE4SS. No Python, Rust or separate mod loader installation is required. This experimental Windows executable has no Authenticode certificate. Keep your security protections enabled and use a disposable world.

**Experimental four-seat build for The Last Caretaker on Windows x64.** This unofficial mod targets Steam app 1783560, build 27464364, Unreal Engine 5.8. The launcher checks the Steam build before installation. Read [the test record](TESTING.md) before trusting a world to this build. A full multi-PC playthrough is still outstanding.

## Changes in 0.4.18

- A nearby dropped electrical or data lead can now become a grabbable cable even if the other player created it. This requires a matching release message. A preview alone cannot create a cable, and occupied sockets are left alone.
- The fabricator sends power changes. Its queue controls the switch between standby and active operation locally. A rejected setting no longer gets sent back as a local edit.
- Opening Escape hands off boat and player updates to the game-thread timer as soon as the world pauses. The game still owns the menu and the pause state.

## Playing together on 0.4.18

Use the official 0.4.18 build on every PC. Its public games appear separately from older versions and the standalone preview. If you tried the preview, open the official launcher to get updates again.

- Loose station data cables use a remote visual while one end is free. Reconnection checks both sockets. A failed request clears its preview. Removing a shared electrical or data lead no longer issues a second inventory grant from the observing PC.
- Nearby dropped items use the originating spawn request when available, then the closest unclaimed match of the same type.
- Loose electrical leads show a plug at the teammate's hand. Dropped ends use deck coordinates when they land aboard. Reconnecting a mounted lead updates both its missing plug and the socket connection.
- A replacement mooring on the same cleat clears the old rope. Mooring lines and cable previews follow their endpoints without adding another physics constraint. Straight replacement segments can pass through obstacles.
- Brief gaps in ladder updates keep the previous pose for up to 280 ms. A displaced character switches to a fallback climb animation.
- Remote forklifts follow the deck, show the driver at the controls and send fork and steering movement. Collision is disabled on the remote copy while driven. Loaded forklifts in waves still need testing on two PCs.

Some summoned enemies still lack combat health. The actual appearance of a cable, climbing hands and torch brightness can vary between players.

An electrical lead disconnected and reattached on 0.4.9 could crash the guest. The player laying a new lead keeps its native cable. Other players link available, compatible sockets and see a straight span between them. The original cable can have a different shape. The replica has no physical cable to grab or refund.

The host sends migration checkpoints in small pieces alongside movement and interactions. The initial download still transfers the whole world before joining. A new checkpoint becomes eligible for migration after the receiver verifies its hash. If the host disappears mid-transfer, recovery uses the last complete checkpoint.

The guest keeps the boat in place during brief interruptions and smooths the first movement when updates resume. A missing remote mooring line is drawn between the two sockets. Only the original rope applies tension. A newly unreeled electrical lead can be shown at the battery without spawning a second loose object. Generator sync recognizes dock panels and barge sockets. A lead stays visible when a pistol moves from the backpack into the hand. Tool motion reuses the attached mesh. Headlamps now follow the player's horizontal look direction as well as pitch.
The guest filters large one-frame boat corrections, and the mod suspends gameplay callbacks when a character dies. **F6** still attempts revival on checked ground without leaving the world. The native **Continue From Last Backup** button reloads a checkpoint. Guest changes after that checkpoint may be lost.

Remote headlamps now cast a spotlight with the player's aim. Held electrical leads have a separate visual even if the local cable still appears reeled in. Battery and solar leads can reuse their original actors and sockets. Fixed generator wires wait five seconds before reporting an unplug so a quick rebuild on the same pair can keep the original route. If the game has already removed the mounted wire, the mod draws a direct span between the reconnected sockets. Bends, clamps, construction costs and power flow can still differ between games.

On a moving boat, Escape holds your position relative to the deck while the game continues. The host now tracks swarm deaths separately for each enemy that uses a slot. Joining players receive the current swarm templates. Missing shark copies spawn at host coordinates. The mod also attempts to restore missing basketballs and supported attached deck containers. If a battery lead is missing locally, a visual cable can show the other player's interaction. That visual alone does not carry electricity.

Reopen the launcher on every PC before joining. **Launchers from 0.4.2 through 0.4.12 update automatically.** Online discovery separates versions so everyone uses the same interaction and item messages. Use the same version on LAN too.

- To try a lower ping with trusted friends, turn off **Public** on both PCs and check **Direct P2P (shares IP)** before hosting or joining by invitation. This reveals your IP address to peers. Epic can fall back to a relay. Leave it off to keep using relays. Public games always use relays.
- Enter an optional display name before hosting or joining. Teammate names and distances appear by default, even through walls. Off-screen markers show direction and elevation. **F7** hides or shows the markers for this session. The launcher shows seat, name, role, movement updates per second, ping and jitter. Ping includes both games and the network. A linked player may still be loading.
- Remote players mirror supported equipped tools, hand targets, cable ends and some grinding effects. Effects depend on which assets are loaded. Their capsules block pawns and physics bodies. Fast throws use local gravity and collision before the landing is synchronized. Contact can still differ between machines.
- Checkpoint and respawn guards filter temporary removals. During a session the host shares recent scrap locations with late joiners. Only matching anonymous loot near the recorded location is eligible for cleanup. This history is bounded and clears on a world restart.
- At the death screen, **F6** requests an experimental revive at a recent walking position in the same world. Deck locations follow the current hull. If there is no safe loaded floor or headroom, recovery leaves the death screen open. This does not change the normal load buttons.
- Every 15 seconds players share completed quests and confirmed steps on active quests. A delayed quest waits for the local journal.
- Crate and backpack edits wait for a receipt. A refresh arriving between polls preserves the player's change. The host corrects a contested withdrawal when the surplus is still identifiable in the guest backpack. Wait for the count to settle before spending, moving or dropping those items.
- A driver keeps control when another seat sends a competing pose. A disconnected driver releases the helm. Give the boat a moment to settle before taking over.
- For shared construction, stay within 15 metres of the blueprint. If a helper has no parts, the builder tries another nearby teammate. Each request accepts one matching reply.

## Automatic updates

**Using 0.4.1 or earlier?** Download the 0.4.18 launcher above and run it once. Keep opening that EXE or the extracted portable launcher. Both official builds check this project's GitHub releases at startup, including prereleases with a signed update manifest. No GitHub login is needed. The version shown in the launcher is the version actually running.

When an update is available, the launcher downloads it, verifies its signature and SHA-256 digest, runs a local self-test and opens the new version automatically. Active games and networking workers never start the updater. If the check or download fails, the launcher uses the last verified local copy or the original installation. Try again by reopening the launcher.

Updates live in `%LOCALAPPDATA%\CaretakerCoop\Updates`. The original EXE or ZIP folder is preserved, so an existing shortcut still works. Each cached release takes about 50 MB. With the launcher and game closed, you can remove older update folders here. Leave the separate co-op profiles and backups intact. On Host or Join, the launcher backs up recognized older scripts before updating them. Modified scripts require manual review.

**Quest progress** The Rags to Riches recycling objectives now share the highest observed count for each material up to the target of 10. Simultaneous contributions may be undercounted. Individual task counters in other quests can still differ between players. Checkpoint recovery returns to the last received world state.

## Play over the internet

1. With Voyage closed, each player runs the supplied Windows launcher. Leave **Online** and **Public** checked. The launcher downloads and verifies the [Epic runtime](EPIC.md) on first use and signs in with a device identity. No Developer Portal setup, password, invite code or port forwarding is required.
2. **Host** selects a disposable world save, enters a recognizable game name and clicks **Host public game**. Avoid account files. Anyone who finds the listing can join, receive a copy of the world including its metadata and change shared state. Leave personal information out of game names.
3. **Join** automatically searches for games. Select your host and click **Join game**. The host assigns a seat. If the game is new, give Epic a few seconds or click **Refresh**. A full or offline game can remain listed temporarily. Only load worlds from hosts you trust. Names are not unique.
4. Review the game's mod notice and leave the launcher running. Keep **Auto migration** enabled for checkpoint recovery. A promoted guest hosts publicly under the same game name with a new owner ID. The game restarts and unsaved changes can be lost.

For a **private session**, turn off **Public** on all PCs. Host, copy the invitation and share it privately. Each guest selects **Join**, pastes the invitation and chooses a different seat from 2 to 4. After migration, use the new host's invitation to rejoin.

## Start a LAN session

1. Each player needs their own PC, Steam installation and copy of the game. Close Voyage. Everyone should download and run **CaretakerCoop-Windows-x64.exe** from the same release. If using the portable ZIP instead, extract the entire folder and run **CaretakerCoop.exe**. The separate hyphenated executable inside the ZIP is the networking process.
2. Turn off **Online** on each launcher. On the host, select **Host → Select save…** and choose a disposable world `.sav` from the numeric Steam ID folder under `%LOCALAPPDATA%\Voyage\Saved\SaveGames`. Avoid Account files. The launcher copies the selected world into its own profile. The save limit is 32 MiB.
3. Check the detected LAN IPv4 address and click **Install and host**. Use **Copy** to share the invitation privately. Assign each guest a different seat number from 2 through 4. The host is seat 1. If your PC has several interfaces, select the right address manually or use `0.0.0.0` for all interfaces and share the LAN address separately.
4. Guests select **Join → Paste**, enter the host's LAN address if the field is still blank, select their assigned seat and click **Install and join**. The guest waits for a verified copy of the host world before starting Steam. Everyone should review the game's mod notice and leave the launcher running. The mod loads the co-op world automatically once the menu is available.
5. Check the launcher for all expected seats. Stay close together in a loaded area for initial testing. If someone disconnects, pause interactions until everyone reconnects. A disconnected player or early use of a disputed item can still leave different counts.

Use a trusted private network with TCP 47836 reachable on the host. LAN mode uses direct connections and leaves your firewall settings unchanged. Keep the invitation private. Anyone with it can try to join an open seat and receive a copy of the host save, including its embedded metadata. The shared secret authenticates the group. Participants can change shared game state. Do not expose the port publicly or accept files from untrusted hosts.

## Save, reconnect and change hosts

- The host requests an initial checkpoint after about 30 seconds in the active session and another every five minutes. **F8** requests one sooner and restarts the five-minute timer on success. A host failure can lose changes since the last fully received checkpoint. Wait for the checkpoint time to advance and for guests to receive the new copy. Exit the game before closing the launcher. Guest times initially reflect the starting world.
- For another session choose **Host → Resume latest**. Confirm that the world ID and timestamp match. Select a specific `CC_Checkpoint.sav` manually if needed. In public mode guests find the game again through Join. In private mode send the new invitation and reuse each player's seat. Selecting a single-player save again creates a new co-op world ID.
- The Rust bridge retries a broken connection. The same running bridges can replay missed events within a limit of 8,192 messages or 4 MiB per link. If recovery fails, exit and rejoin from the latest checkpoint. A restarted game can lose changes since that checkpoint.
- Leave **Auto migration** enabled on every PC for automatic recovery. The host launcher shows a backup seat once a guest has received a world copy. If the host exits normally, the backup restarts Voyage as seat 1 and other participating guests reconnect to the successor. Follow the normal mod notice on each launch. Private hosts can copy the rotated invitation for late arrivals. Only LAN mode needs TCP 47836 reachable on the backup PC.
- After a host crash, the backup waits 35 seconds after detecting a disconnect. Followers check the new host's invitation key before restarting. A short interruption allows ordinary reconnection. There is a loading screen and the world rolls back to the last received checkpoint. Guest inventory may have a newer timestamp.
- The backup should leave through the game with its launcher running so the host can pick a replacement. If the designated backup disappears unexpectedly for 15 seconds after link loss, the original bridge stops hosting to avoid two active hosts. A network partition can trigger this even when both games are open. Check the latest checkpoint before continuing. This is a single backup design, with no guarantee during simultaneous failures. If automatic recovery is unsuitable for the network, turn it off on all PCs before starting.
- For **manual takeover**, stop the previous host and exit the old session on all PCs. One guest selects **Take over → Use latest copy**, checks the world and time, then hosts again. Players find the new listing or use the new private invitation. The promoted guest moves to seat 1. The previous host can take the vacant guest seat. Keep the local profile files for inventory recovery.

## Files and recovery

**Open profiles** opens `%LOCALAPPDATA%\CaretakerCoop`. Each `crew_<world>_<seat>` folder contains the isolated `Saved\SaveGames\CC_World.sav`, the host's `CC_Checkpoint.sav` when available, `bridge.log`, a `Crew` folder for local player data and received checkpoints, and `History` copies of prior session files. Keep this folder backed up. Inventory and world files are saved separately and may represent different moments. History and backups accumulate on disk.

The installer backs up the Win64 files, save folders and configuration under `Backups` before adding UE4SS to a clean installation. It refuses incompatible loader layouts. The installer uses the pinned official UE4SS archive bundled with this release. The mod checks the isolated save directory before activating. A normal Steam launch still loads UE4SS while it is installed.

**Remove loader** with Voyage and the bridge closed archives the recognized `dwmapi.dll` and `ue4ss` directory under `Voyage\Binaries\CaretakerCoop-archive-…`. Existing co-op profiles stay in place. Use this before updating the game or switching to a different mod setup. If detection reports an incompatible layout, preserve it and check which mods are installed.

For diagnostics check `bridge.log` in the profile and `Voyage\Binaries\Win64\ue4ss\UE4SS.log` in the Steam installation. If the launcher waits for the world, check the game for a prompt. If it waits for the network, check the address, invitation, free seat and build. Never post saves, invitation codes or unredacted logs publicly.

## Development

The Lua scripts use UE4SS reflection. The Rust bridge exchanges ordered events over TCP with Noise NNpsk0, a 256-bit invitation key, versioned handshake and SHA-256 checkpoint verification. `events.txt` lists network message names. `src/main.rs` enforces destination rules for inventory transfers and selected host-owned events. The launcher is Python with Tk. See [testing and builds](TESTING.md), [credits and licenses](THIRD_PARTY.md) and [GPLv3](LICENSE).
