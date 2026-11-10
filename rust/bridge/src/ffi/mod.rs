//! The C half of the bridge: four exported functions, the whole ABI (the
//! contract, including the JSON conventions, is documented beside the
//! declarations in `include/tom_bridge.h`).
//!
//! Rules these shims hold themselves to:
//!
//! - **No panic crosses C.** A panic unwinding into C is an abort, and a
//!   poisoned SQLite mutex (one connection poisoned inside a panic handler
//!   elsewhere) makes `lock()` panic. Every body runs under `catch_unwind`,
//!   and the payload — a `&str`, a `String`, or neither — becomes an error
//!   message. `AssertUnwindSafe` is honest here: `Service` is `Arc<Mutex<…>>`
//!   and every operation is one transaction, so continuing after a panic
//!   cannot act on half-updated state — the next call re-locks or errors.
//! - **Nothing crosses as a Rust type.** The handle is a `Box::into_raw`
//!   address turned into `u64`; strings cross as owned CStrings the caller
//!   frees. An interior NUL in a message (possible in a panic payload) is
//!   replaced, never let through to truncate a reply.
//! - **Malformed input is a reply, not a crash.** Bad UTF-8, a null handle,
//!   a null pointer all come back as the documented error, and `tom_call`
//!   still writes an `err` envelope — a C caller always gets JSON if it
//!   asked for one.

use std::any::Any;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;

use tom_core::error::TomError;
use tom_core::service::Service;

pub mod dispatch;

use dispatch::err_json;

/// Success, per the header. Any other value is failure.
const TOM_OK: c_int = 0;
const TOM_ERR: c_int = 1;

/// Text to a heap CString the caller owns. An interior NUL would truncate
/// the string at whatever reads it, so it becomes a space first — and after
/// that replacement `CString::new` cannot fail.
fn into_cstring(text: String) -> CString {
    CString::new(text.replace('\0', " ")).expect("a string without NUL bytes is a valid CString")
}

/// Writes `text` to `*out` when the caller asked for it; writes nothing (and
/// leaks nothing) when `out` is null.
///
/// # Safety
/// `out` is null or a writable `char*` slot owned by the caller.
unsafe fn write_string(out: *mut *mut c_char, text: String) {
    if out.is_null() {
        return;
    }
    let c = into_cstring(text);
    // SAFETY: `out` is a writable slot per the contract above.
    unsafe { *out = c.into_raw() };
}

/// The payload of a caught panic, best-effort as a sentence.
fn panic_message(payload: &(dyn Any + Send)) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "panic in tom_bridge".to_string()
    }
}

/// Opens a database; see `include/tom_bridge.h`.
///
/// # Safety
/// `path` is null or a NUL-terminated UTF-8 C string; `out_handle` is null
/// or a writable `uint64_t`; `out_message` is null or a writable `char*`
/// slot (a string written there is owned by the caller).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tom_open(
    path: *const c_char,
    out_handle: *mut u64,
    out_message: *mut *mut c_char,
) -> c_int {
    // SAFETY: pointer contract per the docs above.
    let opened = catch_unwind(AssertUnwindSafe(|| -> tom_core::error::Result<Service> {
        if path.is_null() {
            return Service::open_in_memory();
        }
        // SAFETY: `path` is a valid C string per the contract above.
        let text = unsafe { CStr::from_ptr(path) }
            .to_str()
            .map_err(|e| TomError::Validation(format!("database path is not valid UTF-8: {e}")))?;
        Service::open_file(Path::new(text))
    }));
    match opened {
        Ok(Ok(service)) => {
            // "Success leaves the message NULL" holds even for a caller that
            // did not pre-initialize its slot: null it explicitly rather
            // than relying on whatever the pointer held on entry.
            if !out_message.is_null() {
                // SAFETY: `out_message` is null or a writable slot per the contract.
                unsafe { *out_message = std::ptr::null_mut() };
            }
            if out_handle.is_null() {
                // Nothing to hand the database back to; dropping it here is
                // the honest failure rather than leaking it.
                // SAFETY: caller gave a writable slot (or null — write_string
                // checks).
                unsafe { write_string(out_message, "out_handle must not be null".to_string()) };
                return TOM_ERR;
            }
            // SAFETY: `out_handle` is a writable slot per the contract above.
            unsafe { *out_handle = Box::into_raw(Box::new(service)) as u64 };
            TOM_OK
        }
        Ok(Err(e)) => {
            // SAFETY: as above.
            unsafe { write_string(out_message, e.to_string()) };
            TOM_ERR
        }
        Err(payload) => {
            // SAFETY: as above.
            unsafe { write_string(out_message, panic_message(payload.as_ref())) };
            TOM_ERR
        }
    }
}

/// One JSON call; see `include/tom_bridge.h`.
///
/// # Safety
/// `handle` is a value from a live `tom_open` (not yet closed);
/// `request_json` is a NUL-terminated C string; `out_json` is null or a
/// writable `char*` slot (a string written there is owned by the caller).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tom_call(
    handle: u64,
    request_json: *const c_char,
    out_json: *mut *mut c_char,
) -> c_int {
    let outcome = if handle == 0 {
        dispatch::Outcome {
            ok: false,
            json: err_json("tom_call on a closed or null handle"),
        }
    } else if request_json.is_null() {
        dispatch::Outcome {
            ok: false,
            json: err_json("request_json must not be null"),
        }
    } else {
        // SAFETY: `handle` names a live `Box<Service>` and `request_json` a
        // valid C string, per the contract above.
        let service = unsafe { &*(handle as *const Service) };
        match catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: `request_json` is a valid C string per the contract.
            let c_str = unsafe { CStr::from_ptr(request_json) };
            match c_str.to_str() {
                Ok(request) => dispatch::dispatch(service, request),
                Err(e) => dispatch::Outcome {
                    ok: false,
                    json: err_json(&format!("request is not valid UTF-8: {e}")),
                },
            }
        })) {
            Ok(outcome) => outcome,
            Err(payload) => dispatch::Outcome {
                ok: false,
                json: err_json(&panic_message(payload.as_ref())),
            },
        }
    };
    // SAFETY: caller gave a writable slot (or null — write_string checks).
    unsafe { write_string(out_json, outcome.json) };
    if outcome.ok { TOM_OK } else { TOM_ERR }
}

/// Frees a string written by `tom_open` or `tom_call`; null is a no-op.
///
/// # Safety
/// `s` is null or a pointer previously written into an out-parameter of this
/// ABI, freed at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tom_free_string(s: *mut c_char) {
    if s.is_null() {
        return;
    }
    // SAFETY: `s` came from `into_raw` above and is not yet freed, per the
    // contract.
    drop(unsafe { CString::from_raw(s) });
}

/// Closes a handle and drops its database; 0 is a no-op.
///
/// # Safety
/// `handle` is 0 or a value from a live `tom_open`, closed at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tom_close(handle: u64) {
    if handle == 0 {
        return;
    }
    // SAFETY: `handle` names the live `Box<Service>` `tom_open` allocated,
    // and this is its last use, per the contract.
    drop(unsafe { Box::from_raw(handle as *mut Service) });
}
