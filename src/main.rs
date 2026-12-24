mod engine;
mod model;
use std::ffi::{c_char, CStr};
extern "C" {
    fn run_menu();
}
/// # Safety
/// `s` must be a NUL-terminated string
/// or null, and `out` must be writable for `n` bytes.
#[no_mangle]
pub unsafe extern "C" fn suggest(s: *const c_char, terminal: bool, out: *mut u8, n: usize) -> i32 {
    if s.is_null() || out.is_null() || n == 0 {
        return -1;
    }
    let sample = CStr::from_ptr(s).to_str().unwrap_or("");
    if let Some((w, i)) = engine::suggest(sample, terminal) {
        if w.len() < n {
            std::ptr::copy_nonoverlapping(w.as_ptr(), out, w.len());
            *out.add(w.len()) = 0;
            return i as i32;
        }
    }
    -1
}
fn main() {
    unsafe { run_menu() }
}

#[test]
fn ffi_suggestions() {
    for (input, terminal, expected, replacement) in [
        ("Як ", true, -1, ""),
        ("Як! ", true, -1, ""),
        ("Як ", false, 2, ""),
        ("дякую  ", false, -1, ""),
        ("дякую ", true, 2, ""),
        ("~ % git ", true, -1, ""),
        ("~ % прывит ", true, 2, "привіт"),
    ] {
        let s = std::ffi::CString::new(input).unwrap();
        let mut out = [0u8; 256];
        let result = unsafe { suggest(s.as_ptr(), terminal, out.as_mut_ptr(), out.len()) };
        assert_eq!(result, expected, "{input}");
        assert_eq!(
            CStr::from_bytes_until_nul(&out).unwrap().to_bytes(),
            replacement.as_bytes()
        );
    }
    let mut tiny = [42; 4];
    assert_eq!(
        unsafe { suggest(c"ghbdtn ".as_ptr(), false, tiny.as_mut_ptr(), tiny.len()) },
        -1
    );
    assert_eq!(tiny, [42; 4]);
}
