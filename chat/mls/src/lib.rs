//! 导出聊天原生OpenMLS C接口，管理错误和返回字符串所有权。 / Export the native OpenMLS C interface for chat, managing errors and ownership of returned strings.

use std::ffi::CString;
use std::os::raw::c_char;

mod mls;

/// 保留chat全部C ABI入口，避免链接时移除Dart动态查找的符号。 / Keep all C ABI entrances of chat to avoid removing the symbols of Dart's dynamic search when linking.
#[doc(hidden)]
#[inline(never)]
pub fn retain_ffi() {
    // 中文注释：black_box 只形成链接期可见引用，不执行任何聊天操作，也不分配状态。 / Chinese annotation: black_box only forms a visible reference during the link period, does not perform any chat operation, and does not assign status.
    let _ = std::hint::black_box([
        mls_free_string as *const () as usize,
        mls::mls_create_key_package_json as *const () as usize,
        mls::mls_identity_json as *const () as usize,
        mls::mls_store_json as *const () as usize,
        mls::mls_group_create_json as *const () as usize,
        mls::mls_group_add_members_json as *const () as usize,
        mls::mls_group_remove_members_json as *const () as usize,
        mls::mls_group_create_message_json as *const () as usize,
        mls::mls_group_process_json as *const () as usize,
        mls::mls_group_state_json as *const () as usize,
    ]);
}

pub(crate) fn set_error(error_out: *mut *mut c_char, message: &str) {
    if error_out.is_null() {
        return;
    }
    let sanitized = message.replace('\0', " ");
    let value = CString::new(sanitized).expect("sanitized FFI error");
    unsafe {
        *error_out = value.into_raw();
    }
}

pub(crate) fn string_into_raw(value: String, error_out: *mut *mut c_char) -> *mut c_char {
    match CString::new(value) {
        Ok(value) => {
            if !error_out.is_null() {
                unsafe {
                    *error_out = std::ptr::null_mut();
                }
            }
            value.into_raw()
        }
        Err(_) => {
            set_error(error_out, "FFI response contains an embedded null byte");
            std::ptr::null_mut()
        }
    }
}

/// 释放任意公民聊天原生函数返回的字符串。 / Releases a string returned by any 公民聊天 native function.
///
/// # # 安全要求 / Safety
///
/// value必须为空指针，或是本库返回且尚未释放的指针。
/// `value` must be null or a pointer returned by this library that has not
/// already been released.
#[no_mangle]
pub unsafe extern "C" fn mls_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}
