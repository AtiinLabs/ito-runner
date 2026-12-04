/* Unavailable libc OS services trap, never emulate success or call the host. */
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

#include <wasi/api.h>
_Noreturn void abort(void) { __builtin_trap(); }
int printf(const char *format, ...) { (void)format; __builtin_trap(); }
int fprintf(FILE *stream, const char *format, ...) {
    (void)stream; (void)format; __builtin_trap();
}
int puts(const char *text) { (void)text; __builtin_trap(); }
int putchar(int value) { (void)value; __builtin_trap(); }
int getentropy(void *buffer, size_t length) {
    (void)buffer; (void)length; __builtin_trap();
}

__wasi_errno_t __wrap___wasi_fd_close(__wasi_fd_t fd) {
    (void)fd; __builtin_trap();
}
__wasi_errno_t __wrap___wasi_fd_seek(__wasi_fd_t fd, __wasi_filedelta_t offset,
    __wasi_whence_t whence, __wasi_filesize_t *result) {
    (void)fd; (void)offset; (void)whence; (void)result; __builtin_trap();
}
__wasi_errno_t __wrap___wasi_fd_write(__wasi_fd_t fd, const __wasi_ciovec_t *vectors,
    size_t count, __wasi_size_t *result) {
    (void)fd; (void)vectors; (void)count; (void)result; __builtin_trap();
}
__wasi_errno_t __wrap___wasi_random_get(uint8_t *buffer, __wasi_size_t length) {
    (void)buffer; (void)length; __builtin_trap();
}

/* The only time source is the host-fixed instant held by ito-guest.c. Realtime and
   monotonic clocks return it; process/thread CPU clocks and any unknown id trap. */
uint64_t ito_clock_nanoseconds(void);
__wasi_errno_t __wrap___wasi_clock_time_get(__wasi_clockid_t id,
    __wasi_timestamp_t precision, __wasi_timestamp_t *time) {
    (void)precision;
    if (id != __WASI_CLOCKID_REALTIME && id != __WASI_CLOCKID_MONOTONIC)
        __builtin_trap();
    *time = ito_clock_nanoseconds();
    return 0;
}
