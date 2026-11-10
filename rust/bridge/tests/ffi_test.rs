//! The four exported functions called with C-shaped arguments: pointers in,
//! owned strings out, hostile inputs answered instead of crashed on. These
//! link the `extern "C"` shims directly — the same symbols Swift resolves
//! with `dlsym` — so what is under test is the ABI itself, argument for
//! argument, as `include/tom_bridge.h` describes it. Loading the built
//! dylib end-to-end is the Swift `Bridge` test.

use std::ffi::{CString, c_char, c_int};
use std::ptr;

use serde_json::Value;
use tom_bridge::ffi::{tom_call, tom_close, tom_free_string, tom_open};

/// The header's return codes.
const TOM_OK: c_int = 0;
const TOM_ERR: c_int = 1;

/// Takes ownership of an out-parameter string exactly as a C caller must:
/// NULL stays NULL, anything else is freed with the ABI's own free — never
/// with `libc::free`, since it was allocated by `CString::into_raw`.
///
/// # Safety
/// `s` is null, or a pointer a `tom_*` call just wrote and no one has freed.
unsafe fn take(s: *mut c_char) -> Option<String> {
    if s.is_null() {
        return None;
    }
    Some(
        unsafe { CString::from_raw(s) }
            .into_string()
            .expect("out-strings are UTF-8"),
    )
}

/// Opens an in-memory database the way any C caller would.
///
/// # Safety
/// Only safe pointers go in.
unsafe fn open_in_memory() -> u64 {
    let mut handle = 0_u64;
    let mut message: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_open(ptr::null(), &mut handle, &mut message) };
    assert_eq!(code, TOM_OK, "an in-memory open cannot fail here");
    assert!(
        unsafe { take(message) }.is_none(),
        "success writes no message, even into a dirty slot"
    );
    assert_ne!(handle, 0, "a live handle is never 0");
    handle
}

/// One call through the shim, with the envelope parsed. The raw text is
/// taken (and freed via `CString::from_raw`, honoring `tom_free_string`'s
/// same allocation) before parsing, so nothing leaks on assert failure.
///
/// # Safety
/// `handle` is live or 0; `request` is NUL-terminated text.
unsafe fn call(handle: u64, request: &str) -> (c_int, Value) {
    let request = CString::new(request).unwrap();
    let mut out: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_call(handle, request.as_ptr(), &mut out) };
    let text = unsafe { take(out) }.expect("a caller that asked for the envelope always gets one");
    let envelope = serde_json::from_str(&text).expect("the envelope is valid JSON on every path");
    (code, envelope)
}

#[test]
fn open_call_and_close_round_trip() {
    let handle = unsafe { open_in_memory() };
    let (code, envelope) = unsafe {
        call(
            handle,
            r#"{"method":"create_person","params":{"draft":{"name":"Ołga Żmudź","cadence":"weekly","notes":""}}}"#,
        )
    };
    assert_eq!(code, TOM_OK);
    // Non-ASCII survives the trip untranscoded: the reply is UTF-8 bytes.
    assert_eq!(envelope["ok"]["name"], "Ołga Żmudź");
    assert!(envelope.get("err").is_none());
    unsafe { tom_close(handle) };
}

#[test]
fn service_errors_cross_as_code_and_envelope_together() {
    let handle = unsafe { open_in_memory() };
    let (code, envelope) =
        unsafe { call(handle, r#"{"method":"get_person","params":{"id":999}}"#) };
    assert_eq!(code, TOM_ERR);
    assert!(envelope["err"].as_str().unwrap().contains("not found"));
    assert!(
        envelope.get("ok").is_none(),
        "exactly one key in the envelope"
    );
    unsafe { tom_close(handle) };
}

#[test]
fn hostile_arguments_answer_rather_than_crash() {
    let handle = unsafe { open_in_memory() };

    // A null handle (and 0 *is* null) is reported as the closed thing it is.
    let (code, envelope) = unsafe { call(0, r#"{"method":"list_feeds","params":{}}"#) };
    assert_eq!(code, TOM_ERR);
    assert!(
        envelope["err"]
            .as_str()
            .unwrap()
            .contains("closed or null handle")
    );

    // A null request pointer.
    let mut out: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_call(handle, ptr::null(), &mut out) };
    let message = unsafe { take(out) }.expect("still an envelope");
    assert_eq!(code, TOM_ERR);
    assert!(
        message.contains("request_json must not be null"),
        "{message}"
    );

    // Request bytes that are not valid UTF-8.
    let not_utf8 = CString::new(vec![0xff, 0xfe]).unwrap();
    let mut out: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_call(handle, not_utf8.as_ptr(), &mut out) };
    let message = unsafe { take(out) }.expect("still an envelope");
    assert_eq!(code, TOM_ERR);
    assert!(message.contains("not valid UTF-8"), "{message}");

    // A caller may decline the envelope: the code still answers, and the
    // reply is simply never allocated (nothing written, nothing to free).
    let request = CString::new(r#"{"method":"list_feeds","params":{}}"#).unwrap();
    assert_eq!(
        unsafe { tom_call(handle, request.as_ptr(), ptr::null_mut()) },
        TOM_OK
    );

    unsafe { tom_close(handle) };
}

#[test]
fn open_says_why_for_paths_it_cannot_use() {
    // A directory that does not exist: a user-facing sentence, not a crash.
    let path = CString::new("/nonexistent-dir-47/tom.db").unwrap();
    let mut handle = 0_u64;
    let mut message: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_open(path.as_ptr(), &mut handle, &mut message) };
    assert_eq!(code, TOM_ERR);
    assert_eq!(handle, 0, "a failed open hands back nothing");
    let message = unsafe { take(message) }.expect("a failed open says why");
    assert!(message.starts_with("database error: "), "{message}");

    // The same failure answered to callers who want neither the handle nor
    // the reason (and to the caller who wants neither at all).
    assert_eq!(
        unsafe { tom_open(path.as_ptr(), &mut handle, ptr::null_mut()) },
        TOM_ERR
    );
    assert_eq!(
        unsafe { tom_open(path.as_ptr(), ptr::null_mut(), ptr::null_mut()) },
        TOM_ERR
    );

    // Even an in-memory open refuses to succeed without somewhere to hand
    // the database back: the honest error beats leaking it.
    let mut message: *mut c_char = ptr::null_mut();
    assert_eq!(
        unsafe { tom_open(ptr::null(), ptr::null_mut(), &mut message) },
        TOM_ERR
    );
    assert_eq!(
        unsafe { take(message) }.as_deref(),
        Some("out_handle must not be null")
    );

    // A path whose bytes are not valid UTF-8.
    let not_utf8 = CString::new(vec![0xff]).unwrap();
    let mut handle = 0_u64;
    let mut message: *mut c_char = ptr::null_mut();
    let code = unsafe { tom_open(not_utf8.as_ptr(), &mut handle, &mut message) };
    assert_eq!(code, TOM_ERR);
    assert!(
        unsafe { take(message) }
            .unwrap()
            .contains("not valid UTF-8")
    );
}

#[test]
fn a_file_path_creates_migrates_and_reopens() {
    let path = std::env::temp_dir().join(format!("tom-ffi-file-{}.db", std::process::id()));
    let c_path = CString::new(path.to_str().expect("temp path is UTF-8")).unwrap();

    let mut handle = 0_u64;
    let mut message: *mut c_char = ptr::null_mut();
    assert_eq!(
        unsafe { tom_open(c_path.as_ptr(), &mut handle, &mut message) },
        TOM_OK
    );
    assert!(unsafe { take(message) }.is_none());
    let (code, _) = unsafe {
        call(
            handle,
            r#"{"method":"create_person","params":{"draft":{"name":"Ada","cadence":"none","notes":""}}}"#,
        )
    };
    assert_eq!(code, TOM_OK);
    unsafe { tom_close(handle) };
    assert!(path.exists(), "the file was really created on disk");

    // Reopening the same path finds the person the first handle wrote.
    let mut handle = 0_u64;
    assert_eq!(
        unsafe { tom_open(c_path.as_ptr(), &mut handle, &mut message) },
        TOM_OK
    );
    let (code, envelope) = unsafe {
        call(
            handle,
            r#"{"method":"list_people","params":{"include_archived":false}}"#,
        )
    };
    assert_eq!(code, TOM_OK);
    let people = envelope["ok"].as_array().expect("people is an array");
    assert_eq!(people.len(), 1);
    assert_eq!(people[0]["name"], "Ada");
    unsafe { tom_close(handle) };

    let _ = std::fs::remove_file(&path);
}

#[test]
fn the_empty_values_of_the_abi_are_no_ops() {
    // Both "free nothing" and "close nothing" must simply return — if they
    // dereferenced, this test is a crash report instead.
    unsafe { tom_free_string(ptr::null_mut()) };
    unsafe { tom_close(0) };
}
