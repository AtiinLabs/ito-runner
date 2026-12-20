/*
 * txiki.js
 *
 * Copyright (c) 2019-present Saúl Ibarra Corretgé <s@saghul.net>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#include "private.h"
#include "utils.h"

#ifdef TJS_ITO_EMBED
/* Threadpool work is tracked so teardown can cancel what has not started. */
#define uv_queue_work tjs__ito_queue_work
#endif

#include <string.h>
#include <uv.h>
#ifdef TJS_ITO_EMBED
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#endif


#ifdef TJS_ITO_EMBED
/* Paths from JS are confined to the host-provided directory (see ito_embed.c). */
#define TJS_FS_PATH(ctx, v)       ((const char *) tjs__ito_fs_path((ctx), (v)))
#define TJS_FS_PATH_FREE(ctx, p)  js_free((ctx), (void *) (p))
#define TJS_FS_VPATH(ctx, p)      tjs__ito_fs_virtual((ctx), (p))
#else
#define TJS_FS_PATH(ctx, v)       JS_ToCString((ctx), (v))
#define TJS_FS_PATH_FREE(ctx, p)  JS_FreeCString((ctx), (p))
#define TJS_FS_VPATH(ctx, p)      JS_NewString((ctx), (p))
#endif

typedef struct {
    JSContext *ctx;
    uv_file fd;
    JSValue path;
#ifdef TJS_ITO_EMBED
    /* a regular file's identity, registered with the quota while the handle is open (see tjs__ito_fs_open_note) */
    struct ito_js_job *ito_job;
    uint64_t ito_dev;
    uint64_t ito_ino;
    bool ito_tracked;
#endif
} TJSFile;

#ifdef TJS_ITO_EMBED
static void ito_file_untrack(TJSFile *f) {
    if (f->ito_tracked) {
        tjs__ito_fs_close_note(f->ito_job, f->ito_dev, f->ito_ino);
        f->ito_tracked = false;
    }
}
#endif

static void tjs_file_finalizer(JSRuntime *rt, JSValue val) {
    TJSFile *f = JS_GetOpaque(val, tjs__class_id_rt(rt, TJS_CLASS_FILE));
    if (f) {
#ifdef TJS_ITO_EMBED
        ito_file_untrack(f);
#endif
        if (f->fd != -1) {
            uv_fs_t req;
            uv_fs_close(NULL, &req, f->fd, NULL);
            uv_fs_req_cleanup(&req);
        }
        JS_FreeValueRT(rt, f->path);
        js_free_rt(rt, f);
    }
}

static JSClassDef tjs_file_class = {
    "File",
    .finalizer = tjs_file_finalizer,
};

typedef struct {
    JSContext *ctx;
    uv_dir_t *dir;
    JSValue path;
    bool done;
    bool reading;
} TJSDir;

static void tjs_dir_finalizer(JSRuntime *rt, JSValue val) {
    TJSDir *d = JS_GetOpaque(val, tjs__class_id_rt(rt, TJS_CLASS_DIR));
    if (d) {
        if (d->dir) {
            uv_fs_t req;
            uv_fs_closedir(NULL, &req, d->dir, NULL);
            uv_fs_req_cleanup(&req);
        }
        JS_FreeValueRT(rt, d->path);
        js_free_rt(rt, d);
    }
}

static JSClassDef tjs_dir_class = { "Directory", .finalizer = tjs_dir_finalizer };

typedef struct {
    JSValue name;
    uv_dirent_type_t type;
} TJSDirEnt;

static void tjs_dirent_finalizer(JSRuntime *rt, JSValue val) {
    TJSDirEnt *de = JS_GetOpaque(val, tjs__class_id_rt(rt, TJS_CLASS_DIRENT));
    if (de) {
        JS_FreeValueRT(rt, de->name);
        js_free_rt(rt, de);
    }
}

static JSClassDef tjs_dirent_class = { "DirEnt", .finalizer = tjs_dirent_finalizer };

typedef struct {
    uint64_t st_mode;
} TJSStatResult;

static void tjs_stat_finalizer(JSRuntime *rt, JSValue val) {
    TJSStatResult *sr = JS_GetOpaque(val, tjs__class_id_rt(rt, TJS_CLASS_STAT));
    if (sr) {
        js_free_rt(rt, sr);
    }
}

static JSClassDef tjs_stat_class = { "StatResult", .finalizer = tjs_stat_finalizer };

typedef struct {
    uv_fs_t req;
    JSContext *ctx;
    JSValue obj;
    TJSPromise result;
    TJSBufferRef buf_ref;
    /* Per-request storage so concurrent readdir requests don't share a slot. */
    uv_dirent_t dirent;
#ifdef TJS_ITO_EMBED
    /* quota bookkeeping, settled when the request completes (ito_fsreq_settle) */
    int ito_flags;
    uint64_t ito_bytes;
    uint64_t ito_dev;
    uint64_t ito_ino;
#endif
} TJSFsReq;

#ifdef TJS_ITO_EMBED
#define ITO_FR_ENTRY  1 /* one directory entry was charged; given back if the request fails */
#define ITO_FR_TRUNC  2 /* open: the file is truncated once it is open, and its old size goes back to the quota */
#define ITO_FR_UNLINK 4 /* unlink of a regular file of ito_bytes bytes, identity ito_dev/ito_ino */
#define ITO_FR_RMDIR  8 /* a directory entry goes away when the request succeeds */

/* Charges an entry for a request that creates one, or returns the errno to fail with. */
static int ito_entry_begin(JSContext *ctx, TJSFsReq *fr) {
    int r = tjs__ito_fs_charge_entry(TJS_GetRuntime(ctx));
    if (r == 0) {
        fr->ito_flags |= ITO_FR_ENTRY;
    }
    return r;
}

/* The request could not even be issued. */
static void ito_fsreq_abort(JSContext *ctx, TJSFsReq *fr) {
    if (fr->ito_flags & ITO_FR_ENTRY) {
        tjs__ito_fs_release_entry(TJS_GetRuntime(ctx));
    }
}

/* Whether `path` names nothing yet (so creating it adds an entry). */
static bool ito_is_new(const char *path) {
    struct stat st;
    return lstat(path, &st) != 0 && errno == ENOENT;
}

/* Runs first in the completion callback. Credit goes back to the quota only here, for what actually happened:
 * an open that failed (an 'x' open of an existing file, say) freed nothing. */
static void ito_fsreq_settle(TJSFsReq *fr) {
    uv_fs_t *req = &fr->req;
    TJSRuntime *qrt = TJS_GetRuntime(fr->ctx);

    if (req->result >= 0 && req->fs_type == UV_FS_OPEN && (fr->ito_flags & ITO_FR_TRUNC)) {
        uv_file fd = (uv_file) req->result;
        struct stat st;
        int err = 0;
        if (fstat(fd, &st) != 0) {
            err = uv_translate_sys_error(errno);
        } else if (S_ISREG(st.st_mode) && st.st_size > 0) {
            if (ftruncate(fd, 0) == 0) {
                tjs__ito_fs_refund(qrt, (uint64_t) st.st_size);
            } else {
                err = uv_translate_sys_error(errno);
            }
        }
        if (err != 0) {
            uv_fs_t closing;
            uv_fs_close(NULL, &closing, fd, NULL);
            uv_fs_req_cleanup(&closing);
            req->result = err;
        }
    }

    if (req->result < 0) {
        if (fr->ito_flags & ITO_FR_ENTRY) {
            tjs__ito_fs_release_entry(qrt);
        }
        return;
    }
    if (req->fs_type == UV_FS_UNLINK && (fr->ito_flags & ITO_FR_UNLINK)) {
        tjs__ito_fs_release_entry(qrt);
        /* A handle opened since the request was issued keeps the bytes (and can grow them): no credit. */
        if (!tjs__ito_fs_is_open(qrt, fr->ito_dev, fr->ito_ino)) {
            tjs__ito_fs_refund(qrt, fr->ito_bytes);
        }
    } else if (req->fs_type == UV_FS_RMDIR && (fr->ito_flags & ITO_FR_RMDIR)) {
        tjs__ito_fs_release_entry(qrt);
    }
}
#endif

typedef struct {
    uv_work_t req;
    TBuf dbuf;
    JSContext *ctx;
    int r;
    char *filename;
    TJSPromise result;
} TJSReadFileReq;

static JSValue tjs_new_file(JSContext *ctx, uv_file fd, const char *path) {
    TJSFile *f;
    JSValue obj;

    obj = JS_NewObjectClass(ctx, tjs__class_id(ctx, TJS_CLASS_FILE));
    if (JS_IsException(obj)) {
        return obj;
    }

    f = js_malloc(ctx, sizeof(*f));
    if (!f) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }

    f->path = TJS_FS_VPATH(ctx, path);
#ifdef TJS_ITO_EMBED
    if (JS_IsException(f->path)) {
        js_free(ctx, f);
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }
#endif
    f->ctx = ctx;
    f->fd = fd;
#ifdef TJS_ITO_EMBED
    f->ito_tracked = false;
    {
        struct ito_js_job *job = TJS_GetRuntime(ctx)->ito;
        struct stat st;
        if (job && fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
            f->ito_job = job;
            f->ito_dev = (uint64_t) st.st_dev;
            f->ito_ino = (uint64_t) st.st_ino;
            f->ito_tracked = true;
            tjs__ito_fs_open_note(job, f->ito_dev, f->ito_ino);
        }
    }
#endif

    JS_SetOpaque(obj, f);
    return obj;
}

static TJSFile *tjs_file_get(JSContext *ctx, JSValue obj) {
    return JS_GetOpaque2(ctx, obj, tjs__class_id(ctx, TJS_CLASS_FILE));
}

static JSValue tjs_new_dir(JSContext *ctx, uv_dir_t *dir, const char *path) {
    TJSDir *d;
    JSValue obj;

    obj = JS_NewObjectClass(ctx, tjs__class_id(ctx, TJS_CLASS_DIR));
    if (JS_IsException(obj)) {
        return obj;
    }

    d = js_malloc(ctx, sizeof(*d));
    if (!d) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }

    d->path = TJS_FS_VPATH(ctx, path);
#ifdef TJS_ITO_EMBED
    if (JS_IsException(d->path)) {
        js_free(ctx, d);
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }
#endif
    d->ctx = ctx;
    d->dir = dir;
    d->done = false;
    d->reading = false;

    JS_SetOpaque(obj, d);
    return obj;
}

static TJSDir *tjs_dir_get(JSContext *ctx, JSValue obj) {
    return JS_GetOpaque2(ctx, obj, tjs__class_id(ctx, TJS_CLASS_DIR));
}

static JSValue tjs_new_dirent(JSContext *ctx, uv_dirent_t *dent) {
    JSValue obj = JS_NewObjectClass(ctx, tjs__class_id(ctx, TJS_CLASS_DIRENT));
    if (JS_IsException(obj)) {
        return obj;
    }

    TJSDirEnt *de = js_malloc(ctx, sizeof(*de));
    if (!de) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }

    de->name = JS_NewString(ctx, dent->name);
    de->type = dent->type;

    JS_SetOpaque(obj, de);
    return obj;
}

static TJSDirEnt *tjs_dirent_get(JSContext *ctx, JSValue obj) {
    return JS_GetOpaque2(ctx, obj, tjs__class_id(ctx, TJS_CLASS_DIRENT));
}

static JSValue tjs_new_stat(JSContext *ctx, uv_stat_t *st) {
    JSValue obj = JS_NewObjectClass(ctx, tjs__class_id(ctx, TJS_CLASS_STAT));
    if (JS_IsException(obj)) {
        return obj;
    }

    TJSStatResult *sr = js_malloc(ctx, sizeof(*sr));
    if (!sr) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }

    sr->st_mode = st->st_mode;

#define SET_UINT64_FIELD(x)                                                                                            \
    JS_DefinePropertyValueStr(ctx, obj, STRINGIFY(x), JS_NewInt64(ctx, st->st_##x), JS_PROP_C_W_E);

    SET_UINT64_FIELD(dev);
    SET_UINT64_FIELD(mode);
    SET_UINT64_FIELD(nlink);
    SET_UINT64_FIELD(uid);
    SET_UINT64_FIELD(gid);
    SET_UINT64_FIELD(rdev);
    SET_UINT64_FIELD(ino);
    SET_UINT64_FIELD(size);
    SET_UINT64_FIELD(blksize);
    SET_UINT64_FIELD(blocks);
    SET_UINT64_FIELD(flags);
#undef SET_UINT64_FIELD

#define SET_TIMESPEC_FIELD(x)                                                                                          \
    JS_DefinePropertyValueStr(ctx,                                                                                     \
                              obj,                                                                                     \
                              STRINGIFY(x),                                                                            \
                              JS_NewDate(ctx, st->st_##x.tv_sec * 1e3 + st->st_##x.tv_nsec / 1e6),                     \
                              JS_PROP_C_W_E);
    SET_TIMESPEC_FIELD(atim);
    SET_TIMESPEC_FIELD(mtim);
    SET_TIMESPEC_FIELD(ctim);
    SET_TIMESPEC_FIELD(birthtim);
#undef SET_TIMESPEC_FIELD

    JS_SetOpaque(obj, sr);
    return obj;
}

static TJSStatResult *tjs_stat_get(JSContext *ctx, JSValue obj) {
    return JS_GetOpaque2(ctx, obj, tjs__class_id(ctx, TJS_CLASS_STAT));
}

static JSValue tjs_new_statfs(JSContext *ctx, uv_statfs_t *st) {
    JSValue obj = JS_NewObjectProto(ctx, JS_NULL);
    if (JS_IsException(obj)) {
        return obj;
    }

#define DEF_FIELD(x) JS_DefinePropertyValueStr(ctx, obj, STRINGIFY(x), JS_NewInt64(ctx, st->f_##x), JS_PROP_C_W_E);
    DEF_FIELD(type);
    DEF_FIELD(bsize);
    DEF_FIELD(blocks);
    DEF_FIELD(bfree);
    DEF_FIELD(bavail);
    DEF_FIELD(files);
    DEF_FIELD(ffree);
#undef DEF_FIELD

    return obj;
}

static JSValue tjs_fsreq_init(JSContext *ctx, TJSFsReq *fr, JSValue obj) {
    fr->ctx = ctx;
    fr->req.data = fr;
    fr->obj = JS_DupValue(ctx, obj);
    tjs_buf_ref_init(&fr->buf_ref);

    return TJS_InitPromise(ctx, &fr->result);
}

static void uv__fs_req_cb(uv_fs_t *req) {
    TJSFsReq *fr = req->data;
    if (!fr) {
        return;
    }

    JSContext *ctx = fr->ctx;
    JSValue arg;
    TJSFile *f;
    TJSDir *d;
    bool is_reject = false;

    /* Clear the reading flag on every readdir completion (success and error)
     * so the next dir.next() can proceed. */
    if (req->fs_type == UV_FS_READDIR) {
        d = tjs_dir_get(ctx, fr->obj);
        if (d) {
            d->reading = false;
        }
    }

#ifdef TJS_ITO_EMBED
    ito_fsreq_settle(fr);
#endif
    if (req->result < 0) {
        arg = tjs_new_error(ctx, fr->req.result);
        is_reject = true;
        goto skip;
    }

    switch (req->fs_type) {
        case UV_FS_OPEN:
            arg = tjs_new_file(ctx, fr->req.result, fr->req.path);
            break;
        case UV_FS_CLOSE:
            arg = JS_UNDEFINED;
            f = tjs_file_get(ctx, fr->obj);
            CHECK_NOT_NULL(f);
#ifdef TJS_ITO_EMBED
            ito_file_untrack(f);
#endif
            f->fd = -1;
            JS_FreeValue(ctx, f->path);
            f->path = JS_UNDEFINED;
            break;
        case UV_FS_READ:
            arg = fr->req.result == 0 ? JS_NULL : JS_NewInt32(ctx, fr->req.result);
            break;
        case UV_FS_WRITE:
            arg = JS_NewInt32(ctx, fr->req.result);
            break;

        case UV_FS_STAT:
        case UV_FS_LSTAT:
        case UV_FS_FSTAT:
            arg = tjs_new_stat(ctx, &fr->req.statbuf);
            break;

        case UV_FS_STATFS:
            arg = tjs_new_statfs(ctx, fr->req.ptr);
            break;

        case UV_FS_READLINK:
        case UV_FS_REALPATH:
            arg = TJS_FS_VPATH(ctx, fr->req.ptr);
            break;

        case UV_FS_COPYFILE:
        case UV_FS_FDATASYNC:
        case UV_FS_FSYNC:
        case UV_FS_FTRUNCATE:
        case UV_FS_MKDIR:
        case UV_FS_RENAME:
        case UV_FS_RMDIR:
        case UV_FS_UNLINK:
        case UV_FS_CHOWN:
        case UV_FS_LCHOWN:
        case UV_FS_FCHOWN:
        case UV_FS_CHMOD:
        case UV_FS_FCHMOD:
        case UV_FS_UTIME:
        case UV_FS_LUTIME:
        case UV_FS_FUTIME:
        case UV_FS_LINK:
        case UV_FS_SYMLINK:
            arg = JS_UNDEFINED;
            break;

        case UV_FS_MKDTEMP:
            arg = TJS_FS_VPATH(ctx, fr->req.path);
            break;

        case UV_FS_MKSTEMP:
            arg = tjs_new_file(ctx, fr->req.result, fr->req.path);
            break;

        case UV_FS_OPENDIR:
            arg = tjs_new_dir(ctx, fr->req.ptr, fr->req.path);
            break;

        case UV_FS_CLOSEDIR:
            arg = JS_UNDEFINED;
            d = tjs_dir_get(ctx, fr->obj);
            CHECK_NOT_NULL(d);
            d->dir = NULL;
            JS_FreeValue(ctx, d->path);
            d->path = JS_UNDEFINED;
            break;

        case UV_FS_READDIR:
            d = tjs_dir_get(ctx, fr->obj);
            d->done = fr->req.result == 0;
            arg = JS_NewObjectProto(ctx, JS_NULL);
            JS_DefinePropertyValueStr(ctx, arg, "done", JS_NewBool(ctx, d->done), JS_PROP_C_W_E);
            if (fr->req.result != 0) {
                JSValue item = tjs_new_dirent(ctx, &fr->dirent);
                JS_DefinePropertyValueStr(ctx, arg, "value", item, JS_PROP_C_W_E);
            }
            break;

        default:
            abort();
    }

#ifdef TJS_ITO_EMBED
    /* Creating the JS object can fail (out of memory). The descriptor or directory handle the request opened is
     * then nobody's: close it, or a script that keeps the heap full leaks one per attempt. The promise is
     * rejected with the pending exception instead of being resolved with it. */
    if (JS_IsException(arg)) {
        if (req->fs_type == UV_FS_OPEN || req->fs_type == UV_FS_MKSTEMP) {
            uv_fs_t closing;
            uv_fs_close(NULL, &closing, (uv_file) req->result, NULL);
            uv_fs_req_cleanup(&closing);
        } else if (req->fs_type == UV_FS_OPENDIR) {
            uv_fs_t closing;
            uv_fs_closedir(NULL, &closing, req->ptr, NULL);
            uv_fs_req_cleanup(&closing);
        }
        arg = JS_GetException(ctx);
        is_reject = true;
    }
#endif

skip:
    TJS_SettlePromise(ctx, &fr->result, is_reject, arg);

    JS_FreeValue(ctx, fr->obj);
    tjs_buf_ref_release(ctx, &fr->buf_ref);

    uv_fs_req_cleanup(&fr->req);
    js_free(ctx, fr);
}

/* File functions */

static JSValue tjs_file_rw(JSContext *ctx, JSValue this_val, int argc, JSValue *argv, int magic) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    /* arg 0: buffer */
    TJSBufferRef buf_ref;
    if (tjs_buf_ref_get(ctx, argv[0], &buf_ref)) {
        return JS_EXCEPTION;
    }

    /* arg 1: position (on the file) */
    int64_t pos = -1;
    if (!JS_IsUndefined(argv[1]) && JS_ToInt64(ctx, &pos, argv[1])) {
        tjs_buf_ref_release(ctx, &buf_ref);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    if (magic) {
        int charged = tjs__ito_fs_charge_write(TJS_GetRuntime(ctx), f->fd, pos, buf_ref.size);
        if (charged != 0) {
            tjs_buf_ref_release(ctx, &buf_ref);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        tjs_buf_ref_release(ctx, &buf_ref);
        return JS_EXCEPTION;
    }

    uv_buf_t b = uv_buf_init((char *) buf_ref.data, buf_ref.size);

    int r;
    if (magic) {
        r = uv_fs_write(tjs_get_loop(ctx), &fr->req, f->fd, &b, 1, pos, uv__fs_req_cb);
    } else {
        r = uv_fs_read(tjs_get_loop(ctx), &fr->req, f->fd, &b, 1, pos, uv__fs_req_cb);
    }
    if (r != 0) {
        tjs_buf_ref_release(ctx, &buf_ref);
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    tjs_fsreq_init(ctx, fr, this_val);
    fr->buf_ref = buf_ref;
    return fr->result.p;
}

static JSValue tjs_file_close(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    if (f->fd == -1) {
        return JS_NewSettledPromise(ctx, false, JS_UNDEFINED);
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_close(tjs_get_loop(ctx), &fr->req, f->fd, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_stat(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_fstat(tjs_get_loop(ctx), &fr->req, f->fd, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_truncate(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    int64_t offset = 0;
    if (!JS_IsUndefined(argv[0]) && JS_ToInt64(ctx, &offset, argv[0])) {
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        struct stat st;
        if (fstat(f->fd, &st) == 0 && S_ISREG(st.st_mode) && offset > (int64_t) st.st_size) {
            int charged = tjs__ito_fs_charge(TJS_GetRuntime(ctx), (uint64_t) offset - (uint64_t) st.st_size);
            if (charged != 0) {
                return tjs_throw_errno(ctx, charged);
            }
        }
    }
#endif

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_ftruncate(tjs_get_loop(ctx), &fr->req, f->fd, offset, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_sync(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_fsync(tjs_get_loop(ctx), &fr->req, f->fd, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_datasync(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_fdatasync(tjs_get_loop(ctx), &fr->req, f->fd, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

#ifndef TJS_ITO_EMBED
static JSValue tjs_file_chmod(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    int mode;
    if (JS_IsUndefined(argv[0]) || JS_ToInt32(ctx, &mode, argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a number for mode parameter");
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_fchmod(tjs_get_loop(ctx), &fr->req, f->fd, mode, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}
#endif

static JSValue tjs_file_chown(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    int uid;
    if (JS_IsUndefined(argv[0]) || JS_ToInt32(ctx, &uid, argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a number for uid parameter");
    }

    int gid;
    if (JS_IsUndefined(argv[1]) || JS_ToInt32(ctx, &gid, argv[1])) {
        return JS_ThrowTypeError(ctx, "expected a number for gid parameter");
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_fchown(tjs_get_loop(ctx), &fr->req, f->fd, uid, gid, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_utime(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    double atime;
    if (JS_ToFloat64(ctx, &atime, argv[0])) {
        return JS_EXCEPTION;
    }

    double mtime;
    if (JS_ToFloat64(ctx, &mtime, argv[1])) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    /* Date.getTime is in ms, convert to seconds. */
    int r = uv_fs_futime(tjs_get_loop(ctx), &fr->req, f->fd, atime / 1000, mtime / 1000, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_file_fileno(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }

    return JS_NewInt32(ctx, f->fd);
}

static JSValue tjs_file_path_get(JSContext *ctx, JSValue this_val) {
    TJSFile *f = tjs_file_get(ctx, this_val);
    if (!f) {
        return JS_EXCEPTION;
    }
    return JS_DupValue(ctx, f->path);
}

/* Dir functions */

static JSValue tjs_dir_close(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSDir *d = tjs_dir_get(ctx, this_val);
    if (!d) {
        return JS_EXCEPTION;
    }

    if (!d->dir) {
        return JS_NewSettledPromise(ctx, false, JS_UNDEFINED);
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    int r = uv_fs_closedir(tjs_get_loop(ctx), &fr->req, d->dir, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_dir_path_get(JSContext *ctx, JSValue this_val) {
    TJSDir *d = tjs_dir_get(ctx, this_val);
    if (!d) {
        return JS_EXCEPTION;
    }
    return JS_DupValue(ctx, d->path);
}

static JSValue tjs_dir_next(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSDir *d = tjs_dir_get(ctx, this_val);
    if (!d) {
        return JS_EXCEPTION;
    }

    if (!d->dir) {
        return JS_ThrowTypeError(ctx, "directory is closed");
    }

    if (d->done) {
        return JS_UNDEFINED;
    }

    if (d->reading) {
        return JS_ThrowTypeError(ctx, "directory iteration already in progress");
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        return JS_EXCEPTION;
    }

    memset(&fr->dirent, 0, sizeof(fr->dirent));
    d->dir->dirents = &fr->dirent;
    d->dir->nentries = 1;

    int r = uv_fs_readdir(tjs_get_loop(ctx), &fr->req, d->dir, uv__fs_req_cb);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    d->reading = true;

    return tjs_fsreq_init(ctx, fr, this_val);
}

static JSValue tjs_dir_iterator(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    return JS_DupValue(ctx, this_val);
}

/* DirEnt functions */

static JSValue tjs_dirent_name_get(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }
    return JS_DupValue(ctx, de->name);
}

static JSValue tjs_dirent_isblockdevice(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_BLOCK);
}

static JSValue tjs_dirent_ischaracterdevice(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_CHAR);
}

static JSValue tjs_dirent_isdirectory(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_DIR);
}

static JSValue tjs_dirent_isfifo(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_FIFO);
}

static JSValue tjs_dirent_isfile(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_FILE);
}

static JSValue tjs_dirent_issocket(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_SOCKET);
}

static JSValue tjs_dirent_issymlink(JSContext *ctx, JSValue this_val) {
    TJSDirEnt *de = tjs_dirent_get(ctx, this_val);
    if (!de) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, de->type == UV_DIRENT_LINK);
}

/* StatResult functions */

static JSValue tjs_stat_isblockdevice(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

#ifdef S_IFBLK
    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFBLK);
#else
    return JS_FALSE;
#endif
}

static JSValue tjs_stat_ischaracterdevice(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFCHR);
}

static JSValue tjs_stat_isdirectory(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFDIR);
}

static JSValue tjs_stat_isfifo(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFIFO);
}

static JSValue tjs_stat_isfile(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFREG);
}

static JSValue tjs_stat_issocket(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

#if defined(S_IFSOCK)
    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFSOCK);
#else
    return JS_FALSE;
#endif
}

static JSValue tjs_stat_issymlink(JSContext *ctx, JSValue this_val) {
    TJSStatResult *sr = tjs_stat_get(ctx, this_val);
    if (!sr) {
        return JS_EXCEPTION;
    }

    return JS_NewBool(ctx, (sr->st_mode & S_IFMT) == S_IFLNK);
}

/* Module functions */

static int js__uv_open_flags(const char *strflags, size_t len) {
    int flags = 0, read = 0, write = 0;

    for (int i = 0; i < len; i++) {
        switch (strflags[i]) {
            case 'r':
                read = 1;
                break;
            case 'w':
                write = 1;
                flags |= O_TRUNC | O_CREAT;
                break;
            case 'a':
                write = 1;
                flags |= O_APPEND | O_CREAT;
                break;
            case '+':
                read = 1;
                write = 1;
                break;
            case 'x':
                flags |= O_EXCL;
                break;
            default:
                break;
        }
    }

    flags |= read ? (write ? O_RDWR : O_RDONLY) : (write ? O_WRONLY : 0);
#ifdef TJS_ITO_EMBED
    flags |= O_NOFOLLOW;
#endif

    return flags;
}

static JSValue tjs_fs_open(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path;
    const char *strflags;
    size_t len;
    int flags;
    int32_t mode;

    path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    strflags = JS_ToCStringLen(ctx, &len, argv[1]);
    if (!strflags) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }
    flags = js__uv_open_flags(strflags, len);
    JS_FreeCString(ctx, strflags);

    mode = 0666;
    if (!JS_IsUndefined(argv[2]) && JS_ToInt32(ctx, &mode, argv[2])) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    /* A script can never make a file it cannot use again (or a directory it cannot enter): the owner always keeps
     * read and write. Nothing can change a mode afterwards (chmod is compiled out). */
    mode |= 0600;
    /* The truncation is done once the file is open (ito_fsreq_settle), where the size it frees is known and the
     * open is known to have succeeded. A file that does not exist yet adds an entry. */
    if (flags & O_TRUNC) {
        flags &= ~O_TRUNC;
        fr->ito_flags |= ITO_FR_TRUNC;
    }
    if ((flags & O_CREAT) && ito_is_new(path)) {
        int charged = ito_entry_begin(ctx, fr);
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, path);
            js_free(ctx, fr);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif
    int r = uv_fs_open(tjs_get_loop(ctx), &fr->req, path, flags, mode, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        ito_fsreq_abort(ctx, fr);
#endif
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_file_constructor(JSContext *ctx, JSValue new_target, int argc, JSValue *argv) {
    uv_file fd;

    if (JS_ToInt32(ctx, &fd, argv[0])) {
        return JS_EXCEPTION;
    }

    const char *path = "";
    if (argc > 1 && JS_IsString(argv[1])) {
        path = JS_ToCString(ctx, argv[1]);
        if (!path) {
            return JS_EXCEPTION;
        }
    }

    JSValue obj = tjs_new_file(ctx, fd, path);

    if (argc > 1 && JS_IsString(argv[1])) {
        JS_FreeCString(ctx, path);
    }

    return obj;
}

static JSValue tjs_fs_stat(JSContext *ctx, JSValue this_val, int argc, JSValue *argv, int magic) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    int r;
    if (magic) {
        r = uv_fs_lstat(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    } else {
        r = uv_fs_stat(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    }
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_stat_sync(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    uv_fs_t req;
    int r = uv_fs_stat(NULL, &req, path, NULL);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        uv_fs_req_cleanup(&req);
        return tjs_throw_errno(ctx, r);
    }

    JSValue ret = tjs_new_stat(ctx, &req.statbuf);
    uv_fs_req_cleanup(&req);

    return ret;
}

static JSValue tjs_fs_realpath(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_realpath(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_unlink(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        /* Credit comes back when the unlink succeeds. A file the script still holds open cannot be unlinked:
         * its bytes would stay on disk, and keep growing, outside the quota. */
        struct stat st;
        if (lstat(path, &st) == 0 && S_ISREG(st.st_mode)) {
            if (tjs__ito_fs_is_open(TJS_GetRuntime(ctx), (uint64_t) st.st_dev, (uint64_t) st.st_ino)) {
                TJS_FS_PATH_FREE(ctx, path);
                js_free(ctx, fr);
                return tjs_throw_errno(ctx, UV_EBUSY);
            }
            fr->ito_flags |= ITO_FR_UNLINK;
            fr->ito_bytes = (uint64_t) st.st_size;
            fr->ito_dev = (uint64_t) st.st_dev;
            fr->ito_ino = (uint64_t) st.st_ino;
        }
    }
#endif
    int r = uv_fs_unlink(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_rename(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    const char *new_path = TJS_FS_PATH(ctx, argv[1]);
    if (!new_path) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        TJS_FS_PATH_FREE(ctx, new_path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_rename(tjs_get_loop(ctx), &fr->req, path, new_path, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    TJS_FS_PATH_FREE(ctx, new_path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_mkdtemp(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *tpl = TJS_FS_PATH(ctx, argv[0]);
    if (!tpl) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, tpl);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        int charged = ito_entry_begin(ctx, fr);
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, tpl);
            js_free(ctx, fr);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif
    int r = uv_fs_mkdtemp(tjs_get_loop(ctx), &fr->req, tpl, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, tpl);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        ito_fsreq_abort(ctx, fr);
#endif
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_mkstemp(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *tpl = TJS_FS_PATH(ctx, argv[0]);
    if (!tpl) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, tpl);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        int charged = ito_entry_begin(ctx, fr);
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, tpl);
            js_free(ctx, fr);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif
    int r = uv_fs_mkstemp(tjs_get_loop(ctx), &fr->req, tpl, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, tpl);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        ito_fsreq_abort(ctx, fr);
#endif
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_rmdir(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    fr->ito_flags |= ITO_FR_RMDIR;
#endif
    int r = uv_fs_rmdir(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_mkdir(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    int32_t mode = 0777;
    if (argc >= 2 && !JS_IsUndefined(argv[1])) {
        if (JS_ToInt32(ctx, &mode, argv[1])) {
            TJS_FS_PATH_FREE(ctx, path);
            return JS_EXCEPTION;
        }
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        int charged = ito_entry_begin(ctx, fr);
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, path);
            js_free(ctx, fr);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif
#ifdef TJS_ITO_EMBED
    mode |= 0700; /* owner rwx whatever was asked: see tjs_fs_open */
#endif
    int r = uv_fs_mkdir(tjs_get_loop(ctx), &fr->req, path, mode, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        ito_fsreq_abort(ctx, fr);
#endif
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static int tjs__mkdir_sync(const char *path, int mode) {
    uv_fs_t req;
    int r = uv_fs_mkdir(NULL, &req, path, mode, NULL);
    uv_fs_req_cleanup(&req);
    return r;
}

static JSValue tjs_fs_mkdir_sync(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    int32_t mode = 0777;
    if (argc >= 2 && !JS_IsUndefined(argv[1])) {
        if (JS_ToInt32(ctx, &mode, argv[1])) {
            TJS_FS_PATH_FREE(ctx, path);
            return JS_EXCEPTION;
        }
    }

#ifdef TJS_ITO_EMBED
    int charged = tjs__ito_fs_charge_entry(TJS_GetRuntime(ctx));
    if (charged != 0) {
        TJS_FS_PATH_FREE(ctx, path);
        return tjs_throw_errno(ctx, charged);
    }
#endif
#ifdef TJS_ITO_EMBED
    mode |= 0700; /* owner rwx whatever was asked: see tjs_fs_open */
#endif
    int r = tjs__mkdir_sync(path, mode);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        tjs__ito_fs_release_entry(TJS_GetRuntime(ctx));
#endif
        return tjs_throw_errno(ctx, r);
    }

    return JS_UNDEFINED;
}

static JSValue tjs_fs_copyfile(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    const char *new_path = TJS_FS_PATH(ctx, argv[1]);
    if (!new_path) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    {
        struct stat st;
        int charged = 0;
        if (stat(path, &st) == 0 && S_ISREG(st.st_mode)) {
            charged = tjs__ito_fs_charge(TJS_GetRuntime(ctx), (uint64_t) st.st_size);
        }
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, path);
            TJS_FS_PATH_FREE(ctx, new_path);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        TJS_FS_PATH_FREE(ctx, new_path);
        return JS_EXCEPTION;
    }

#ifdef TJS_ITO_EMBED
    if (ito_is_new(new_path)) {
        int charged = ito_entry_begin(ctx, fr);
        if (charged != 0) {
            TJS_FS_PATH_FREE(ctx, path);
            TJS_FS_PATH_FREE(ctx, new_path);
            js_free(ctx, fr);
            return tjs_throw_errno(ctx, charged);
        }
    }
#endif
    int r = uv_fs_copyfile(tjs_get_loop(ctx), &fr->req, path, new_path, 0, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    TJS_FS_PATH_FREE(ctx, new_path);
    if (r != 0) {
#ifdef TJS_ITO_EMBED
        ito_fsreq_abort(ctx, fr);
#endif
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static JSValue tjs_fs_readdir(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_opendir(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

static void tjs__readfile_work_cb(uv_work_t *req) {
    TJSReadFileReq *fr = req->data;
    CHECK_NOT_NULL(fr);

    fr->r = tjs__load_file(fr->ctx, &fr->dbuf, fr->filename);
}

static void tjs__readfile_after_work_cb(uv_work_t *req, int status) {
    TJSReadFileReq *fr = req->data;
    CHECK_NOT_NULL(fr);

    JSContext *ctx = fr->ctx;
    JSValue arg;
    bool is_reject = false;

    if (status != 0) {
        arg = tjs_new_error(ctx, status);
        is_reject = true;
    } else if (fr->r < 0) {
        arg = tjs_new_error(ctx, fr->r);
        is_reject = true;
    } else {
        /* The buffer was allocated with raw (untracked) realloc on the worker
           thread to avoid a data race on QJS malloc_state. We must copy it
           into a QJS-tracked allocation here because ArrayBuffer.prototype.transfer
           calls js_realloc on the backing buffer, which would corrupt malloc_state
           if the buffer was never tracked. */
        size_t size = fr->dbuf.size;
        if (size == 0) {
            arg = TJS_NewUint8Array(ctx, NULL, 0);
            if (JS_IsException(arg)) {
                is_reject = true;
            }
        } else {
            uint8_t *buf = js_malloc(ctx, size);
            if (buf) {
                memcpy(buf, fr->dbuf.buf, size);
                arg = TJS_NewUint8Array(ctx, buf, size);
                if (JS_IsException(arg)) {
                    js_free(ctx, buf);
                    is_reject = true;
                }
            } else {
                arg = JS_EXCEPTION;
                is_reject = true;
            }
        }
    }

    TJS_SettlePromise(ctx, &fr->result, is_reject, arg);

    tbuf_free(&fr->dbuf);
    js_free(ctx, fr->filename);
    js_free(ctx, fr);
}

static JSValue tjs_fs_readfile(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSReadFileReq *fr = js_malloc(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    fr->ctx = ctx;
    tbuf_init(NULL, &fr->dbuf);
    fr->r = -1;
    fr->filename = js_strdup(ctx, path);
    fr->req.data = fr;
    TJS_FS_PATH_FREE(ctx, path);

    int r = uv_queue_work(tjs_get_loop(ctx), &fr->req, tjs__readfile_work_cb, tjs__readfile_after_work_cb);
    if (r != 0) {
        js_free(ctx, fr->filename);
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return TJS_InitPromise(ctx, &fr->result);
}

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_xchown(JSContext *ctx, JSValue this_val, int argc, JSValue *argv, int magic) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    int uid;
    if (JS_IsUndefined(argv[1]) || JS_ToInt32(ctx, &uid, argv[1])) {
        return JS_ThrowTypeError(ctx, "expected a number for uid parameter");
    }

    int gid;
    if (JS_IsUndefined(argv[2]) || JS_ToInt32(ctx, &gid, argv[2])) {
        return JS_ThrowTypeError(ctx, "expected a number for gid parameter");
    }

    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        JS_FreeCString(ctx, path);
        return JS_EXCEPTION;
    }

    int r = (magic == 1 ? uv_fs_lchown : uv_fs_chown)(tjs_get_loop(ctx), &fr->req, path, uid, gid, uv__fs_req_cb);
    JS_FreeCString(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_chmod(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    int mode;
    if (JS_IsUndefined(argv[1]) || JS_ToInt32(ctx, &mode, argv[1])) {
        return JS_ThrowTypeError(ctx, "expected a number for mode parameter");
    }

    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_chmod(tjs_get_loop(ctx), &fr->req, path, mode, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

static JSValue tjs_fs_xutime(JSContext *ctx, JSValue this_val, int argc, JSValue *argv, int magic) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    double atime;
    if (JS_ToFloat64(ctx, &atime, argv[1])) {
        return JS_EXCEPTION;
    }

    double mtime;
    if (JS_ToFloat64(ctx, &mtime, argv[2])) {
        return JS_EXCEPTION;
    }

    const char *path = TJS_FS_PATH(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        TJS_FS_PATH_FREE(ctx, path);
        return JS_EXCEPTION;
    }

    /* Date.getTime is in ms, convert to seconds. */
    int r = (magic == 1 ? uv_fs_lutime
                        : uv_fs_utime)(tjs_get_loop(ctx), &fr->req, path, atime / 1000, mtime / 1000, uv__fs_req_cb);
    TJS_FS_PATH_FREE(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_readlink(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        JS_FreeCString(ctx, path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_readlink(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    JS_FreeCString(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_link(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }
    if (!JS_IsString(argv[1])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    const char *path2 = JS_ToCString(ctx, argv[1]);
    if (!path2) {
        JS_FreeCString(ctx, path);
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        JS_FreeCString(ctx, path);
        JS_FreeCString(ctx, path2);
        return JS_EXCEPTION;
    }

    int r = uv_fs_link(tjs_get_loop(ctx), &fr->req, path, path2, uv__fs_req_cb);
    JS_FreeCString(ctx, path);
    JS_FreeCString(ctx, path2);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_symlink(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }
    if (!JS_IsString(argv[1])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    const char *path2 = JS_ToCString(ctx, argv[1]);
    if (!path2) {
        JS_FreeCString(ctx, path);
        return JS_EXCEPTION;
    }

    int flags;
    if (JS_ToInt32(ctx, &flags, argv[2])) {
        JS_FreeCString(ctx, path);
        JS_FreeCString(ctx, path2);
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        JS_FreeCString(ctx, path);
        JS_FreeCString(ctx, path2);
        return JS_EXCEPTION;
    }

    int r = uv_fs_symlink(tjs_get_loop(ctx), &fr->req, path, path2, flags, uv__fs_req_cb);
    JS_FreeCString(ctx, path);
    JS_FreeCString(ctx, path2);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

#ifndef TJS_ITO_EMBED
static JSValue tjs_fs_statfs(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    if (!JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "expected a string for path parameter");
    }

    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) {
        return JS_EXCEPTION;
    }

    TJSFsReq *fr = js_mallocz(ctx, sizeof(*fr));
    if (!fr) {
        JS_FreeCString(ctx, path);
        return JS_EXCEPTION;
    }

    int r = uv_fs_statfs(tjs_get_loop(ctx), &fr->req, path, uv__fs_req_cb);
    JS_FreeCString(ctx, path);
    if (r != 0) {
        js_free(ctx, fr);
        return tjs_throw_errno(ctx, r);
    }

    return tjs_fsreq_init(ctx, fr, JS_UNDEFINED);
}
#endif

static const JSCFunctionListEntry tjs_file_proto_funcs[] = {
    TJS_CFUNC_MAGIC_DEF("read", 2, tjs_file_rw, 0),
    TJS_CFUNC_MAGIC_DEF("write", 2, tjs_file_rw, 1),
    TJS_CFUNC_DEF("close", 0, tjs_file_close),
    TJS_CFUNC_DEF("fileno", 0, tjs_file_fileno),
    TJS_CFUNC_DEF("stat", 0, tjs_file_stat),
    TJS_CFUNC_DEF("truncate", 1, tjs_file_truncate),
    TJS_CFUNC_DEF("sync", 0, tjs_file_sync),
    TJS_CFUNC_DEF("datasync", 0, tjs_file_datasync),
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("chmod", 1, tjs_file_chmod),
#endif
    TJS_CFUNC_DEF("chown", 2, tjs_file_chown),
    TJS_CFUNC_DEF("utime", 2, tjs_file_utime),
    TJS_CGETSET_DEF("path", tjs_file_path_get, NULL),
    JS_PROP_STRING_DEF("[Symbol.toStringTag]", "FileHandle", JS_PROP_C_W_E),
    JS_CFUNC_DEF("[Symbol.asyncDispose]", 0, tjs_file_close),
};

static const JSCFunctionListEntry tjs_dir_proto_funcs[] = {
    TJS_CFUNC_DEF("close", 0, tjs_dir_close),
    JS_CGETSET_DEF("path", tjs_dir_path_get, NULL),
    TJS_CFUNC_DEF("next", 0, tjs_dir_next),
    JS_PROP_STRING_DEF("[Symbol.toStringTag]", "DirHandle", JS_PROP_C_W_E),
    TJS_CFUNC_DEF("[Symbol.asyncIterator]", 0, tjs_dir_iterator),
    JS_CFUNC_DEF("[Symbol.asyncDispose]", 0, tjs_dir_close),
};

static const JSCFunctionListEntry tjs_dirent_proto_funcs[] = {
    TJS_CGETSET_DEF("isBlockDevice", tjs_dirent_isblockdevice, NULL),
    TJS_CGETSET_DEF("isCharacterDevice", tjs_dirent_ischaracterdevice, NULL),
    TJS_CGETSET_DEF("isDirectory", tjs_dirent_isdirectory, NULL),
    TJS_CGETSET_DEF("isFIFO", tjs_dirent_isfifo, NULL),
    TJS_CGETSET_DEF("isFile", tjs_dirent_isfile, NULL),
    TJS_CGETSET_DEF("isSocket", tjs_dirent_issocket, NULL),
    TJS_CGETSET_DEF("isSymbolicLink", tjs_dirent_issymlink, NULL),
    TJS_CGETSET_DEF("name", tjs_dirent_name_get, NULL),
    JS_PROP_STRING_DEF("[Symbol.toStringTag]", "DirEnt", JS_PROP_C_W_E),
};

static const JSCFunctionListEntry tjs_stat_proto_funcs[] = {
    TJS_CGETSET_DEF("isBlockDevice", tjs_stat_isblockdevice, NULL),
    TJS_CGETSET_DEF("isCharacterDevice", tjs_stat_ischaracterdevice, NULL),
    TJS_CGETSET_DEF("isDirectory", tjs_stat_isdirectory, NULL),
    TJS_CGETSET_DEF("isFIFO", tjs_stat_isfifo, NULL),
    TJS_CGETSET_DEF("isFile", tjs_stat_isfile, NULL),
    TJS_CGETSET_DEF("isSocket", tjs_stat_issocket, NULL),
    TJS_CGETSET_DEF("isSymbolicLink", tjs_stat_issymlink, NULL),
    JS_PROP_STRING_DEF("[Symbol.toStringTag]", "StatResult", JS_PROP_C_W_E),
};

static const JSCFunctionListEntry tjs_fs_funcs[] = {
    TJS_UVCONST(FS_SYMLINK_DIR),
    TJS_UVCONST(FS_SYMLINK_JUNCTION),
    TJS_CFUNC_DEF("open", 3, tjs_fs_open),
    TJS_CFUNC_MAGIC_DEF("stat", 1, tjs_fs_stat, 0),
    TJS_CFUNC_MAGIC_DEF("lstat", 1, tjs_fs_stat, 1),
    TJS_CFUNC_DEF("realPath", 1, tjs_fs_realpath),
    TJS_CFUNC_DEF("unlink", 1, tjs_fs_unlink),
    TJS_CFUNC_DEF("rename", 2, tjs_fs_rename),
    TJS_CFUNC_DEF("makeTempDir", 1, tjs_fs_mkdtemp),
    TJS_CFUNC_DEF("mkstemp", 1, tjs_fs_mkstemp),
    TJS_CFUNC_DEF("rmdir", 1, tjs_fs_rmdir),
    TJS_CFUNC_DEF("mkdir", 2, tjs_fs_mkdir),
    TJS_CFUNC_DEF("copyFile", 2, tjs_fs_copyfile),
    TJS_CFUNC_DEF("readDir", 1, tjs_fs_readdir),
    TJS_CFUNC_DEF("readFile", 1, tjs_fs_readfile),
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_MAGIC_DEF("chown", 3, tjs_fs_xchown, 0),
#endif
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_MAGIC_DEF("lchown", 3, tjs_fs_xchown, 1),
#endif
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("chmod", 2, tjs_fs_chmod),
#endif
    TJS_CFUNC_MAGIC_DEF("utime", 3, tjs_fs_xutime, 0),
    TJS_CFUNC_MAGIC_DEF("lutime", 3, tjs_fs_xutime, 1),
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("readLink", 1, tjs_fs_readlink),
#endif
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("link", 2, tjs_fs_link),
#endif
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("symlink", 3, tjs_fs_symlink),
#endif
#ifndef TJS_ITO_EMBED
    TJS_CFUNC_DEF("statFs", 1, tjs_fs_statfs),
#endif
    /* Internal */
    TJS_CFUNC_DEF("mkdirSync", 2, tjs_fs_mkdir_sync),
    TJS_CFUNC_DEF("statSync", 1, tjs_fs_stat_sync),
};

void tjs__mod_fs_init(JSContext *ctx, JSValue ns) {
    JSValue proto;

    /* File object */
    CHECK_EQ(tjs__class_register(ctx, TJS_CLASS_FILE, &tjs_file_class), 0);
    proto = JS_NewObject(ctx);
    JS_SetPropertyFunctionList(ctx, proto, tjs_file_proto_funcs, countof(tjs_file_proto_funcs));
    JS_SetClassProto(ctx, tjs__class_id(ctx, TJS_CLASS_FILE), proto);
    JSValue file_ctor = JS_NewCFunction2(ctx, tjs_file_constructor, "File", 2, JS_CFUNC_constructor, 0);
    JS_DefinePropertyValueStr(ctx, ns, "File", file_ctor, JS_PROP_C_W_E);

    /* Dir object */
    CHECK_EQ(tjs__class_register(ctx, TJS_CLASS_DIR, &tjs_dir_class), 0);
    proto = JS_NewObject(ctx);
    JS_SetPropertyFunctionList(ctx, proto, tjs_dir_proto_funcs, countof(tjs_dir_proto_funcs));
    JS_SetClassProto(ctx, tjs__class_id(ctx, TJS_CLASS_DIR), proto);

    /* DirEnt object */
    CHECK_EQ(tjs__class_register(ctx, TJS_CLASS_DIRENT, &tjs_dirent_class), 0);
    proto = JS_NewObject(ctx);
    JS_SetPropertyFunctionList(ctx, proto, tjs_dirent_proto_funcs, countof(tjs_dirent_proto_funcs));
    JS_SetClassProto(ctx, tjs__class_id(ctx, TJS_CLASS_DIRENT), proto);

    /* StatResult object */
    CHECK_EQ(tjs__class_register(ctx, TJS_CLASS_STAT, &tjs_stat_class), 0);
    proto = JS_NewObject(ctx);
    JS_SetPropertyFunctionList(ctx, proto, tjs_stat_proto_funcs, countof(tjs_stat_proto_funcs));
    JS_SetClassProto(ctx, tjs__class_id(ctx, TJS_CLASS_STAT), proto);

    JS_SetPropertyFunctionList(ctx, ns, tjs_fs_funcs, countof(tjs_fs_funcs));
}
