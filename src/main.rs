#[cfg(windows)]
mod mailbox;
mod resume;
mod succession;
mod wire;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    env, fs,
    net::{SocketAddr, TcpListener, TcpStream},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicUsize, Ordering},
        mpsc, Arc,
    },
    thread,
    time::{Duration, Instant},
};
use wire::{Event, Result, Tx};

const MAX_SAVE: usize = 32 * 1024 * 1024;
const MAX_BATCH: usize = 56_000;
const EVENTS: &str = include_str!("../events.txt");
// Never fan out a transfer or a request that spends a player's resources.
fn routed(src: u8, dst: u8, line: &str) -> bool {
    if !(1..=4).contains(&src) || dst > 4 || dst == src || !valid(line) {
        return false;
    }
    match line.split('|').next().unwrap_or_default() {
        "ping" | "pong" => dst != 0,
        "glink" => src == 1 || dst == 1,
        "boxshort" => src == 1 && dst != 0,
        "pinv" | "pinvd" | "give" | "needmat" | "givemat" => dst != 0,
        "boxq" | "boxd" | "chargeback" | "npcdone" | "npchit" | "swg" | "swk" | "swe" => dst == 1,
        "npcbite" | "swa" => src == 1 && dst != 0,
        "cargo" | "boxs" | "npcspent" | "npcown" | "npcs" | "npc" | "charge" | "swn" | "swp" | "swd" => {
            src == 1
        }
        _ => true,
    }
}
fn valid(line: &str) -> bool {
    if line.len() > MAX_BATCH || line.bytes().any(|b| b < 32 || b == 127) {
        return false;
    }
    let mut fields = line.split('|');
    let Some(kind) = fields.next() else {
        return false;
    };
    if !EVENTS.split_ascii_whitespace().any(|k| k == kind)
        || fields.next().and_then(|v| v.parse::<u64>().ok()).is_none()
    {
        return false;
    }
    if kind == "pos" {
        for _ in 0..4 {
            if !fields
                .next()
                .and_then(|v| v.parse::<f64>().ok())
                .is_some_and(|x| x.abs() < 1e9)
            {
                return false;
            }
        }
    }
    true
}
fn listen(me: u8, addr: SocketAddr, key: [u8; 32], tx: mpsc::SyncSender<Event>) -> Result<()> {
    if me == 1 {
        let listener = TcpListener::bind(addr)?;
        println!("Hosting on {}", listener.local_addr()?);
        thread::spawn(move || {
            let active = Arc::new(AtomicUsize::new(0));
            for (n, s) in listener.incoming().enumerate() {
                let Ok(s) = s else { continue };
                if active.load(Ordering::Relaxed) >= 10 {
                    continue;
                }
                let (a, t) = (active.clone(), tx.clone());
                a.fetch_add(1, Ordering::Relaxed);
                thread::spawn(move || {
                    if let Err(e) = wire::run(s, me, key, n as u64, t) {
                        eprintln!("Connection refused: {e}")
                    };
                    a.fetch_sub(1, Ordering::Relaxed);
                });
            }
        });
    } else {
        thread::spawn(move || {
            for i in 0.. {
                let result = TcpStream::connect_timeout(&addr, Duration::from_secs(4))
                    .map_err(Into::into)
                    .and_then(|s| wire::run(s, me, key, i, tx.clone()));
                if let Err(e) = result {
                    eprintln!("Connecting to host: {e}")
                }
                thread::sleep(Duration::from_secs(2))
            }
        });
    }
    Ok(())
}

// A Windows reader may still hold the previous mailbox between close and
// rename. Retry just the failed filesystem operation, never a delivered event.
fn mailbox_io<T>(mut op: impl FnMut() -> std::io::Result<T>) -> std::io::Result<T> {
    let start = Instant::now();
    loop {
        match op() {
            Err(e)
                if cfg!(windows)
                    && matches!(e.raw_os_error(), Some(5 | 32 | 33))
                    && start.elapsed() < Duration::from_millis(250) =>
            {
                thread::sleep(Duration::from_millis(5))
            }
            result => return result,
        }
    }
}
fn atomic(path: &Path, data: &[u8]) -> Result<()> {
    let tmp = path.with_extension("part");
    mailbox_io(|| fs::write(&tmp, data))?;
    mailbox_io(|| fs::rename(&tmp, path))?;
    Ok(())
}
fn snapshot(path: &Path) -> Result<Vec<u8>> {
    let len = fs::metadata(path)?.len() as usize;
    if !(64..=MAX_SAVE).contains(&len) {
        return Err("unexpected save length".into());
    }
    let buf = fs::read(path)?;
    if buf.len() != len || !buf.starts_with(&[0xc1, 0x83, 0x2a, 0x9e]) {
        return Err("not a supported Voyage save".into());
    }
    Ok(buf)
}
// Keep each encrypted background chunk inside one EOS payload. Rejoining
// players still get their initial world immediately. A tick never repays
// missed slots in a burst, even if the host was suspended.
// Leave space for live gameplay frames alongside a checkpoint on EOS.
// A slice takes 8 ms to serialize at 96 kB/s, at about 51 kB/s per peer.
const SAVE_SLICE: usize = 768;
const SAVE_INTERVAL: Duration = Duration::from_millis(15);

struct Transfer {
    bytes: Arc<Vec<u8>>,
    offset: usize,
    due: Instant,
}
impl Transfer {
    fn new(bytes: Arc<Vec<u8>>, now: Instant) -> Self {
        Self { bytes, offset: 0, due: now }
    }

    fn next(slot: &mut Option<Self>, latest: &Arc<Vec<u8>>, now: Instant) -> Option<Vec<u8>> {
        let t = slot.as_mut()?;
        if now < t.due {
            return None;
        }
        t.due = now + SAVE_INTERVAL;
        if t.offset < t.bytes.len() {
            let end = (t.offset + SAVE_SLICE).min(t.bytes.len());
            let mut packet = Vec::with_capacity(end - t.offset + 1);
            packet.push(2);
            packet.extend_from_slice(&t.bytes[t.offset..end]);
            t.offset = end;
            return Some(packet);
        }
        // Finish the old hash before starting a newer autosave. Replacing
        // bytes mid-stream would concatenate the two saves on the guest.
        let mut digest = vec![3];
        digest.extend_from_slice(&Sha256::digest(t.bytes.as_slice()));
        *slot = (!Arc::ptr_eq(&t.bytes, latest)).then(|| Self::new(latest.clone(), t.due));
        Some(digest)
    }
}

struct Peer {
    transfer: Option<Transfer>,
    token: u64,
    tx: Tx,
    ip: std::net::IpAddr,
    candidate: Option<u64>,
    epic: Option<u128>,
}
struct Hub {
    me: u8,
    dir: PathBuf,
    save: PathBuf,
    peers: HashMap<u8, Peer>,
    epoch: u64,
    links: [resume::Stream; 5],
    pending: String,
    seed: Vec<u8>,
    checkpoint: Arc<Vec<u8>>,
    incoming: Vec<u8>,
    loaded: bool,
    succession: succession::State,
}
impl Hub {
    fn queue(&mut self, src: u8, dst: u8, data: Vec<u8>) {
        let packet = Arc::new(data);
        for id in 1..=4 {
            if self.me != 1 && id != 1 {
                continue;
            }
            if id == src || (self.me == 1 && dst != 0 && dst != id) {
                continue;
            }
            let link = &mut self.links[id as usize];
            let message = if packet.first() == Some(&1) {
                link.record(&packet)
            } else if link.connected {
                Some(packet.clone())
            } else {
                None
            };
            if let (Some(p), Some(message)) = (self.peers.get(&id), message) {
                if p.tx.try_send(message).is_err() {
                    eprintln!("Disconnecting slow peer {id}");
                    self.peers.remove(&id);
                    link.disconnect();
                    self.pending.push_str(&format!("{id}|left|0\n"));
                }
            }
        }
    }
    fn announce(&mut self, kind: &str, id: u8) {
        println!("{kind} slot {id}");
        self.pending.push_str(&format!("{id}|{kind}|0\n"));
        if self.me == 1 {
            self.queue(id, 0, vec![if kind == "joined" { 4 } else { 5 }, id])
        }
    }
    fn share(&mut self, id: u8) {
        let data: &[u8] = if self.checkpoint.is_empty() {
            &self.seed
        } else {
            &self.checkpoint
        };
        let packets = encode_save(data);
        for packet in packets {
            self.queue(1, id, packet)
        }
    }
    fn publish(&mut self, bytes: Vec<u8>) {
        if self.checkpoint.as_slice() == bytes.as_slice() {
            return;
        }
        self.checkpoint = Arc::new(bytes);
        for (&id, peer) in &mut self.peers {
            if self.links[id as usize].connected && peer.transfer.is_none() {
                peer.transfer = Some(Transfer::new(self.checkpoint.clone(), Instant::now()));
            }
        }
    }

    fn stream_checkpoints(&mut self) {
        let now = Instant::now();
        for id in 2..=4 {
            if let Some(peer) = self.peers.get_mut(&id) {
                if let Some(packet) = Transfer::next(&mut peer.transfer, &self.checkpoint, now) {
                    self.queue(1, id, packet);
                }
            }
        }
    }

    fn event(&mut self, event: Event) -> Result<()> {
        let (id, token, buf) = match event {
            #[cfg(windows)]
            Event::Mailbox => return Ok(()),
            Event::Connect(id, token, tx, ip) => {
                if self.peers.contains_key(&id) {
                    eprintln!("Slot {id} already active");
                    return Ok(());
                }
                if tx
                    .try_send(Arc::new(self.links[id as usize].hello(self.epoch)))
                    .is_err()
                {
                    return Ok(());
                }
                self.peers.insert(
                    id,
                    Peer {
                        transfer: None,
                        token,
                        tx,
                        ip,
                        candidate: None,
                        epic: None,
                    },
                );
                if self.me != 1 {
                    self.incoming.clear()
                }
                return Ok(());
            }
            Event::Data(id, token, b) => (id, token, b),
            Event::Closed(id, token) => (id, token, Vec::new()),
        };
        if self.peers.get(&id).map(|p| p.token) != Some(token) {
            return Ok(());
        }
        let link = &mut self.links[id as usize];
        match buf.first() {
            None => {
                self.peers.remove(&id);
                if link.connected {
                    link.disconnect();
                    self.announce("left", id);
                }
            }
            Some(6) => {
                let suffix = match link.connect(self.epoch, &buf) {
                    Ok(s) => s,
                    Err(e) => {
                        eprintln!("Seat {id}: {e}. Rejoin from the latest checkpoint.");
                        self.peers.remove(&id);
                        link.disconnect();
                        return Ok(());
                    }
                };
                println!("Restoring {} frames for seat {id}", suffix.len());
                for data in suffix {
                    if self.peers[&id].tx.try_send(data).is_err() {
                        self.peers.remove(&id);
                        link.disconnect();
                        return Ok(());
                    }
                }
                self.announce("joined", id);
                if self.me == 1 {
                    self.share(id)
                }
            }
            _ if !link.connected => {}
            Some(7..=10) if self.succession.enabled => self.control(id, &buf)?,
            Some(1) if buf.len() >= 12 && buf.len() <= MAX_BATCH + 11 => {
                let Ok(payload) = link.accept(&buf) else {
                    self.peers.remove(&id);
                    link.disconnect();
                    self.announce("left", id);
                    return Ok(());
                };
                let src = if self.me == 1 { id } else { payload[0] };
                let dst = payload[1];
                if !(1..=4).contains(&src) || dst > 4 || src == dst || src == self.me {
                    return Ok(());
                }
                if let Ok(line) = std::str::from_utf8(&payload[2..]) {
                    if !routed(src, dst, line) {
                        return Ok(());
                    }
                    if dst == 0 || dst == self.me {
                        self.pending.push_str(&format!("{src}|{line}\n"))
                    }
                    if self.me == 1 {
                        let mut b = vec![1, id, dst];
                        b.extend_from_slice(&payload[2..]);
                        self.queue(src, dst, b)
                    }
                }
            }
            Some(2) if id == 1 && self.incoming.len() + buf.len() - 1 <= MAX_SAVE => {
                self.incoming.extend_from_slice(&buf[1..])
            }
            Some(3) if id == 1 => {
                let data = std::mem::take(&mut self.incoming);
                if data.len() < 64
                    || !data.starts_with(&[0xc1, 0x83, 0x2a, 0x9e])
                    || &Sha256::digest(&data)[..] != &buf[1..]
                {
                    return Err("snapshot failed verification".into());
                }
                atomic(&self.dir.join("migration.sav"), &data)?;
                if !self.loaded {
                    atomic(&self.save, &data)?;
                    self.loaded = true;
                    atomic(&self.dir.join("ready"), b"guest")?;
                }
                println!("Checkpoint received ({} bytes)", data.len());
                if self.succession.enabled {
                    let mut eligible = vec![7];
                    eligible.extend_from_slice(&self.epoch.to_be_bytes());
                    if let Some(id) = self.succession.epic {
                        eligible.extend_from_slice(&id.to_be_bytes());
                    }
                    self.queue(self.me, 1, eligible)
                }
            }
            Some(4 | 5) if id == 1 && buf.len() == 2 && (2..=4).contains(&buf[1]) => {
                self.announce(if buf[0] == 4 { "joined" } else { "left" }, buf[1])
            }
            _ => {}
        }
        Ok(())
    }
    fn exchange(&mut self) -> Result<()> {
        let out = self.dir.join("out.msg");
        if out.exists() {
            // A Windows change notification can fire on file creation.
            // Deny shared writes so a producer still filling the mailbox
            // triggers our sharing-violation retry instead of a partial read.
            let batch = mailbox_io(|| {
                let mut options = fs::OpenOptions::new();
                options.read(true);
                #[cfg(windows)]
                {
                    use std::os::windows::fs::OpenOptionsExt;
                    options.share_mode(1); // FILE_SHARE_READ
                }
                std::io::read_to_string(options.open(&out)?)
            })?;
            mailbox_io(|| fs::remove_file(&out))?;
            for line in batch.lines() {
                let Some((dest, line)) = line.split_once('|') else {
                    continue;
                };
                let Ok(dst) = dest.parse::<u8>() else {
                    continue;
                };
                if !routed(self.me, dst, line) {
                    continue;
                }
                let mut b = vec![1, self.me, dst];
                b.extend_from_slice(line.as_bytes());
                self.queue(self.me, dst, b)
            }
        }
        let inbox = self.dir.join("in.msg");
        if !self.pending.is_empty() && !inbox.exists() {
            atomic(&inbox, self.pending.as_bytes())?;
            self.pending.clear()
        }
        if self.pending.len() > 16 * 1024 * 1024 {
            return Err("game stalled, incoming queue full".into());
        }
        Ok(())
    }
}
fn encode_save(data: &[u8]) -> Vec<Vec<u8>> {
    let mut packets: Vec<_> = data
        .chunks(60000)
        .map(|chunk| {
            let mut b = vec![2];
            b.extend_from_slice(chunk);
            b
        })
        .collect();
    let mut end = vec![3];
    end.extend_from_slice(&Sha256::digest(data));
    packets.push(end);
    packets
}
fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    if args == ["key"] {
        let mut b = [0u8; 32];
        getrandom::getrandom(&mut b).map_err(|_| "system RNG failed")?;
        for byte in b {
            print!("{byte:02x}")
        }
        println!();
        return Ok(());
    }
    if args.len() != 4 {
        return Err("Expected SLOT ADDRESS:PORT IO_DIR PROFILE_DIR".into());
    }
    let me = args[0].parse::<u8>()?;
    if !(1..=4).contains(&me) {
        return Err("slot must be 1..4".into());
    }
    let dir = PathBuf::from(&args[2]);
    let profile = PathBuf::from(&args[3]);
    if !profile
        .parent()
        .and_then(Path::file_name)
        .is_some_and(|x| x == "CaretakerCoop")
        || profile.file_name() != dir.file_name()
    {
        return Err("isolated profiles only".into());
    }
    let saves = profile.join("Saved/SaveGames");
    let save = saves.join("CC_World.sav");
    let key = env::var("CC_KEY")?;
    if key.len() != 64 || !key.is_ascii() {
        return Err("bad invitation".into());
    }
    let mut psk = [0; 32];
    for (i, b) in psk.iter_mut().enumerate() {
        *b = u8::from_str_radix(&key[i * 2..i * 2 + 2], 16)?
    }
    if env::var("CC_PROBE").as_deref() == Ok("1") {
        return wire::probe(args[1].parse()?, me, &psk);
    }
    fs::create_dir_all(&saves)?;
    fs::create_dir_all(&dir)?;
    let seed = if me == 1 { snapshot(&save)? } else { vec![] };
    let existing = saves.join("CC_Checkpoint.sav");
    let current = if me == 1 && existing.exists() {
        snapshot(&existing)?
    } else {
        vec![]
    };
    let mut succession = succession::State::new();
    if let Ok(id) = env::var("CC_EPIC_ID") {
        let value = u128::from_str_radix(&id, 16)?;
        if id.len() != 32 || value == 0 {
            return Err("invalid product user".into());
        }
        succession.epic = Some(value);
    }
    let mut hub = Hub {
        me,
        dir: dir.clone(),
        save,
        peers: HashMap::new(),
        epoch: resume::epoch(),
        links: Default::default(),
        pending: String::new(),
        seed,
        checkpoint: Arc::new(current),
        incoming: vec![],
        loaded: me == 1,
        succession,
    };
    let (tx, rx) = mpsc::sync_channel(1024);
    #[cfg(windows)]
    mailbox::watch(&dir, tx.clone());
    listen(me, args[1].parse()?, psk, tx)?;
    if me == 1 {
        atomic(&dir.join("ready"), b"host")?
    }
    let mut last = Instant::now();
    let mut observed = existing.metadata().and_then(|m| m.modified()).ok();
    loop {
        for event in rx.try_iter().take(256) {
            hub.event(event)?
        }
        hub.exchange()?;
        if me == 1 {
            hub.stream_checkpoints();
        }
        if last.elapsed() >= Duration::from_secs(1) {
            hub.queue(me, 0, vec![]);
            let links: Vec<_> = (1..=4)
                .filter(|i| hub.links[*i].connected)
                .map(|i| i.to_string())
                .collect();
            let _ = atomic(&dir.join("network.status"), links.join(",").as_bytes());
            last = Instant::now();
            if me == 1 {
                let file = saves.join("CC_Checkpoint.sav");
                if let Ok(t) = file.metadata().and_then(|m| m.modified()) {
                    if observed != Some(t)
                        && t.elapsed().unwrap_or_default() >= Duration::from_secs(2)
                    {
                        if let Ok(bytes) = snapshot(&file) {
                            hub.publish(bytes);
                            observed = Some(t);
                            println!("Checkpoint scheduled")
                        }
                    }
                }
            }
        }
        let stopping = dir.join("stop").exists();
        if hub.succession.enabled && hub.succeed(stopping)? {
            break;
        }
        if stopping {
            break;
        }
        // Wake on a wire frame or mailbox rename. Timeout covers missed notifications.
        if let Ok(event) = rx.recv_timeout(Duration::from_millis(3)) {
            hub.event(event)?
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mailbox_errors_propagate() {
        let mut calls = 0;
        let result: std::io::Result<()> = mailbox_io(|| {
            calls += 1;
            Err(std::io::ErrorKind::InvalidData.into())
        });
        assert_eq!(result.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
        assert_eq!(calls, 1);
    }
    #[cfg(windows)]
    #[test]
    fn transient_windows_file_lock() {
        let mut attempts = 0;
        let result = mailbox_io(|| {
            attempts += 1;
            if attempts <= 3 {
                Err(std::io::Error::from_raw_os_error([5, 32, 33][attempts - 1]))
            } else {
                Ok(42)
            }
        });
        assert_eq!(result.unwrap(), 42);
        assert_eq!(attempts, 4);
    }
    #[test]
    fn host_authority_for_enemies_and_cargo() {
        for event in ["swn", "swd", "swp", "cargo"] {
            let line = format!("{event}|1|243|19");
            assert!(routed(1, 0, &line));
            assert!(routed(1, 3, &line));
            assert!(!routed(2, 0, &line));
            assert!(!routed(2, 3, &line));
        }
        assert!(routed(2, 1, "glink|1|socket|-|prior"));
        assert!(routed(1, 0, "glink|1|socket|-"));
        assert!(!routed(2, 0, "glink|1|socket|-"));
        assert!(!routed(2, 3, "glink|1|socket|-"));
        assert!(routed(2, 1, "swk|1|243|19"));
        assert!(!routed(2, 0, "swk|1|243|19"));
        assert!(!routed(2, 3, "swk|1|243|19"));
    }
    #[test]
    fn no_broadcast_transfers() {
        for line in ["pinvd|1|iron", "needmat|1|a", "give|1|cable", "givemat|5|x"] {
            assert!(!routed(2, 0, line));
            assert!(routed(2, 3, line));
            assert!(!routed(2, 2, line));
        }
        assert!(routed(2, 3, "ping|1|20"));
        assert!(!routed(2, 0, "pong|1|20"));
        assert!(!routed(2, 3, "boxshort|1|x"));
        assert!(!routed(1, 0, "boxshort|1|x"));
        assert!(routed(1, 3, "boxshort|1|x"));
        assert!(routed(2, 1, "boxd|1|x"));
        assert!(!routed(2, 3, "boxd|1|x"));
        assert!(!routed(2, 0, "boxs|1|x"));
    }
    #[test]
    fn reject_invalid() {
        for v in [
            "pos|1|NaN|0|0|0",
            "exec|1|shutdown",
            "pos|0|0|1|2|3\n",
            "boxd|bad",
        ] {
            assert!(!valid(v))
        }
    }
    #[test]
    fn pose() {
        assert!(valid("pos|12|123.3|-23|1|90"))
    }
    #[test]
    fn background_save_is_paced_and_never_blends_snapshots() {
        let now = Instant::now();
        let first = Arc::new(vec![5; SAVE_SLICE * 2 + 17]);
        let latest = Arc::new(vec![7; 193]);
        let mut pending = Some(Transfer::new(first.clone(), now));
        let one = Transfer::next(&mut pending, &first, now).unwrap();
        assert_eq!(one.len(), SAVE_SLICE + 1);
        assert!(Transfer::next(&mut pending, &first, now).is_none());
        let mut cursor = now + Duration::from_secs(2);
        let mut received = one[1..].to_vec();
        for expected in [first, latest.clone()] {
            loop {
                let packet = Transfer::next(&mut pending, &latest, cursor).unwrap();
                assert!(Transfer::next(&mut pending, &latest, cursor).is_none());
                cursor += SAVE_INTERVAL;
                if packet[0] == 3 {
                    assert_eq!(received, *expected);
                    assert_eq!(&packet[1..], &Sha256::digest(&received)[..]);
                    received.clear();
                    break;
                }
                assert_eq!(packet[0], 2);
                received.extend_from_slice(&packet[1..]);
            }
        }
        assert!(pending.is_none());
    }

    #[test]
    fn chunk_boundary() {
        let bytes = vec![5; 120001];
        let p = encode_save(&bytes);
        assert_eq!(p.len(), 4);
        assert_eq!(p[2], vec![2, 5]);
        assert_eq!(p[3].len(), 33)
    }
}
