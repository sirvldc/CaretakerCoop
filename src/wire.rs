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
fn read(stream: &mut TcpStream) -> Result<Vec<u8>> {
    let mut len = [0; 2];
    stream.read_exact(&mut len)?;
    let mut buf = vec![0; u16::from_be_bytes(len) as usize];
    stream.read_exact(&mut buf)?;
    Ok(buf)
}
fn write(stream: &mut TcpStream, data: &[u8]) -> Result<()> {
    stream.write_all(&u16::try_from(data.len())?.to_be_bytes())?;
    stream.write_all(data)?;
    Ok(())
}
const PROTOCOL: &[u8] = b"CaretakerCoop/3/27024100";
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
    let input = read(socket)?;
    if input.len() > 128 || hs.read_message(&input, &mut plain)? != 1 {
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
        let mut out = vec![0; 65535];
        for packet in rx {
            let Ok(n) = writer.lock().unwrap().write_message(&packet, &mut out) else {
                break;
            };
            if write(&mut target, &out[..n]).is_err() {
                break;
            }
        }
        let _ = target.shutdown(std::net::Shutdown::Both);
    });
    let mut plain = vec![0; 65535];
    let mut bytes = 0;
    let mut window = Instant::now();
    while let Ok(buf) = read(&mut socket) {
        let Ok(n) = state.lock().unwrap().read_message(&buf, &mut plain) else {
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
