// One ordered stream per link. A new process starts a fresh stream.
// A reconnect within the same pair of processes replays only the missing suffix.
use super::wire::Result;
use std::collections::VecDeque;
use std::sync::Arc;
const LIMIT: usize = 4 * 1024 * 1024;
const MAX_RECORDS: usize = 8192;

#[derive(Default)]
pub struct Stream {
    pub connected: bool,
    remote: u64,
    received: u64,
    sent: u64,
    bytes: usize,
    recent: VecDeque<Arc<Vec<u8>>>,
}
pub fn epoch() -> u64 {
    let mut b = [0; 8];
    getrandom::getrandom(&mut b).expect("system random");
    u64::from_be_bytes(b).max(1)
}
impl Stream {
    pub fn hello(&self, local: u64) -> Vec<u8> {
        let mut b = vec![6];
        for value in [local, self.remote, self.received] {
            b.extend_from_slice(&value.to_be_bytes())
        }
        b
    }
    pub fn connect(&mut self, local: u64, hello: &[u8]) -> Result<Vec<Arc<Vec<u8>>>> {
        if self.connected || hello.len() != 25 || hello[0] != 6 {
            return Err("unexpected greeting".into());
        }
        let read = |i: usize| u64::from_be_bytes(hello[i..i + 8].try_into().unwrap());
        let (remote, prior, seen) = (read(1), read(9), read(17));
        if remote == 0 {
            return Err("empty peer identity".into());
        }
        if self.remote != remote || prior != local {
            *self = Self {
                connected: true,
                remote,
                ..Default::default()
            };
            return Ok(vec![]);
        }
        let missing = self.sent.checked_sub(seen).ok_or("invalid resume cursor")? as usize;
        if missing > self.recent.len() {
            return Err("reconnect window exceeded".into());
        }
        self.connected = true;
        Ok(self
            .recent
            .iter()
            .skip(self.recent.len() - missing)
            .cloned()
            .collect())
    }
    pub fn disconnect(&mut self) {
        self.connected = false
    }
    pub fn record(&mut self, data: &[u8]) -> Option<Arc<Vec<u8>>> {
        if self.remote == 0 {
            return None;
        }
        self.sent += 1;
        let mut b = Vec::with_capacity(data.len() + 8);
        b.push(1);
        b.extend_from_slice(&self.sent.to_be_bytes());
        b.extend_from_slice(&data[1..]);
        let packet = Arc::new(b);
        self.bytes += packet.len();
        self.recent.push_back(packet.clone());
        while self.bytes > LIMIT || self.recent.len() > MAX_RECORDS {
            self.bytes -= self.recent.pop_front().unwrap().len();
        }
        self.connected.then_some(packet)
    }
    pub fn accept<'a>(&mut self, b: &'a [u8]) -> Result<&'a [u8]> {
        if !self.connected || b.len() < 12 || b[0] != 1 {
            return Err("unexpected data".into());
        }
        let seq = u64::from_be_bytes(b[1..9].try_into()?);
        if seq != self.received + 1 {
            return Err("out of order stream".into());
        }
        self.received = seq;
        Ok(&b[9..])
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    fn pair() -> (Stream, Stream) {
        let (mut a, mut b) = (Stream::default(), Stream::default());
        let h = a.hello(1);
        a.connect(1, &b.hello(2)).unwrap();
        b.connect(2, &h).unwrap();
        (a, b)
    }
    #[test]
    fn replay_once() {
        let (mut a, mut b) = pair();
        let data = [1, 1, 2, 99];
        let first = a.record(&data).unwrap();
        b.accept(&first).unwrap();
        assert!(b.accept(&first).is_err());
        let lost = a.record(&data).unwrap();
        a.disconnect();
        b.disconnect();
        assert!(a.record(&data).is_none());
        let ha = a.hello(1);
        let suffix = a.connect(1, &b.hello(2)).unwrap();
        b.connect(2, &ha).unwrap();
        assert_eq!(suffix.len(), 2);
        assert_eq!(suffix[0], lost);
        for packet in suffix {
            assert_eq!(b.accept(&packet).unwrap(), &data[1..])
        }
    }
    #[test]
    fn new_player_does_not_inherit_history() {
        let (mut a, _) = pair();
        a.disconnect();
        a.record(&[1, 2, 3, 4]);
        assert!(a
            .connect(1, &Stream::default().hello(9))
            .unwrap()
            .is_empty())
    }
    #[test]
    fn reject_gap() {
        let (mut a, b) = pair();
        a.disconnect();
        for _ in 0..=MAX_RECORDS {
            a.record(&[1, 2, 3, 4]);
        }
        assert!(a.connect(1, &b.hello(2)).is_err())
    }
}
