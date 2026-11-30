//! 仅通过现有C ABI验证错误返回及字符串所有权，不公开MLS内部模块。 / Verify error returns and string ownership only through the existing C ABI, without exposing internal MLS modules.
use std::{ffi::CStr, os::raw::c_char};
extern "C" {
    fn mls_identity_json(request: *const c_char, error: *mut *mut c_char) -> *mut c_char;
}
#[test]
fn invalid_request_returns_owned_error_without_crossing_the_abi() {
    mls::retain_ffi();
    let mut error = std::ptr::null_mut();
    let response = unsafe { mls_identity_json(std::ptr::null(), &mut error) };
    assert!(response.is_null());
    assert!(!error.is_null());
    assert!(unsafe { CStr::from_ptr(error) }
        .to_str()
        .unwrap()
        .contains("request_json"));
    unsafe {
        mls::mls_free_string(error);
    }
}
#[test]
fn null_string_release_is_safe() {
    unsafe {
        mls::mls_free_string(std::ptr::null_mut());
    }
}
