/* Internal state and hooks of the Ito embedding profile (TJS_ITO_EMBED). */
#ifndef ITO_PRIVATE_H
#define ITO_PRIVATE_H

#include "include/ito_js.h"

#include <pthread.h>
#include <quickjs.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <uv.h>

/* Internal interrupt reason, never set by the embedder. */
#define ITO_JS_INTERRUPT_CPU 3

typedef struct TJSRuntime TJSRuntime;

struct ito_http_pending {
    uint64_t id;
    JSValue callback;
    struct ito_http_pending *next;
};

struct ito_http_done {
    uint64_t id;
    int failure;
    int status;
    char *final_url;
    char **headers; /* name, value, ... */
    size_t header_count;
    uint8_t *body;
    size_t body_len;
    struct ito_http_done *next;
};

/* The configuration of one evaluation plus everything the runtime needs to
 * enforce it. Lives as long as the ito_js_job; the runtime points back at it. */
struct ito_open_file {
    uint64_t dev;
    uint64_t ino;
    unsigned count;
    struct ito_open_file *next;
};

struct ito_js_job {
    ito_js_config cfg; /* deep copy: every pointer below is owned by the job */
    char *source;
    char *origin;
    char *fs_root; /* realpath()ed, no trailing slash */
    size_t fs_root_len;
    ito_js_module *modules;
    size_t module_count;

    /* fs quota: bytes already in the directory when the job was created plus what the script has written */
    uint64_t fs_quota;
    uint64_t fs_usage;
    /* entries (files and directories) under the directory: counted when the job runs, then kept current */
    uint32_t fs_entries;
    /* the directory was too big to measure: nothing may be created or written, deleting is allowed */
    bool fs_full;
    /* regular files the script has open, by identity, so they are not unlinked from under the quota */
    struct ito_open_file *opened;

    struct ito_work_node *work; /* queued threadpool requests, cancelled at teardown (loop thread only) */

    uv_timer_t wall_timer;
    bool wall_timer_started;

    pthread_mutex_t lock; /* guards qrt */
    TJSRuntime *qrt;
    atomic_int reason; /* ito_js_interrupt_reason, sticky */
    bool ran;

    /* host http bridge (ito_http.c) */
    uv_async_t net_async;
    pthread_cond_t net_cond;
    bool net_open; /* guarded by lock: completions are accepted */
    struct ito_http_done *done_head, *done_tail; /* guarded by lock */
    uint64_t sync_id;                            /* guarded by lock: a blocking module fetch waits for it */
    struct ito_http_done *sync_done;             /* guarded by lock */
    struct ito_http_pending *pending;            /* loop thread only */
    uint32_t pending_count;
    uint64_t next_id;

    uint64_t wall_deadline_ns;
    uint64_t cpu_budget_ns;
    uint64_t cpu_start_ns;

    /* Outcomes noted while the script runs; read once after the loop ends. */
    uint32_t requests;
    int refusal; /* 0, or the ito_js_status of the first refused network request */
    bool module_failure;

    bool settled;
    int settle_status;
    char *settle_text;
    size_t settle_len;
};

/* fs confinement (ito_embed.c). Paths are relative to the job's fs_root. */
int tjs__ito_fs_resolve(TJSRuntime *qrt, const char *rel, char *out, size_t cap);
/* JS_ToCString + confinement. Returns a js_malloc'd absolute path, or NULL with an exception pending. */
char *tjs__ito_fs_path(JSContext *ctx, JSValueConst value);
JSValue tjs__ito_fs_virtual(JSContext *ctx, const char *absolute);

/* fs quota (mod_fs.c): return 0, or UV_ENOSPC when the write would exceed the directory's quota */
int tjs__ito_fs_charge(TJSRuntime *qrt, uint64_t bytes);
void tjs__ito_fs_refund(TJSRuntime *qrt, uint64_t bytes);
int tjs__ito_fs_charge_write(TJSRuntime *qrt, uv_file fd, int64_t pos, size_t len);

/* Directory entries: at most ITO_FS_MAX_ENTRIES. Charged when a request that creates one is issued, given back
 * if it fails or when the entry is removed. */
#define ITO_FS_MAX_ENTRIES 10000u
int tjs__ito_fs_charge_entry(TJSRuntime *qrt);
void tjs__ito_fs_release_entry(TJSRuntime *qrt);

/* Identity of the regular files the script holds open. `job` is the value of qrt->ito; it outlives the JS runtime. */
void tjs__ito_fs_open_note(void *job, uint64_t dev, uint64_t ino);
void tjs__ito_fs_close_note(void *job, uint64_t dev, uint64_t ino);
bool tjs__ito_fs_is_open(TJSRuntime *qrt, uint64_t dev, uint64_t ino);

/* uv_queue_work with bookkeeping, so work that has not started can be cancelled when the runtime goes away */
int tjs__ito_queue_work(uv_loop_t *loop, uv_work_t *req, uv_work_cb work_cb, uv_after_work_cb after_cb);
void tjs__ito_cancel_work(TJSRuntime *qrt);

/* network admission for fetch/XHR/http(s) imports: 0 if allowed, else a negative errno-style code. */
int tjs__ito_net_admit(JSContext *ctx, const char *url);
void tjs__ito_note_refusal(struct ito_js_job *job, int status);
/* Blocking fetch of a module source. Returns the HTTP status, or a negative value on failure. */
struct TBuf;
int tjs__ito_http_load(JSContext *ctx, struct TBuf *out, const char *url);
void tjs__ito_http_teardown(TJSRuntime *qrt);
void tjs__mod_ito_http_init(JSContext *ctx, JSValue ns);
/* Starts accepting completions; called on the loop thread once the runtime exists. */
int tjs__ito_http_open(TJSRuntime *qrt);

void tjs__ito_console(JSContext *ctx, int level, const char *text, size_t len);

/* in-memory module map */
const ito_js_module *tjs__ito_find_module(JSContext *ctx, const char *name);
void tjs__ito_note_module_failure(JSContext *ctx);

/* vm.c */
int tjs__ito_run_loop(TJSRuntime *qrt);
bool tjs__ito_should_stop(TJSRuntime *qrt);

#endif
