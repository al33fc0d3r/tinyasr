#ifndef TINYASR_FFI_H
#define TINYASR_FFI_H

#include "../../../include/tinyasr.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Install Rust panic hook and (on Android) fatal signal logging to logcat. */
void tinyasr_ffi_init_logging(void);

/* Pin calling thread to highest-capacity CPU cores. Returns number of big cores pinned (0 if unknown/failed). */
int tinyasr_android_pin_big_cores(char *info_buf, size_t info_buf_len);

/* Smoke-check helper returning tinyasr_version(). */
uint32_t tinyasr_ffi_ping(void);

/* Write an informational line to Android logcat (tag: tinyasr_ffi). */
void tinyasr_ffi_log_info(const char *msg);

#ifdef __cplusplus
}
#endif

#endif /* TINYASR_FFI_H */
