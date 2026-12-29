#![allow(unsafe_code)]

#[cfg(target_os = "android")]
use std::ffi::CString;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::sync::Once;

// Pull in tinyasr so its #[unsafe(no_mangle)] C ABI symbols are linked into this cdylib.
extern crate tinyasr;

// Explicitly reference every C API symbol declared in include/tinyasr.h so that
// neither the linker (--gc-sections) nor LTO drops any exported symbol.
unsafe extern "C" {
    fn tinyasr_version() -> u32;
    fn tinyasr_load(
        asr: *const u8,
        asr_len: usize,
        vad: *const u8,
        vad_len: usize,
        err: *mut c_char,
        err_len: usize,
    ) -> *mut c_void;
    fn tinyasr_load_file(
        asr_path: *const c_char,
        vad_path: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> *mut c_void;
    fn tinyasr_set_para(
        m: *mut c_void,
        para: *const u8,
        para_len: usize,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn tinyasr_set_para_file(
        m: *mut c_void,
        para_path: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn tinyasr_free(m: *mut c_void);
    fn tinyasr_chunk_ms(m: *const c_void) -> u32;
    fn tinyasr_lang_count(m: *const c_void) -> u32;
    fn tinyasr_lang(m: *const c_void, i: u32) -> *const c_char;
    fn tinyasr_set_threads(m: *mut c_void, threads: u32);
    fn tinyasr_set_parallel_for(
        m: *mut c_void,
        parallel_for: *const c_void,
        user: *mut c_void,
        threads: u32,
    );
    fn tinyasr_session_new(
        m: *const c_void,
        lang: *const c_char,
        clock: *const c_void,
        beam: u32,
        low_cpu: c_int,
        err: *mut c_char,
        err_len: usize,
    ) -> *mut c_void;
    fn tinyasr_session_push(s: *mut c_void, pcm: *const f32, n: usize) -> *const c_char;
    fn tinyasr_session_finish(s: *mut c_void) -> *const c_char;
    fn tinyasr_session_lang(s: *const c_void) -> *const c_char;
    fn tinyasr_session_set_context(
        s: *mut c_void,
        title: *const c_char,
        description: *const c_char,
        caption: *const c_char,
        score: f32,
    );
    fn tinyasr_session_free(s: *mut c_void);
    fn tinyasr_file_new(
        m: *const c_void,
        lang: *const c_char,
        beam: u32,
        err: *mut c_char,
        err_len: usize,
    ) -> *mut c_void;
    fn tinyasr_file_set_context(
        f: *mut c_void,
        title: *const c_char,
        description: *const c_char,
        caption: *const c_char,
        score: f32,
    );
    fn tinyasr_file_push(f: *mut c_void, pcm: *const f32, n: usize);
    fn tinyasr_file_finish(f: *mut c_void);
    fn tinyasr_file_lang(f: *const c_void) -> *const c_char;
    fn tinyasr_file_next(f: *mut c_void) -> *const c_char;
    fn tinyasr_file_progress(f: *const c_void) -> f32;
    fn tinyasr_file_position(f: *const c_void) -> f32;
    fn tinyasr_file_free(f: *mut c_void);
}

#[repr(transparent)]
struct SyncPtr(*const ());
unsafe impl Sync for SyncPtr {}

#[used]
static EXPORT_ANCHOR: [SyncPtr; 26] = [
    SyncPtr(tinyasr_version as *const ()),
    SyncPtr(tinyasr_load as *const ()),
    SyncPtr(tinyasr_load_file as *const ()),
    SyncPtr(tinyasr_set_para as *const ()),
    SyncPtr(tinyasr_set_para_file as *const ()),
    SyncPtr(tinyasr_free as *const ()),
    SyncPtr(tinyasr_chunk_ms as *const ()),
    SyncPtr(tinyasr_lang_count as *const ()),
    SyncPtr(tinyasr_lang as *const ()),
    SyncPtr(tinyasr_set_threads as *const ()),
    SyncPtr(tinyasr_set_parallel_for as *const ()),
    SyncPtr(tinyasr_session_new as *const ()),
    SyncPtr(tinyasr_session_push as *const ()),
    SyncPtr(tinyasr_session_finish as *const ()),
    SyncPtr(tinyasr_session_lang as *const ()),
    SyncPtr(tinyasr_session_set_context as *const ()),
    SyncPtr(tinyasr_session_free as *const ()),
    SyncPtr(tinyasr_file_new as *const ()),
    SyncPtr(tinyasr_file_set_context as *const ()),
    SyncPtr(tinyasr_file_push as *const ()),
    SyncPtr(tinyasr_file_finish as *const ()),
    SyncPtr(tinyasr_file_lang as *const ()),
    SyncPtr(tinyasr_file_next as *const ()),
    SyncPtr(tinyasr_file_progress as *const ()),
    SyncPtr(tinyasr_file_position as *const ()),
    SyncPtr(tinyasr_file_free as *const ()),
];

#[cfg(target_os = "android")]
#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(prio: c_int, tag: *const c_char, text: *const c_char) -> c_int;
}

#[cfg(target_os = "android")]
const ANDROID_LOG_INFO: c_int = 4;
#[cfg(target_os = "android")]
const ANDROID_LOG_WARN: c_int = 5;
#[cfg(target_os = "android")]
const ANDROID_LOG_FATAL: c_int = 7;

fn log_msg(level: c_int, msg: &str) {
    #[cfg(target_os = "android")]
    {
        let tag = c"tinyasr_ffi";
        let sanitized = msg.replace('\0', " ");
        if let Ok(cmsg) = CString::new(sanitized) {
            unsafe {
                __android_log_write(level, tag.as_ptr(), cmsg.as_ptr());
            }
        }
    }
    #[cfg(not(target_os = "android"))]
    {
        let _ = level;
        eprintln!("[tinyasr_ffi] {msg}");
    }
}

static INIT_LOG_ONCE: Once = Once::new();

#[cfg(target_os = "android")]
extern "C" fn crash_signal_handler(sig: c_int) {
    // Minimal signal-safe logging before restoring the default handler so
    // Android debuggerd still captures the tombstone.
    let msg: &[u8] = match sig {
        libc::SIGSEGV => b"fatal signal: SIGSEGV\0",
        libc::SIGBUS => b"fatal signal: SIGBUS\0",
        libc::SIGABRT => b"fatal signal: SIGABRT\0",
        libc::SIGILL => b"fatal signal: SIGILL\0",
        libc::SIGFPE => b"fatal signal: SIGFPE\0",
        _ => b"fatal signal\0",
    };
    unsafe {
        __android_log_write(
            ANDROID_LOG_FATAL,
            c"tinyasr_ffi".as_ptr(),
            msg.as_ptr() as *const c_char,
        );
        libc::signal(sig, libc::SIG_DFL);
        libc::raise(sig);
    }
}

/// Installs a Rust panic hook (and on Android, a lightweight fatal signal log
/// wrapper) that forwards panic messages to Android logcat before aborting.
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_ffi_init_logging() {
    INIT_LOG_ONCE.call_once(|| {
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let thread_name = std::thread::current()
                .name()
                .unwrap_or("<unnamed>")
                .to_owned();
            let msg = format!("RUST PANIC on thread '{thread_name}': {info}");
            #[cfg(target_os = "android")]
            log_msg(ANDROID_LOG_FATAL, &msg);
            #[cfg(not(target_os = "android"))]
            log_msg(7, &msg);
            prev(info);
        }));

        #[cfg(target_os = "android")]
        unsafe {
            for sig in [
                libc::SIGSEGV,
                libc::SIGBUS,
                libc::SIGABRT,
                libc::SIGILL,
                libc::SIGFPE,
            ] {
                libc::signal(sig, crash_signal_handler as *const () as libc::sighandler_t);
            }
            log_msg(ANDROID_LOG_INFO, "tinyasr_ffi panic hook and signal logger installed");
        }
    });
}

fn write_c_buf(buf: *mut c_char, buf_len: usize, text: &str) {
    if buf.is_null() || buf_len == 0 {
        return;
    }
    let bytes = text.as_bytes();
    let mut n = bytes.len().min(buf_len - 1);
    while n > 0 && !text.is_char_boundary(n) {
        n -= 1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf as *mut u8, n);
        *buf.add(n) = 0;
    }
}

/// Reads a single unsigned integer sysfs file, returning None if absent/unreadable.
#[cfg(any(target_os = "linux", target_os = "android"))]
fn read_sysfs_u64(path: &str) -> Option<u64> {
    std::fs::read_to_string(path).ok()?.trim().parse::<u64>().ok()
}

/// Pins the calling thread to the highest-capacity ("big" / prime) CPU cores,
/// matching the guidance in include/tinyasr.h. Falls back to cpuinfo_max_freq
/// if cpu_capacity is unavailable.
///
/// Writes a short diagnostic summary to `info_buf` (if non-null) and returns
/// the number of big cores pinned (0 if unknown / nothing pinned).
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_android_pin_big_cores(info_buf: *mut c_char, info_buf_len: usize) -> c_int {
    // Ensure the linker keeps EXPORT_ANCHOR alive in release builds.
    let _anchor_sum = unsafe { std::ptr::read_volatile(&EXPORT_ANCHOR[0]) };

    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        let mut caps: Vec<u64> = Vec::new();
        let mut source = "cpu_capacity";
        for i in 0..256 {
            let cap_path = format!("/sys/devices/system/cpu/cpu{i}/cpu_capacity");
            if let Some(c) = read_sysfs_u64(&cap_path) {
                caps.push(c);
            } else {
                break;
            }
        }
        if caps.is_empty() {
            source = "cpuinfo_max_freq";
            for i in 0..256 {
                let freq_path = format!("/sys/devices/system/cpu/cpu{i}/cpufreq/cpuinfo_max_freq");
                if let Some(f) = read_sysfs_u64(&freq_path) {
                    caps.push(f);
                } else {
                    break;
                }
            }
        }

        let max = caps.iter().copied().max().unwrap_or(0);
        if max == 0 {
            let summary = format!("source={source} cores={} max=0 pinned=[]", caps.len());
            #[cfg(target_os = "android")]
            log_msg(ANDROID_LOG_WARN, &summary);
            #[cfg(not(target_os = "android"))]
            log_msg(5, &summary);
            write_c_buf(info_buf, info_buf_len, &summary);
            return 0;
        }

        let mut set: libc::cpu_set_t = unsafe { std::mem::zeroed() };
        unsafe { libc::CPU_ZERO(&mut set) };
        let mut pinned_ids: Vec<usize> = Vec::new();
        for (i, &c) in caps.iter().enumerate() {
            if c.saturating_mul(10) >= max.saturating_mul(9) {
                unsafe { libc::CPU_SET(i, &mut set) };
                pinned_ids.push(i);
            }
        }

        let mut rc: c_int = 0;
        if !pinned_ids.is_empty() {
            rc = unsafe {
                libc::sched_setaffinity(0, std::mem::size_of::<libc::cpu_set_t>(), &set)
            };
        }
        let summary = format!(
            "source={source} total={} max={max} caps={caps:?} pinned={pinned_ids:?} setaffinity_rc={rc}",
            caps.len()
        );
        #[cfg(target_os = "android")]
        log_msg(
            if rc == 0 { ANDROID_LOG_INFO } else { ANDROID_LOG_WARN },
            &summary,
        );
        #[cfg(not(target_os = "android"))]
        log_msg(4, &summary);
        write_c_buf(info_buf, info_buf_len, &summary);

        if rc == 0 {
            pinned_ids.len() as c_int
        } else {
            0
        }
    }

    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    {
        write_c_buf(info_buf, info_buf_len, "unsupported platform");
        0
    }
}

/// Returns the tinyasr C API anchor check (also callable to ensure library is loaded).
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_ffi_ping() -> u32 {
    unsafe { tinyasr_version() }
}

/// Writes a diagnostic string directly to Android logcat from Dart if needed.
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_ffi_log_info(msg: *const c_char) {
    if msg.is_null() {
        return;
    }
    if let Ok(s) = unsafe { CStr::from_ptr(msg) }.to_str() {
        #[cfg(target_os = "android")]
        log_msg(ANDROID_LOG_INFO, s);
        #[cfg(not(target_os = "android"))]
        log_msg(4, s);
    }
}

/// Writes detected CPU SIMD kernel features and current TINYASR_KERNEL env var to `info_buf`.
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_ffi_kernel_info(info_buf: *mut c_char, info_buf_len: usize) {
    let env_val = std::env::var("TINYASR_KERNEL").unwrap_or_else(|_| "<unset>".to_owned());
    #[cfg(target_arch = "aarch64")]
    let summary = {
        let i8mm = std::arch::is_aarch64_feature_detected!("i8mm");
        let dotprod = std::arch::is_aarch64_feature_detected!("dotprod");
        let neon = std::arch::is_aarch64_feature_detected!("neon");
        format!("arch=aarch64 i8mm={i8mm} dotprod={dotprod} neon={neon} TINYASR_KERNEL={env_val}")
    };
    #[cfg(target_arch = "x86_64")]
    let summary = {
        let avx2 = std::arch::is_x86_feature_detected!("avx2");
        let fma = std::arch::is_x86_feature_detected!("fma");
        format!("arch=x86_64 avx2={avx2} fma={fma} TINYASR_KERNEL={env_val}")
    };
    #[cfg(not(any(target_arch = "aarch64", target_arch = "x86_64")))]
    let summary = format!("arch=other TINYASR_KERNEL={env_val}");

    #[cfg(target_os = "android")]
    log_msg(ANDROID_LOG_INFO, &summary);
    #[cfg(not(target_os = "android"))]
    log_msg(4, &summary);
    write_c_buf(info_buf, info_buf_len, &summary);
}

/// Sets or unsets `TINYASR_KERNEL` (`auto` or empty unsets) before first tinyasr decode.
/// Returns 0 on success, non-zero on failure.
#[unsafe(no_mangle)]
pub extern "C" fn tinyasr_ffi_set_kernel_override(kernel: *const c_char) -> c_int {
    let key = c"TINYASR_KERNEL";
    if kernel.is_null() {
        return unsafe { libc::unsetenv(key.as_ptr()) };
    }
    let Ok(s) = unsafe { CStr::from_ptr(kernel) }.to_str() else {
        return -1;
    };
    let trimmed = s.trim();
    if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("auto") {
        return unsafe { libc::unsetenv(key.as_ptr()) };
    }
    match trimmed {
        "f32" | "scalar" | "neon" | "dot" | "i8mm" => {
            if let Ok(val) = std::ffi::CString::new(trimmed) {
                unsafe { libc::setenv(key.as_ptr(), val.as_ptr(), 1) }
            } else {
                -1
            }
        }
        _ => -2,
    }
}
