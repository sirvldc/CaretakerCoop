//! Wake the Windows bridge as soon as the game publishes out.msg. The
//! ordinary exchange loop still handles missed events and unsupported drives.
use crate::wire::Event;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::sync::mpsc::{SyncSender, TrySendError};

#[link(name = "kernel32")]
extern "system" {
    fn FindFirstChangeNotificationW(path: *const u16, subtree: i32, filter: u32) -> isize;
    fn FindNextChangeNotification(handle: isize) -> i32;
    fn FindCloseChangeNotification(handle: isize) -> i32;
    fn WaitForSingleObject(handle: isize, timeout_ms: u32) -> u32;
}

pub fn watch(dir: &Path, bus: SyncSender<Event>) {
    let path: Vec<u16> = dir.as_os_str().encode_wide().chain([0]).collect();
    let _ = std::thread::Builder::new()
        .name("mailbox".into())
        .spawn(move || {
            const FILE_NAME: u32 = 1;
            const WAIT_OBJECT_0: u32 = 0;
            const WAIT_TIMEOUT: u32 = 258;
            // SAFETY: path is a NUL-terminated UTF-16 buffer alive throughout
            // this call. Only this worker accesses the returned change handle.
            let handle = unsafe { FindFirstChangeNotificationW(path.as_ptr(), 0, FILE_NAME) };
            if handle == -1 {
                return;
            }
            loop {
                // SAFETY: the valid notification handle stays open until loop exit.
                match unsafe { WaitForSingleObject(handle, 1000) } {
                    WAIT_OBJECT_0 => {
                        // Re-arm before notifying so a rename during exchange wakes us again.
                        if unsafe { FindNextChangeNotification(handle) } == 0 {
                            break;
                        }
                    }
                    WAIT_TIMEOUT => {}
                    _ => break,
                }
                if matches!(
                    bus.try_send(Event::Mailbox),
                    Err(TrySendError::Disconnected(_))
                ) {
                    break;
                }
            }
            // SAFETY: no other thread owns or waits on this handle.
            unsafe {
                FindCloseChangeNotification(handle);
            }
        });
}
