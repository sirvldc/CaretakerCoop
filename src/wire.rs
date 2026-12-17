use super::*;
use snow::TransportState;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::mpsc::{self, SyncSender};
use std::sync::{Arc, Mutex};

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
pub type Tx = SyncSender<Arc<Vec<u8>>>;
pub enum Event {
    #[cfg(windows)]
    Mailbox,
    Connect(u8, u64, Tx, std::net::IpAddr),
    Data(u8, u64, Vec<u8>),
    Closed(u8, u64),
}
fn read<'a>(stream: &mut impl Read, buf: &'a mut [u8]) -> Result<&'a [u8]> {
    let mut len = [0; 2];
    stream.read_exact(&mut len)?;
    let buf = buf
        .get_mut(..u16::from_be_bytes(len) as usize)
        .ok_or("oversized frame")?;
    stream.read_exact(buf)?;
    Ok(buf)
}
fn write(stream: &mut TcpStream, data: &[u8]) -> Result<()> {
    stream.write_all(&u16::try_from(data.len())?.to_be_bytes())?;
    stream.write_all(data)?;
    Ok(())
}
const PROTOCOL: &[u8] = b"CaretakerCoop/4/27464364";
fn handshake(socket: &mut TcpStream, me: u8, key: &[u8; 32]) -> Result<(u8, TransportState)> {
    let builder = snow::Builder::new("Noise_NNpsk0_25519_ChaChaPoly_BLAKE2s".parse()?)
        .prologue(PROTOCOL)
        .psk(0, key);
    let mut out = [0; 128];
    let mut plain = [0; 128];
    let mut hs = if me == 1 {
        builder.build_responder()?
    } else {
        builder.build_initiator()?
    };
    if me != 1 {
        let n = hs.write_message(&[me], &mut out)?;
        write(socket, &out[..n])?;
    }
    let input = read(socket, &mut out)?;
    if hs.read_message(input, &mut plain)? != 1 {
        return Err("invalid hello".into());
    }
    let id = plain[0];
    if me == 1 {
        if !(2..=4).contains(&id) {
            return Err("invalid slot".into());
        }
        let n = hs.write_message(&[1], &mut out)?;
        write(socket, &out[..n])?;
    } else if id != 1 {
        return Err("invalid host".into());
    }
    Ok((id, hs.into_transport_mode()?))
}
pub fn probe(addr: SocketAddr, me: u8, key: &[u8; 32]) -> Result<()> {
    if !(2..=4).contains(&me) {
        return Err("invalid guest seat".into());
    }
    let wait = Duration::from_secs(if std::env::var_os("CC_EPIC_ID").is_some() {
        8
    } else {
        1
    });
    let mut socket = TcpStream::connect_timeout(&addr, wait)?;
    socket.set_read_timeout(Some(wait))?;
    socket.set_write_timeout(Some(wait))?;
    handshake(&mut socket, me, key)?;
    Ok(())
}

pub fn run(
    mut socket: TcpStream,
    me: u8,
    key: [u8; 32],
    token: u64,
    bus: SyncSender<Event>,
) -> Result<()> {
    socket.set_nodelay(true)?;
    socket.set_read_timeout(Some(Duration::from_secs(10)))?;
    socket.set_write_timeout(Some(Duration::from_secs(8)))?;
    let (id, transport) = handshake(&mut socket, me, &key)?;
    let state = Arc::new(Mutex::new(transport));
    let writer = Arc::clone(&state);
    let mut target = socket.try_clone()?;
    let (tx, rx) = mpsc::sync_channel::<Arc<Vec<u8>>>(9216);
    bus.send(Event::Connect(id, token, tx, socket.peer_addr()?.ip()))?;
    thread::spawn(move || {
        let _ = send_frames(&mut target, &writer, &rx);
        let _ = target.shutdown(std::net::Shutdown::Both);
    });
    let mut plain = vec![0; 65535];
    let mut encrypted = vec![0; 65535];
    let mut socket = std::io::BufReader::with_capacity(16384, socket);
    let mut bytes = 0;
    let mut window = Instant::now();
    while let Ok(buf) = read(&mut socket, &mut encrypted) {
        let Ok(n) = state.lock().unwrap().read_message(buf, &mut plain) else {
            break;
        };
        if window.elapsed() >= Duration::from_secs(1) {
            bytes = 0;
            window = Instant::now()
        }
        bytes += n.max(256);
        if bytes > if me == 1 { 2_000_000 } else { 64_000_000 } {
            break;
        }
        if n > 0
            && bus
                .send(Event::Data(id, token, plain[..n].to_vec()))
                .is_err()
        {
            break;
        }
    }
    bus.send(Event::Closed(id, token))?;
    Ok(())
}

// Keep each encrypted frame independent for replay and authentication. Send
// the length and payload together, draining only packets already waiting.
fn send_frames(
    target: &mut impl Write,
    writer: &Mutex<TransportState>,
    rx: &mpsc::Receiver<Arc<Vec<u8>>>,
) -> Result<()> {
    const BURST: usize = 8192;
    let mut out = vec![0; BURST + 2 + u16::MAX as usize];
    while let Ok(mut packet) = rx.recv() {
        let mut end = 0;
        loop {
            let n = writer
                .lock()
                .unwrap()
                .write_message(&packet, &mut out[end + 2..])?;
            out[end..end + 2].copy_from_slice(&u16::try_from(n)?.to_be_bytes());
            end += 2 + n;
            if end >= BURST {
                break;
            }
            match rx.try_recv() {
                Ok(next) => packet = next,
                Err(_) => break,
            }
        }
        target.write_all(&out[..end])?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn bounded_read_rejects_bad_frames() {
        let mut buf = [0; 128];
        assert!(read(&mut Cursor::new([0, 129]), &mut buf).is_err());
        assert!(read(&mut Cursor::new([0, 2, 1]), &mut buf).is_err());
    }

    #[derive(Default)]
    struct Writes(Vec<u8>, usize);
    impl Write for Writes {
        fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
            self.0.extend_from_slice(data);
            self.1 += 1;
            Ok(data.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn burst_preserves_each_authenticated_frame_in_order() -> Result<()> {
        let builder = || {
            snow::Builder::new("Noise_NNpsk0_25519_ChaChaPoly_BLAKE2s".parse().unwrap())
                .prologue(PROTOCOL)
                .psk(0, &[7; 32])
        };
        let mut a = builder().build_initiator()?;
        let mut b = builder().build_responder()?;
        let mut buf = [0; 128];
        let n = a.write_message(&[2], &mut buf)?;
        b.read_message(&buf[..n], &mut [0; 128])?;
        let n = b.write_message(&[1], &mut buf)?;
        a.read_message(&buf[..n], &mut [0; 128])?;
        let (tx, rx) = mpsc::channel();
        let data = [
            vec![],
            vec![1; 55],
            vec![2; 1000],
            vec![3; 60000],
            vec![4; 12],
        ];
        for msg in &data {
            tx.send(Arc::new(msg.clone()))?;
        }
        drop(tx);
        let mut output = Writes::default();
        send_frames(&mut output, &Mutex::new(a.into_transport_mode()?), &rx)?;
        assert_eq!(output.1, 2);
        let mut stream = output.0.as_slice();
        let mut peer = b.into_transport_mode()?;
        let mut cipher = vec![0; 65535];
        let mut plain = vec![0; 65535];
        for expected in data {
            let n = peer.read_message(read(&mut stream, &mut cipher)?, &mut plain)?;
            assert_eq!(plain[..n], expected);
        }
        assert!(stream.is_empty());
        Ok(())
    }
}
