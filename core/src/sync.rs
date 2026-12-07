//! Locking that survives a panic elsewhere. A panic caught at the FFI boundary leaves any lock it held poisoned,
//! and `lock().unwrap()` would then panic on every later call; the data is still memory-safe, so keep serving it.

use std::sync::{Mutex, MutexGuard, PoisonError};

pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}
