/*
 * Ito embedding driver for txiki.js: runs one script or module per fresh runtime under
 * explicit limits, with confined filesystem access, an admission-checked network and a
 * host-provided console sink. Compiled only with TJS_ITO_EMBED.
 */

#include "ito_private.h"
#include "private.h"
#include "utils.h"
#include "version.h"

#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>

#define ITO_MAIN_MODULE "ito:main/index.js"
#define ITO_DEFAULT_STACK (1024 * 1024)
#define ITO_DEFAULT_FS_QUOTA (16ull * 1024 * 1024)

/* ---- process-wide setup ---- */

/* The runtime owns no sockets and installs no signal handlers, so there is nothing process-wide to set up. */
int ito_js_initialize(void) {
    return 1;
}

const char *ito_js_runtime_version(void) {
    return tjs_version();
}

/* ---- clocks ---- */

static uint64_t ito_now_ns(void) {
    return uv_hrtime();
}

static uint64_t ito_thread_cpu_ns(void) {
#if defined(__APPLE__)
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) {
        return 0;
    }
    return (uint64_t) ts.tv_sec * 1000000000ull + (uint64_t) ts.tv_nsec;
#endif
}

/* ---- job lifecycle ---- */

static char *ito_strdup(const char *s) {
    return s ? strdup(s) : NULL;
}

static char *ito_memdup_z(const char *s, size_t len) {
    char *p = malloc(len + 1);
    if (p) {
        memcpy(p, s, len);
        p[len] = '\0';
    }
    return p;
}

void ito_js_job_destroy(ito_js_job *job) {
    if (!job) {
        return;
    }
    free(job->source);
    free(job->origin);
    free(job->fs_root);
    for (size_t i = 0; i < job->module_count; i++) {
        free((char *) job->modules[i].name);
        free((char *) job->modules[i].source);
    }
    free(job->modules);
    free(job->settle_text);
    while (job->opened) {
        struct ito_open_file *next = job->opened->next;
        free(job->opened);
        job->opened = next;
    }
    pthread_cond_destroy(&job->net_cond);
    pthread_mutex_destroy(&job->lock);
    free(job);
}

typedef enum { ITO_SCAN_COMPLETE = 0, ITO_SCAN_TOO_BIG, ITO_SCAN_UNREADABLE } ito_scan_result;

/* Bytes of regular files under `path`, never following links, and the number of entries (files, directories,
 * links, anything) found. The walk is complete or it says so: more than ITO_FS_MAX_ENTRIES entries, a tree too deep
 * to account, or a path too long mean the directory cannot be measured (ITO_SCAN_TOO_BIG), and the caller treats
 * the quota as used up. Those limits also bound the work. A directory that cannot be listed at all is
 * ITO_SCAN_UNREADABLE.
 *
 * The script cannot change modes, but an earlier build allowed it: a directory that is not owner-rwx is repaired
 * (and a file that is not owner-rw), because the script must always be able to list and clean up its own tree.
 * Nothing is running yet, and only what lstat says is a directory or a regular file is touched, never a link. */
static ito_scan_result ito_dir_usage(const char *path, int depth, uint32_t *entries, uint64_t *bytes) {
    if (depth > 32) {
        return ITO_SCAN_TOO_BIG;
    }
    struct stat self;
    if (lstat(path, &self) != 0 || !S_ISDIR(self.st_mode)) {
        return ITO_SCAN_UNREADABLE;
    }
    if ((self.st_mode & 0700) != 0700 && chmod(path, (self.st_mode & 07777) | 0700) != 0) {
        return ITO_SCAN_UNREADABLE;
    }
    DIR *dir = opendir(path);
    if (!dir) {
        return ITO_SCAN_UNREADABLE;
    }
    ito_scan_result result = ITO_SCAN_COMPLETE;
    struct dirent *entry;
    while (result == ITO_SCAN_COMPLETE && (entry = readdir(dir)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) {
            continue;
        }
        if (++*entries > ITO_FS_MAX_ENTRIES) {
            result = ITO_SCAN_TOO_BIG;
            break;
        }
        char child[PATH_MAX];
        struct stat st;
        if (snprintf(child, sizeof(child), "%s/%s", path, entry->d_name) >= (int) sizeof(child)) {
            result = ITO_SCAN_TOO_BIG;
            break;
        }
        if (lstat(child, &st) != 0) {
            result = ITO_SCAN_UNREADABLE;
            break;
        }
        if (S_ISREG(st.st_mode)) {
            if ((st.st_mode & 0600) != 0600) {
                (void) chmod(child, (st.st_mode & 07777) | 0600);
            }
            *bytes += (uint64_t) st.st_size;
        } else if (S_ISDIR(st.st_mode)) {
            result = ito_dir_usage(child, depth + 1, entries, bytes);
        }
    }
    closedir(dir);
    return result;
}

ito_js_job *ito_js_job_create(const ito_js_config *cfg) {
    if (!cfg || !cfg->source || (cfg->kind != ITO_JS_KIND_SCRIPT && cfg->kind != ITO_JS_KIND_MODULE) ||
        cfg->max_output_bytes == 0 || cfg->network < ITO_JS_NETWORK_NONE || cfg->network > ITO_JS_NETWORK_HOST ||
        (cfg->network == ITO_JS_NETWORK_HOST && !cfg->http.start) ||
        (cfg->module_count > 0 && !cfg->modules)) {
        return NULL;
    }

    struct ito_js_job *job = calloc(1, sizeof(*job));
    if (!job) {
        return NULL;
    }
    pthread_mutex_init(&job->lock, NULL);
    pthread_cond_init(&job->net_cond, NULL);
    job->cfg = *cfg;
    atomic_init(&job->reason, ITO_JS_INTERRUPT_NONE);

    job->source = ito_memdup_z(cfg->source, cfg->source_len);
    job->origin = ito_strdup(cfg->origin);
    if (!job->source || (cfg->origin && !job->origin)) {
        goto fail;
    }
    if (cfg->fs_root) {
        char resolved[PATH_MAX];
        struct stat st;
        if (cfg->fs_root[0] != '/' || !realpath(cfg->fs_root, resolved) || stat(resolved, &st) != 0 ||
            !S_ISDIR(st.st_mode)) {
            goto fail;
        }
        job->fs_root = strdup(resolved);
        if (!job->fs_root) {
            goto fail;
        }
        job->fs_root_len = strlen(job->fs_root);
        while (job->fs_root_len > 1 && job->fs_root[job->fs_root_len - 1] == '/') {
            job->fs_root[--job->fs_root_len] = '\0';
        }
        /* The directory is measured when the job runs, on the evaluation thread. */
        job->fs_quota = cfg->fs_quota_bytes ? cfg->fs_quota_bytes : ITO_DEFAULT_FS_QUOTA;
    }

    size_t extra = cfg->kind == ITO_JS_KIND_MODULE ? 1 : 0;
    job->modules = calloc(cfg->module_count + extra + 1, sizeof(ito_js_module));
    if (!job->modules) {
        goto fail;
    }
    if (extra) {
        job->modules[0].name = strdup(ITO_MAIN_MODULE);
        job->modules[0].source = ito_memdup_z(cfg->source, cfg->source_len);
        job->modules[0].source_len = cfg->source_len;
        if (!job->modules[0].name || !job->modules[0].source) {
            job->module_count = 1;
            goto fail;
        }
        job->module_count = 1;
    }
    for (size_t i = 0; i < cfg->module_count; i++) {
        const ito_js_module *m = &cfg->modules[i];
        if (!m->name || !m->name[0] || (!m->source && m->source_len > 0)) {
            goto fail;
        }
        ito_js_module *dst = &job->modules[job->module_count];
        dst->name = strdup(m->name);
        dst->source = ito_memdup_z(m->source ? m->source : "", m->source_len);
        dst->source_len = m->source_len;
        job->module_count++;
        if (!dst->name || !dst->source) {
            goto fail;
        }
    }

    /* From here the job owns copies; make cfg pointers point at them so nothing reads the caller's. */
    job->cfg.source = job->source;
    job->cfg.origin = job->origin;
    job->cfg.fs_root = job->fs_root;
    job->cfg.modules = job->modules;
    job->cfg.module_count = job->module_count;
    return job;

fail:
    ito_js_job_destroy(job);
    return NULL;
}

void ito_js_result_dispose(ito_js_result *result) {
    if (result) {
        free(result->text);
        result->text = NULL;
        result->text_len = 0;
    }
}

void ito_js_job_interrupt(ito_js_job *job, int reason) {
    if (!job || reason == ITO_JS_INTERRUPT_NONE) {
        return;
    }
    int expected = ITO_JS_INTERRUPT_NONE;
    atomic_compare_exchange_strong(&job->reason, &expected, reason);
    pthread_mutex_lock(&job->lock);
    if (job->qrt) {
        TJS_Stop(job->qrt);
    }
    pthread_cond_broadcast(&job->net_cond);
    pthread_mutex_unlock(&job->lock);
}

/* ---- interrupt handler (CPU, wall, cancellation) ---- */

static int ito_interrupt_cb(JSContext *ctx, void *opaque) {
    struct ito_js_job *job = opaque;
    if (atomic_load_explicit(&job->reason, memory_order_relaxed) != ITO_JS_INTERRUPT_NONE) {
        return 1;
    }
    if (job->wall_deadline_ns && ito_now_ns() >= job->wall_deadline_ns) {
        int expected = ITO_JS_INTERRUPT_NONE;
        atomic_compare_exchange_strong(&job->reason, &expected, ITO_JS_INTERRUPT_WALL);
        return 1;
    }
    if (job->cpu_budget_ns && ito_thread_cpu_ns() - job->cpu_start_ns >= job->cpu_budget_ns) {
        int expected = ITO_JS_INTERRUPT_NONE;
        atomic_compare_exchange_strong(&job->reason, &expected, ITO_JS_INTERRUPT_CPU);
        return 1;
    }
    return 0;
}

static void ito_wall_timer_cb(uv_timer_t *timer) {
    struct ito_js_job *job = timer->data;
    int expected = ITO_JS_INTERRUPT_NONE;
    atomic_compare_exchange_strong(&job->reason, &expected, ITO_JS_INTERRUPT_WALL);
    uv_stop(timer->loop);
}

/* ---- hooks used by the patched runtime ---- */

void tjs__ito_console(JSContext *ctx, int level, const char *text, size_t len) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (job && job->cfg.console) {
        job->cfg.console(job->cfg.console_context, level, text, len);
    }
}

const ito_js_module *tjs__ito_find_module(JSContext *ctx, const char *name) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job) {
        return NULL;
    }
    for (size_t i = 0; i < job->module_count; i++) {
        if (strcmp(job->modules[i].name, name) == 0) {
            return &job->modules[i];
        }
    }
    return NULL;
}

void tjs__ito_note_module_failure(JSContext *ctx) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    if (qrt && qrt->ito) {
        qrt->ito->module_failure = true;
    }
}

void tjs__ito_note_refusal(struct ito_js_job *job, int status) {
    if (job->refusal == 0) {
        job->refusal = status;
    }
}

int tjs__ito_net_admit(JSContext *ctx, const char *url) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job) {
        return UV_EACCES;
    }
    if (job->cfg.network != ITO_JS_NETWORK_HOST || !job->net_open) {
        tjs__ito_note_refusal(job, ITO_JS_NETWORK_REFUSED);
        return UV_EACCES;
    }
    if (strncasecmp(url, "http://", 7) != 0 && strncasecmp(url, "https://", 8) != 0) {
        tjs__ito_note_refusal(job, ITO_JS_NETWORK_REFUSED);
        return UV_EACCES;
    }
    if (job->requests >= job->cfg.max_requests) {
        tjs__ito_note_refusal(job, ITO_JS_REQUEST_LIMIT);
        return UV_EACCES;
    }
    job->requests++;
    return 0;
}

/* ---- filesystem confinement ----
 *
 * A path is accepted only when it is relative, has no ".." component, contains no NUL and none of
 * its existing components is a symbolic link. The tjs fs API has no way to create links, so the
 * directory the host hands over holds none unless the host put them there; the lstat walk is the
 * backstop for that case. */

int tjs__ito_fs_resolve(TJSRuntime *qrt, const char *rel, char *out, size_t cap) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job || !job->fs_root) {
        return UV_EACCES;
    }
    if (rel[0] == '/') {
        return UV_EACCES;
    }
    size_t n = job->fs_root_len;
    if (n + 1 >= cap) {
        return UV_ENAMETOOLONG;
    }
    memcpy(out, job->fs_root, n);
    out[n] = '\0';

    bool check_links = true;
    const char *p = rel;
    while (*p) {
        const char *e = p;
        while (*e && *e != '/') {
            e++;
        }
        size_t clen = (size_t) (e - p);
        if (clen == 2 && p[0] == '.' && p[1] == '.') {
            return UV_EACCES;
        }
        if (clen > 0 && !(clen == 1 && p[0] == '.')) {
            if (n + 1 + clen + 1 > cap) {
                return UV_ENAMETOOLONG;
            }
            out[n++] = '/';
            memcpy(out + n, p, clen);
            n += clen;
            out[n] = '\0';
            if (check_links) {
                struct stat st;
                if (lstat(out, &st) == 0) {
                    if (S_ISLNK(st.st_mode)) {
                        return UV_EACCES;
                    }
                } else if (errno == ENOENT || errno == ENOTDIR) {
                    check_links = false;
                } else {
                    return uv_translate_sys_error(errno);
                }
            }
        }
        p = *e ? e + 1 : e;
    }
    return 0;
}

char *tjs__ito_fs_path(JSContext *ctx, JSValueConst value) {
    size_t len;
    const char *s = JS_ToCStringLen(ctx, &len, value);
    if (!s) {
        return NULL;
    }
    if (strlen(s) != len) {
        JS_FreeCString(ctx, s);
        JS_ThrowTypeError(ctx, "path must not contain NUL");
        return NULL;
    }
    char buf[TJS_PATH_MAX];
    int r = tjs__ito_fs_resolve(TJS_GetRuntime(ctx), s, buf, sizeof(buf));
    JS_FreeCString(ctx, s);
    if (r != 0) {
        tjs_throw_errno(ctx, r);
        return NULL;
    }
    return js_strdup(ctx, buf);
}

JSValue tjs__ito_fs_virtual(JSContext *ctx, const char *absolute) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job || !job->fs_root || !absolute) {
        return JS_NewString(ctx, "");
    }
    size_t root_len = job->fs_root_len;
    if (strncmp(absolute, job->fs_root, root_len) == 0) {
        if (absolute[root_len] == '\0') {
            return JS_NewString(ctx, ".");
        }
        if (absolute[root_len] == '/') {
            return JS_NewString(ctx, absolute + root_len + 1);
        }
    }
    return JS_NewString(ctx, "");
}

int tjs__ito_fs_charge(TJSRuntime *qrt, uint64_t bytes) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job || !job->fs_root) {
        return UV_EACCES;
    }
    if (job->fs_full || bytes > job->fs_quota || job->fs_usage > job->fs_quota - bytes) {
        return UV_ENOSPC;
    }
    job->fs_usage += bytes;
    return 0;
}

void tjs__ito_fs_refund(TJSRuntime *qrt, uint64_t bytes) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (job) {
        job->fs_usage = bytes > job->fs_usage ? 0 : job->fs_usage - bytes;
    }
}

/* A write at an explicit offset costs what it adds beyond the file's current end. A write at the current
 * position, or to a descriptor opened for appending (the kernel writes at the end whatever the offset), costs its
 * full length: several can be queued before any runs, so the size says nothing yet.
 * Charges are made when a request is issued and are not given back if it later fails. */
int tjs__ito_fs_charge_write(TJSRuntime *qrt, uv_file fd, int64_t pos, size_t len) {
    struct stat st;
    if (fstat(fd, &st) != 0) {
        return uv_translate_sys_error(errno);
    }
    if (!S_ISREG(st.st_mode)) {
        return 0;
    }
    int status = fcntl(fd, F_GETFL);
    if (status < 0) {
        return uv_translate_sys_error(errno);
    }
    uint64_t cost = len;
    if (pos >= 0 && !(status & O_APPEND)) {
        uint64_t end = (uint64_t) pos + len;
        cost = end > (uint64_t) st.st_size ? end - (uint64_t) st.st_size : 0;
    }
    return tjs__ito_fs_charge(qrt, cost);
}

int tjs__ito_fs_charge_entry(TJSRuntime *qrt) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (!job || !job->fs_root) {
        return UV_EACCES;
    }
    if (job->fs_full || job->fs_entries >= ITO_FS_MAX_ENTRIES) {
        return UV_ENOSPC;
    }
    job->fs_entries++;
    return 0;
}

void tjs__ito_fs_release_entry(TJSRuntime *qrt) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    if (job && job->fs_entries > 0) {
        job->fs_entries--;
    }
}

/* ---- regular files the script holds open ---- */

void tjs__ito_fs_open_note(void *opaque, uint64_t dev, uint64_t ino) {
    struct ito_js_job *job = opaque;
    for (struct ito_open_file *f = job->opened; f; f = f->next) {
        if (f->dev == dev && f->ino == ino) {
            f->count++;
            return;
        }
    }
    struct ito_open_file *f = malloc(sizeof(*f));
    if (f) {
        f->dev = dev;
        f->ino = ino;
        f->count = 1;
        f->next = job->opened;
        job->opened = f;
    }
}

void tjs__ito_fs_close_note(void *opaque, uint64_t dev, uint64_t ino) {
    struct ito_js_job *job = opaque;
    for (struct ito_open_file **pp = &job->opened; *pp; pp = &(*pp)->next) {
        struct ito_open_file *f = *pp;
        if (f->dev == dev && f->ino == ino) {
            if (--f->count == 0) {
                *pp = f->next;
                free(f);
            }
            return;
        }
    }
}

bool tjs__ito_fs_is_open(TJSRuntime *qrt, uint64_t dev, uint64_t ino) {
    struct ito_js_job *job = qrt ? qrt->ito : NULL;
    for (struct ito_open_file *f = job ? job->opened : NULL; f; f = f->next) {
        if (f->dev == dev && f->ino == ino) {
            return true;
        }
    }
    return false;
}

/* ---- threadpool work that can be cancelled at teardown ---- */

struct ito_work_node {
    uv_work_t *req;
    uv_after_work_cb after;
    struct ito_work_node *next;
};

static void ito_work_done(uv_work_t *req, int status) {
    TJSRuntime *qrt = container_of(req->loop, TJSRuntime, loop);
    struct ito_js_job *job = qrt->ito;
    uv_after_work_cb after = NULL;
    for (struct ito_work_node **pp = &job->work; *pp; pp = &(*pp)->next) {
        if ((*pp)->req == req) {
            struct ito_work_node *node = *pp;
            *pp = node->next;
            after = node->after;
            free(node);
            break;
        }
    }
    if (after) {
        after(req, status);
    }
}

int tjs__ito_queue_work(uv_loop_t *loop, uv_work_t *req, uv_work_cb work_cb, uv_after_work_cb after_cb) {
    TJSRuntime *qrt = container_of(loop, TJSRuntime, loop);
    struct ito_js_job *job = qrt->ito;
    struct ito_work_node *node = malloc(sizeof(*node));
    if (!node) {
        return UV_ENOMEM;
    }
    node->req = req;
    node->after = after_cb;
    node->next = job->work;
    job->work = node;
    int r = uv_queue_work(loop, req, work_cb, ito_work_done);
    if (r != 0) {
        job->work = node->next;
        free(node);
    }
    return r;
}

/* Requests that have not started leave the queue at once (their callback then runs with UV_ECANCELED);
 * one already running is waited for, which the work caps bound. */
void tjs__ito_cancel_work(TJSRuntime *qrt) {
    for (struct ito_work_node *node = qrt->ito->work; node; node = node->next) {
        uv_cancel((uv_req_t *) node->req);
    }
}

/* ---- worker hooks the shared runtime still calls (this profile has no workers) ---- */

void tjs__worker_post_error(JSContext *ctx, JSValueConst error) {
    (void) ctx;
    (void) error;
}

/* ---- classification ---- */

static bool ito_contains(const char *haystack, const char *needle) {
    return haystack && strstr(haystack, needle) != NULL;
}

static int ito_interrupt_status(int reason) {
    switch (reason) {
        case ITO_JS_INTERRUPT_CANCEL:
            return ITO_JS_CANCELLED;
        case ITO_JS_INTERRUPT_WALL:
            return ITO_JS_TIMED_OUT;
        case ITO_JS_INTERRUPT_CPU:
            return ITO_JS_CPU_LIMIT;
        default:
            return ITO_JS_EXCEPTION;
    }
}

/* Maps a thrown value to a status. The text is inspected, never returned or logged. */
static int ito_classify(JSContext *ctx, struct ito_js_job *job, JSValueConst exc) {
    int reason = atomic_load(&job->reason);
    if (reason != ITO_JS_INTERRUPT_NONE) {
        return ito_interrupt_status(reason);
    }
    if (job->module_failure) {
        /* A refused http(s) import is a refusal, not a load failure. */
        return job->refusal != 0 ? job->refusal : ITO_JS_MODULE_LOAD;
    }
    int status = ITO_JS_EXCEPTION;
    /* At the heap limit the engine throws null when the error object does not fit, and reading an error
       can fail too. Reading runs plugin code (getters, proxies), so the limit stays in place; the
       flag is taken first, so an allocation refused while reading does not count. */
    bool out_of_memory = JS_IsOutOfMemorySeen(JS_GetRuntime(ctx));
    if (JS_IsNull(exc) && out_of_memory) {
        status = ITO_JS_HEAP_LIMIT;
    } else if (JS_IsError(exc)) {
        JSValue name = JS_GetPropertyStr(ctx, exc, "name");
        JSValue message = JS_GetPropertyStr(ctx, exc, "message");
        const char *n = JS_IsString(name) ? JS_ToCString(ctx, name) : NULL;
        const char *m = JS_IsString(message) ? JS_ToCString(ctx, message) : NULL;
        if (n && strcmp(n, "SyntaxError") == 0) {
            status = ITO_JS_SYNTAX;
        } else if (out_of_memory && (!n || strcmp(n, "InternalError") == 0)) {
            status = ITO_JS_HEAP_LIMIT;
        } else if (n && strcmp(n, "InternalError") == 0 && ito_contains(m, "out of memory")) {
            status = ITO_JS_HEAP_LIMIT;
        } else if (ito_contains(m, "stack overflow") || ito_contains(m, "call stack")) {
            status = ITO_JS_STACK_LIMIT;
        }
        if (n) {
            JS_FreeCString(ctx, n);
        }
        if (m) {
            JS_FreeCString(ctx, m);
        }
        JS_FreeValue(ctx, name);
        JS_FreeValue(ctx, message);
        /* A failed read leaves its own exception pending. */
        JS_FreeValue(ctx, JS_GetException(ctx));
    }
    if (status == ITO_JS_EXCEPTION && job->refusal != 0) {
        status = job->refusal;
    }
    return status;
}

/* ---- settlement of the main promise ---- */

static JSValue ito_on_settle(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv, int magic, JSValue *data) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt->ito;
    JSValue arg = argc > 0 ? argv[0] : JS_UNDEFINED;
    if (job->settled) {
        return JS_UNDEFINED;
    }
    job->settled = true;

    if (magic == 1) {
        job->settle_status = ito_classify(ctx, job, arg);
    } else {
        JSValue value = JS_DupValue(ctx, arg);
        if (job->cfg.kind == ITO_JS_KIND_SCRIPT) {
            /* An async global evaluation resolves to { value: completionValue }. */
            JSValue wrapped = JS_GetPropertyStr(ctx, value, "value");
            JS_FreeValue(ctx, value);
            value = wrapped;
        }
        if (!JS_IsString(value)) {
            job->settle_status = ITO_JS_NON_STRING;
        } else {
            uint32_t units = 0;
            JSValue length = JS_GetPropertyStr(ctx, value, "length");
            JS_ToUint32(ctx, &units, length);
            JS_FreeValue(ctx, length);
            if (units > job->cfg.max_output_bytes) {
                job->settle_status = ITO_JS_OUTPUT_LIMIT;
            } else {
                size_t len = 0;
                const char *s = JS_ToCStringLen(ctx, &len, value);
                if (!s) {
                    job->settle_status = ITO_JS_HEAP_LIMIT;
                } else if (len > job->cfg.max_output_bytes) {
                    job->settle_status = ITO_JS_OUTPUT_LIMIT;
                    JS_FreeCString(ctx, s);
                } else {
                    job->settle_text = ito_memdup_z(s, len);
                    job->settle_len = len;
                    job->settle_status = job->settle_text ? ITO_JS_OK : ITO_JS_HEAP_LIMIT;
                    JS_FreeCString(ctx, s);
                }
            }
        }
        JS_FreeValue(ctx, value);
    }
    uv_stop(&qrt->loop);
    return JS_UNDEFINED;
}

static bool ito_attach_settlement(JSContext *ctx, JSValueConst promise) {
    JSValue ok = JS_NewCFunctionData(ctx, ito_on_settle, 1, 0, 0, NULL);
    JSValue err = JS_NewCFunctionData(ctx, ito_on_settle, 1, 1, 0, NULL);
    JSAtom then = JS_NewAtom(ctx, "then");
    JSValue args[2] = { ok, err };
    JSValue ret = JS_Invoke(ctx, promise, then, 2, args);
    JS_FreeAtom(ctx, then);
    JS_FreeValue(ctx, ok);
    JS_FreeValue(ctx, err);
    bool failed = JS_IsException(ret);
    JS_FreeValue(ctx, ret);
    return !failed;
}

/* ---- overlay evaluated once per runtime, before the user's code ---- */

static const char ito_overlay[] =
    "(() => {\n"
    "  const g = globalThis;\n"
    "  const origin = g.__itoOrigin;\n"
    "  delete g.__itoOrigin;\n"
    "  const define = (name, value) => Object.defineProperty(g, name, { value, writable: true, configurable: true, enumerable: false });\n"
    "  define('window', g);\n"
    "  if (g.crypto) {\n"
    "    if (g.crypto.subtle && typeof g.SubtleCrypto === 'undefined') define('SubtleCrypto', g.crypto.subtle.constructor);\n"
    "    if (typeof g.Crypto === 'undefined') define('Crypto', g.crypto.constructor);\n"
    "  }\n"
    "  g.addEventListener('unhandledrejection', (event) => event.preventDefault());\n"
    "  if (typeof origin === 'string' && origin !== '') {\n"
    "    Object.defineProperty(g, 'location', { value: new URL(origin), configurable: true, enumerable: true });\n"
    "  }\n"
    "})();\n";

/* ---- the evaluation ---- */

static int ito_result_from_job(JSContext *ctx, struct ito_js_job *job, ito_js_result *result) {
    (void) ctx;
    int reason = atomic_load(&job->reason);
    if (job->settled) {
        if (job->settle_status == ITO_JS_OK) {
            result->text = job->settle_text;
            result->text_len = job->settle_len;
            job->settle_text = NULL;
        }
        return job->settle_status;
    }
    if (reason != ITO_JS_INTERRUPT_NONE) {
        return ito_interrupt_status(reason);
    }
    return -1;
}

static void ito_run(struct ito_js_job *job, ito_js_result *result) {
    job->wall_deadline_ns = job->cfg.wall_ms ? ito_now_ns() + (uint64_t) job->cfg.wall_ms * 1000000ull : 0;
    job->cpu_budget_ns = (uint64_t) job->cfg.cpu_ms * 1000000ull;
    job->cpu_start_ns = ito_thread_cpu_ns();

    if (atomic_load(&job->reason) != ITO_JS_INTERRUPT_NONE) {
        result->status = ito_interrupt_status(atomic_load(&job->reason));
        return;
    }

    if (job->fs_root) {
        /* What is already in the directory counts against the quota and the entry limit. */
        job->fs_entries = 0;
        job->fs_usage = 0;
        ito_scan_result scanned = ito_dir_usage(job->fs_root, 0, &job->fs_entries, &job->fs_usage);
        if (scanned == ITO_SCAN_UNREADABLE) {
            result->status = ITO_JS_FS_LIMIT;
            return;
        }
        if (scanned == ITO_SCAN_TOO_BIG) {
            /* The directory cannot be measured, so nothing may be added to it: creating and writing are refused
             * and deleting is allowed, which is how the script gets back under the limits. */
            job->fs_full = true;
        }
    }

    TJSRunOptions options;
    TJS_DefaultOptions(&options);
    options.mem_limit = 0;
    options.stack_size = job->cfg.stack_bytes ? (size_t) job->cfg.stack_bytes : ITO_DEFAULT_STACK;

    TJSRuntime *qrt = TJS_NewRuntimeIto(&options, job);
    if (!qrt) {
        result->status = ITO_JS_BOOTSTRAP;
        return;
    }
    JSContext *ctx = TJS_GetJSContext(qrt);
    JSRuntime *rt = JS_GetRuntime(ctx);

    pthread_mutex_lock(&job->lock);
    job->qrt = qrt;
    pthread_mutex_unlock(&job->lock);

    int status = -1;
    job->wall_timer_started = false;

    if (job->cfg.heap_bytes) {
        JS_SetMemoryLimit(rt, (size_t) job->cfg.heap_bytes);
    }
    JS_SetInterruptHandler(rt, ito_interrupt_cb, job);

    if (tjs__ito_http_open(qrt) != 0) {
        status = ITO_JS_BOOTSTRAP;
        goto done;
    }

    JSValue global = JS_GetGlobalObject(ctx);
    if (job->origin) {
        JS_SetPropertyStr(ctx, global, "__itoOrigin", JS_NewString(ctx, job->origin));
    }
    JSValue overlay = JS_Eval(ctx, ito_overlay, sizeof(ito_overlay) - 1, "<ito:overlay>", JS_EVAL_TYPE_GLOBAL);
    JS_FreeValue(ctx, global);
    if (JS_IsException(overlay)) {
        JSValue exc = JS_GetException(ctx);
        status = atomic_load(&job->reason) != ITO_JS_INTERRUPT_NONE ? ito_classify(ctx, job, exc) : ITO_JS_BOOTSTRAP;
        JS_FreeValue(ctx, exc);
        goto done;
    }
    JS_FreeValue(ctx, overlay);

    JSValue promise;
    if (job->cfg.kind == ITO_JS_KIND_MODULE) {
        static const char entry[] = "import('" ITO_MAIN_MODULE "').then((ns) => ns.default)";
        promise = JS_Eval(ctx, entry, sizeof(entry) - 1, "<ito:module>", JS_EVAL_TYPE_GLOBAL);
    } else {
        promise = JS_Eval(ctx, job->source, job->cfg.source_len, "<ito:script>", JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_ASYNC);
    }
    if (JS_IsException(promise)) {
        JSValue exc = JS_GetException(ctx);
        status = ito_classify(ctx, job, exc);
        JS_FreeValue(ctx, exc);
        goto done;
    }
    if (!ito_attach_settlement(ctx, promise)) {
        JS_FreeValue(ctx, promise);
        JSValue exc = JS_GetException(ctx);
        status = ito_classify(ctx, job, exc);
        JS_FreeValue(ctx, exc);
        goto done;
    }
    JS_FreeValue(ctx, promise);

    if (job->cfg.wall_ms) {
        uint64_t now = ito_now_ns();
        uint64_t remaining_ms = job->wall_deadline_ns > now ? (job->wall_deadline_ns - now) / 1000000ull + 1 : 1;
        uv_timer_init(&qrt->loop, &job->wall_timer);
        job->wall_timer.data = job;
        uv_timer_start(&job->wall_timer, ito_wall_timer_cb, remaining_ms, 0);
        uv_unref((uv_handle_t *) &job->wall_timer);
        job->wall_timer_started = true;
    }

    tjs__ito_run_loop(qrt);

    status = ito_result_from_job(ctx, job, result);
    if (status < 0) {
        if (JS_HasException(ctx)) {
            JSValue exc = JS_GetException(ctx);
            status = ito_classify(ctx, job, exc);
            JS_FreeValue(ctx, exc);
        } else {
            status = job->refusal != 0 ? job->refusal : (job->module_failure ? ITO_JS_MODULE_LOAD : ITO_JS_UNSETTLED);
        }
    }

done:
    result->status = status;
    result->requests = job->requests;
    if (job->wall_timer_started) {
        uv_close((uv_handle_t *) &job->wall_timer, NULL);
    }
    pthread_mutex_lock(&job->lock);
    job->qrt = NULL;
    pthread_mutex_unlock(&job->lock);
    TJS_FreeRuntime(qrt);
}

void ito_js_job_run(ito_js_job *job, ito_js_result *result) {
    memset(result, 0, sizeof(*result));
    if (!job || job->ran) {
        result->status = ITO_JS_INVALID;
        return;
    }
    job->ran = true;
    uint64_t wall0 = ito_now_ns();
    uint64_t cpu0 = ito_thread_cpu_ns();
    ito_run(job, result);
    result->wall_ms = (uint32_t) ((ito_now_ns() - wall0) / 1000000ull);
    result->cpu_ms = (uint32_t) ((ito_thread_cpu_ns() - cpu0) / 1000000ull);
}
