//! Single designated standby, bound to one bridge process, over the authenticated transport.
//! A graceful departure releases the assignment. An unannounced standby loss
//! retires the old listener before the backup may assume authority.
use super::*;
use std::net::Ipv4Addr;

const RETIRE: Duration = Duration::from_secs(15);
const PROMOTE: Duration = Duration::from_secs(35);

#[derive(Clone, Copy, Debug, PartialEq)]
struct Plan {
    seat: u8,
    guest: u64,
    generation: u64,
    addr: Ipv4Addr,
    epic: Option<u128>,
}
impl Plan {
    fn packet(self, op: u8) -> Vec<u8> {
        let mut b = vec![op, self.seat];
        b.extend(self.guest.to_be_bytes());
        b.extend(self.generation.to_be_bytes());
        b.extend(self.addr.octets());
        if let Some(id) = self.epic {
            b.extend(id.to_be_bytes());
        }
        b
    }
    fn parse(b: &[u8]) -> Option<Self> {
        if !matches!(b.len(), 22 | 38) || !(2..=4).contains(&b[1]) {
            return None;
        }
        let addr = Ipv4Addr::new(b[18], b[19], b[20], b[21]);
        if addr.is_unspecified() || addr.is_multicast() || addr.is_broadcast() {
            return None;
        }
        let epic = if b.len() == 38 {
            let id = u128::from_be_bytes(b[22..].try_into().ok()?);
            if id == 0 || !addr.is_loopback() {
                return None;
            }
            Some(id)
        } else {
            None
        };
        Some(Self {
            epic,
            seat: b[1],
            guest: u64::from_be_bytes(b[2..10].try_into().ok()?),
            generation: u64::from_be_bytes(b[10..18].try_into().ok()?),
            addr,
        })
    }
    fn role(self, seat: u8, epoch: u64) -> Option<&'static str> {
        if seat != self.seat {
            Some("follow")
        } else if epoch == self.guest {
            Some("promote")
        } else {
            None
        }
    }
}
pub(super) struct State {
    pub enabled: bool,
    pub epic: Option<u128>,
    plan: Option<Plan>,
    last: Option<Instant>,
    missing: Option<Instant>,
}
impl State {
    pub fn new() -> Self {
        Self {
            enabled: env::var("CC_MIGRATION").as_deref() == Ok("1"),
            epic: None,
            plan: None,
            last: None,
            missing: None,
        }
    }
    fn disconnected(&mut self, offline: bool, now: Instant) -> Duration {
        if !offline {
            self.missing = None;
            return Duration::ZERO;
        }
        now.duration_since(*self.missing.get_or_insert(now))
    }
}
impl Hub {
    fn decision(&self, plan: Plan, planned: bool) -> Result<()> {
        if !self.loaded {
            return Ok(());
        }
        if let Some(role) = plan.role(self.me, self.epoch) {
            let data = snapshot(&self.dir.join("migration.sav"))?;
            let text = format!(
                "{role} {} {:016x} {:x} {}",
                plan.epic
                    .map_or_else(|| plan.addr.to_string(), |id| format!("eos-{id:032x}")),
                plan.generation,
                Sha256::digest(data),
                u8::from(planned)
            );
            atomic(&self.dir.join("transition"), text.as_bytes())?;
        }
        Ok(())
    }
    pub(super) fn control(&mut self, id: u8, b: &[u8]) -> Result<()> {
        match b[0] {
            7 if self.me == 1
                && b.len()
                    == if self.succession.epic.is_some() {
                        25
                    } else {
                        9
                    } =>
            {
                let serial = u64::from_be_bytes(b[1..9].try_into()?);
                let peer = self.peers.get_mut(&id).unwrap();
                if b.len() == 25 {
                    let user = u128::from_be_bytes(b[9..].try_into()?);
                    if user == 0 || Some(user) == self.succession.epic {
                        return Ok(());
                    }
                    peer.epic = Some(user);
                }
                peer.candidate = Some(serial);
            }
            8 if self.me == 1 => {
                let peer = self.peers.get_mut(&id).unwrap();
                if self
                    .succession
                    .plan
                    .is_some_and(|p| p.seat == id && Some(p.guest) == peer.candidate)
                {
                    self.succession.plan = None;
                    self.succession.last = None;
                    self.succession.missing = None;
                }
                peer.candidate = None;
            }
            9 | 10 if id == 1 && self.loaded => {
                let plan = Plan::parse(b).filter(|p| {
                    p.epic.is_some() == self.succession.epic.is_some()
                        && (p.epic.is_none()
                            || (p.seat == self.me) == (p.epic == self.succession.epic))
                });
                self.succession.plan = plan;
                if let Some(p) = plan {
                    if b[0] == 10 {
                        self.decision(p, true)?;
                    }
                }
            }
            _ => (),
        }
        Ok(())
    }
    pub(super) fn succeed(&mut self, stop: bool) -> Result<bool> {
        let now = Instant::now();
        if self.me == 1 {
            if self.succession.plan.is_none() {
                for seat in 2..=4 {
                    let Some(peer) = self.peers.get(&seat) else {
                        continue;
                    };
                    let (Some(guest), std::net::IpAddr::V4(addr)) = (peer.candidate, peer.ip)
                    else {
                        continue;
                    };
                    self.succession.plan = Some(Plan {
                        epic: peer.epic,
                        seat,
                        guest,
                        generation: resume::epoch(),
                        addr,
                    });
                    self.succession.last = None;
                    break;
                }
            }
            let plan = self.succession.plan;
            let lost = plan.is_some_and(|p| {
                self.peers.get(&p.seat).and_then(|v| v.candidate) != Some(p.guest)
            });
            if self.succession.disconnected(lost, now) >= RETIRE {
                atomic(&self.dir.join("retired"), b"standby disconnected")?;
                eprintln!("Standby unreachable. Retiring this host to avoid two active listeners.");
                return Ok(true);
            }
            if stop
                || self
                    .succession
                    .last
                    .is_none_or(|t| t.elapsed() >= Duration::from_secs(1))
            {
                self.succession.last = Some(now);
                let op = if stop { 10 } else { 9 };
                self.queue(1, 0, plan.map_or(vec![op], |p| p.packet(op)));
                atomic(
                    &self.dir.join("standby"),
                    plan.map_or(String::new(), |p| p.seat.to_string())
                        .as_bytes(),
                )?;
            }
        } else if stop {
            self.queue(self.me, 1, vec![8])
        } else {
            let offline = !self.links[1].connected;
            if !offline && self.succession.missing.is_some() {
                let path = self.dir.join("transition");
                if path.exists() {
                    fs::remove_file(path)?;
                }
            }
            if self.succession.disconnected(offline, now) >= PROMOTE {
                if let Some(p) = self.succession.plan {
                    if !self.dir.join("transition").exists() {
                        self.decision(p, false)?;
                    }
                    if p.role(self.me, self.epoch) == Some("promote") {
                        return Ok(true);
                    }
                }
            }
        }
        if stop {
            thread::sleep(Duration::from_millis(350));
            return Ok(true);
        }
        Ok(false)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exclusive_standby() {
        let p = Plan {
            seat: 3,
            guest: 66,
            generation: 87,
            addr: Ipv4Addr::LOCALHOST,
            epic: None,
        };
        assert_eq!(Plan::parse(&p.packet(9)), Some(p));
        assert_eq!(Plan::parse(&p.packet(10)[..21]), None);
        assert_eq!(p.role(3, 65), None);
        assert_eq!(p.role(3, 66), Some("promote"));
        assert_eq!(p.role(2, 66), Some("follow"));
        let relay = Plan {
            epic: Some(23),
            ..p
        };
        assert_eq!(Plan::parse(&relay.packet(10)), Some(relay));
        assert_eq!(Plan::parse(&relay.packet(9)[..37]), None);
        assert_eq!(Plan::parse(&Plan { epic: Some(0), ..p }.packet(10)), None);
    }
    #[test]
    fn short_outage_resets_grace() {
        let mut s = State::new();
        let t = Instant::now();
        s.disconnected(true, t);
        assert!(s.disconnected(true, t + Duration::from_secs(12)) < RETIRE);
        s.disconnected(false, t + Duration::from_secs(13));
        assert_eq!(
            s.disconnected(true, t + Duration::from_secs(14)),
            Duration::ZERO
        );
        let elapsed = s.disconnected(true, t + Duration::from_secs(30));
        assert!(elapsed >= RETIRE && elapsed < PROMOTE);
    }
}
