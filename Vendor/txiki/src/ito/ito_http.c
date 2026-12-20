/*
 * Host network bridge for the Ito profile. The runtime owns no network stack: fetch,
 * XMLHttpRequest and http(s) module imports all end in the two natives defined here, which
 * hand the request to the host (ito_js_http_host) and resolve a JS callback when the host
 * answers. Completions may arrive on any thread; they are queued and delivered on the loop
 * thread through one uv_async_t that keeps the loop alive only while requests are pending.
 */

#include "ito_private.h"
#include "private.h"
#include "utils.h"

#include <string.h>

static char *dup_cstr(const char *s) {
    return s ? strdup(s) : NULL;
}

static void done_free(struct ito_http_done *d) {
    if (!d) {
        return;
    }
    free(d->final_url);
    for (size_t i = 0; i < d->header_count * 2; i++) {
        free(d->headers[i]);
    }
    free(d->headers);
    free(d->body);
    free(d);
}

void ito_js_job_http_complete(ito_js_job *job, uint64_t id, const ito_js_http_response *r) {
    if (!job || !r) {
        return;
    }
    struct ito_http_done *d = calloc(1, sizeof(*d));
    if (!d) {
        return;
    }
    d->id = id;
    d->failure = r->failure;
    if (r->failure == ITO_JS_HTTP_OK) {
        d->status = r->status;
        d->final_url = dup_cstr(r->final_url);
        if (r->header_count > 0 && r->headers) {
            d->headers = calloc(r->header_count * 2, sizeof(char *));
            if (!d->headers) {
                done_free(d);
                return;
            }
            d->header_count = r->header_count;
            for (size_t i = 0; i < r->header_count * 2; i++) {
                d->headers[i] = dup_cstr(r->headers[i]);
            }
        }
        if (r->body_len > 0 && r->body) {
            d->body = malloc(r->body_len);
            if (!d->body) {
                done_free(d);
                return;
            }
            memcpy(d->body, r->body, r->body_len);
            d->body_len = r->body_len;
        }
    }

    pthread_mutex_lock(&job->lock);
    if (!job->net_open) {
        pthread_mutex_unlock(&job->lock);
        done_free(d);
        return;
    }
    if (job->sync_id == id && id != 0) {
        job->sync_done = d;
        pthread_cond_broadcast(&job->net_cond);
        pthread_mutex_unlock(&job->lock);
        return;
    }
    if (job->done_tail) {
        job->done_tail->next = d;
    } else {
        job->done_head = d;
    }
    job->done_tail = d;
    uv_async_send(&job->net_async);
    pthread_mutex_unlock(&job->lock);
}

/* ---- loop thread ---- */

static void pending_set_ref(struct ito_js_job *job) {
    if (job->pending_count > 0) {
        uv_ref((uv_handle_t *) &job->net_async);
    } else {
        uv_unref((uv_handle_t *) &job->net_async);
    }
}

static struct ito_http_pending *pending_take(struct ito_js_job *job, uint64_t id) {
    for (struct ito_http_pending **pp = &job->pending; *pp; pp = &(*pp)->next) {
        if ((*pp)->id == id) {
            struct ito_http_pending *p = *pp;
            *pp = p->next;
            job->pending_count--;
            return p;
        }
    }
    return NULL;
}

static JSValue headers_to_js(JSContext *ctx, char **kv, size_t count) {
    JSValue arr = JS_NewArray(ctx);
    for (size_t i = 0; i < count; i++) {
        JSValue pair = JS_NewArray(ctx);
        JS_SetPropertyUint32(ctx, pair, 0, JS_NewString(ctx, kv[2 * i] ? kv[2 * i] : ""));
        JS_SetPropertyUint32(ctx, pair, 1, JS_NewString(ctx, kv[2 * i + 1] ? kv[2 * i + 1] : ""));
        JS_SetPropertyUint32(ctx, arr, (uint32_t) i, pair);
    }
    return arr;
}

static void ito_net_async_cb(uv_async_t *handle) {
    TJSRuntime *qrt = handle->data;
    struct ito_js_job *job = qrt->ito;
    JSContext *ctx = qrt->ctx;

    pthread_mutex_lock(&job->lock);
    struct ito_http_done *list = job->done_head;
    job->done_head = job->done_tail = NULL;
    pthread_mutex_unlock(&job->lock);

    while (list) {
        struct ito_http_done *d = list;
        list = d->next;

        struct ito_http_pending *p = pending_take(job, d->id);
        if (p) {
            JSValue args[5];
            args[0] = JS_NewInt32(ctx, d->failure);
            args[1] = JS_NewInt32(ctx, d->status);
            args[2] = JS_NewString(ctx, d->final_url ? d->final_url : "");
            args[3] = headers_to_js(ctx, d->headers, d->header_count);
            args[4] = JS_NewArrayBufferCopy(ctx, d->body ? d->body : (const uint8_t *) "", d->body_len);
            tjs_call_handler(ctx, p->callback, 5, args);
            for (int i = 0; i < 5; i++) {
                JS_FreeValue(ctx, args[i]);
            }
            JS_FreeValue(ctx, p->callback);
            free(p);
        }
        done_free(d);
    }
    pending_set_ref(job);
}

int tjs__ito_http_open(TJSRuntime *qrt) {
    struct ito_js_job *job = qrt->ito;
    if (uv_async_init(&qrt->loop, &job->net_async, ito_net_async_cb) != 0) {
        return -1;
    }
    job->net_async.data = qrt;
    uv_unref((uv_handle_t *) &job->net_async);
    pthread_mutex_lock(&job->lock);
    job->net_open = true;
    pthread_mutex_unlock(&job->lock);
    return 0;
}

void tjs__ito_http_teardown(TJSRuntime *qrt) {
    struct ito_js_job *job = qrt->ito;
    if (!job) {
        return;
    }
    pthread_mutex_lock(&job->lock);
    bool was_open = job->net_open;
    job->net_open = false;
    struct ito_http_done *list = job->done_head;
    job->done_head = job->done_tail = NULL;
    struct ito_http_done *sync = job->sync_done;
    job->sync_done = NULL;
    pthread_mutex_unlock(&job->lock);

    while (list) {
        struct ito_http_done *d = list;
        list = d->next;
        done_free(d);
    }
    done_free(sync);

    while (job->pending) {
        struct ito_http_pending *p = job->pending;
        job->pending = p->next;
        if (job->cfg.http.cancel) {
            job->cfg.http.cancel(job->cfg.http.context, p->id);
        }
        JS_FreeValue(qrt->ctx, p->callback);
        free(p);
    }
    job->pending_count = 0;
    if (was_open) {
        uv_close((uv_handle_t *) &job->net_async, NULL);
    }
}

/* ---- request construction ---- */

typedef struct {
    char **strings; /* name, value, ... as js_malloc'd C strings */
    size_t count;   /* pairs */
} HeaderList;

static void headers_free(JSContext *ctx, HeaderList *h) {
    for (size_t i = 0; i < h->count * 2; i++) {
        JS_FreeCString(ctx, h->strings[i]);
    }
    js_free(ctx, h->strings);
    h->strings = NULL;
    h->count = 0;
}

static int headers_from_js(JSContext *ctx, JSValueConst arr, HeaderList *out) {
    out->strings = NULL;
    out->count = 0;
    if (JS_IsUndefined(arr) || JS_IsNull(arr)) {
        return 0;
    }
    JSValue lv = JS_GetPropertyStr(ctx, arr, "length");
    uint32_t n = 0;
    int rc = JS_ToUint32(ctx, &n, lv);
    JS_FreeValue(ctx, lv);
    if (rc || n > 256) {
        JS_ThrowTypeError(ctx, "invalid header list");
        return -1;
    }
    if (n == 0) {
        return 0;
    }
    out->strings = js_mallocz(ctx, sizeof(char *) * n * 2);
    if (!out->strings) {
        return -1;
    }
    for (uint32_t i = 0; i < n; i++) {
        JSValue pair = JS_GetPropertyUint32(ctx, arr, i);
        JSValue name = JS_GetPropertyUint32(ctx, pair, 0);
        JSValue value = JS_GetPropertyUint32(ctx, pair, 1);
        const char *ns = JS_ToCString(ctx, name);
        const char *vs = ns ? JS_ToCString(ctx, value) : NULL;
        JS_FreeValue(ctx, pair);
        JS_FreeValue(ctx, name);
        JS_FreeValue(ctx, value);
        if (!ns || !vs) {
            if (ns) JS_FreeCString(ctx, ns);
            headers_free(ctx, out);
            return -1;
        }
        out->strings[2 * i] = (char *) ns;
        out->strings[2 * i + 1] = (char *) vs;
        out->count = i + 1;
    }
    return 0;
}

/* hostFetch(method, url, headers, body, redirect, timeoutMs, kind, callback) -> id */
static JSValue tjs_ito_host_fetch(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt->ito;
    if (argc < 8 || !JS_IsFunction(ctx, argv[7])) {
        return JS_ThrowTypeError(ctx, "invalid host request");
    }

    const char *method = JS_ToCString(ctx, argv[0]);
    const char *url = method ? JS_ToCString(ctx, argv[1]) : NULL;
    if (!method || !url) {
        if (method) JS_FreeCString(ctx, method);
        return JS_EXCEPTION;
    }
    JSValue ret = JS_EXCEPTION;
    HeaderList headers = { 0 };
    int32_t redirect = 0, kind = 0;
    uint32_t timeout = 0;
    const uint8_t *body = NULL;
    size_t body_len = 0;

    if (headers_from_js(ctx, argv[2], &headers) != 0) {
        goto out;
    }
    if (!JS_IsNull(argv[3]) && !JS_IsUndefined(argv[3])) {
        body = JS_GetUint8Array(ctx, &body_len, argv[3]);
        if (!body) {
            goto out_headers;
        }
    }
    if (JS_ToInt32(ctx, &redirect, argv[4]) || JS_ToUint32(ctx, &timeout, argv[5]) || JS_ToInt32(ctx, &kind, argv[6])) {
        goto out_headers;
    }
    if (tjs__ito_net_admit(ctx, url) != 0) {
        ret = JS_ThrowTypeError(ctx, "network request refused");
        goto out_headers;
    }

    struct ito_http_pending *p = calloc(1, sizeof(*p));
    if (!p) {
        ret = JS_ThrowOutOfMemory(ctx);
        goto out_headers;
    }
    p->id = ++job->next_id;
    p->callback = JS_DupValue(ctx, argv[7]);
    p->next = job->pending;
    job->pending = p;
    job->pending_count++;
    pending_set_ref(job);

    ito_js_http_request req;
    memset(&req, 0, sizeof(req));
    req.id = p->id;
    req.kind = kind == ITO_JS_HTTP_SCRIPT ? ITO_JS_HTTP_SCRIPT : ITO_JS_HTTP_XHR;
    req.redirect = redirect == ITO_JS_HTTP_MANUAL || redirect == ITO_JS_HTTP_ERROR ? redirect : ITO_JS_HTTP_FOLLOW;
    req.timeout_ms = timeout;
    req.method = method;
    req.url = url;
    req.headers = (const char *const *) headers.strings;
    req.header_count = headers.count;
    req.body = body;
    req.body_len = body_len;
    job->cfg.http.start(job->cfg.http.context, &req);
    ret = JS_NewInt64(ctx, (int64_t) req.id);

out_headers:
    headers_free(ctx, &headers);
out:
    JS_FreeCString(ctx, method);
    JS_FreeCString(ctx, url);
    return ret;
}

static JSValue tjs_ito_host_fetch_abort(JSContext *ctx, JSValue this_val, int argc, JSValue *argv) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt->ito;
    int64_t id;
    if (argc < 1 || JS_ToInt64(ctx, &id, argv[0])) {
        return JS_EXCEPTION;
    }
    struct ito_http_pending *p = pending_take(job, (uint64_t) id);
    if (!p) {
        return JS_FALSE;
    }
    job->cfg.http.cancel(job->cfg.http.context, p->id);
    JS_FreeValue(ctx, p->callback);
    free(p);
    pending_set_ref(job);
    return JS_TRUE;
}

static const JSCFunctionListEntry tjs_ito_http_funcs[] = {
    TJS_CFUNC_DEF("hostFetch", 8, tjs_ito_host_fetch),
    TJS_CFUNC_DEF("hostFetchAbort", 1, tjs_ito_host_fetch_abort),
};

void tjs__mod_ito_http_init(JSContext *ctx, JSValue ns) {
    JS_SetPropertyFunctionList(ctx, ns, tjs_ito_http_funcs, countof(tjs_ito_http_funcs));
}

/* ---- blocking module fetch ---- */

int tjs__ito_http_load(JSContext *ctx, TBuf *out, const char *url) {
    TJSRuntime *qrt = TJS_GetRuntime(ctx);
    struct ito_js_job *job = qrt->ito;
    if (tjs__ito_net_admit(ctx, url) != 0) {
        return -1;
    }

    uint64_t id = ++job->next_id;
    pthread_mutex_lock(&job->lock);
    job->sync_id = id;
    job->sync_done = NULL;
    pthread_mutex_unlock(&job->lock);

    ito_js_http_request req;
    memset(&req, 0, sizeof(req));
    req.id = id;
    req.kind = ITO_JS_HTTP_SCRIPT;
    req.redirect = ITO_JS_HTTP_FOLLOW;
    req.method = "GET";
    req.url = url;
    job->cfg.http.start(job->cfg.http.context, &req);

    struct ito_http_done *done = NULL;
    pthread_mutex_lock(&job->lock);
    while (!job->sync_done) {
        if (atomic_load(&job->reason) != ITO_JS_INTERRUPT_NONE) {
            break;
        }
        if (job->wall_deadline_ns && uv_hrtime() >= job->wall_deadline_ns) {
            int expected = ITO_JS_INTERRUPT_NONE;
            atomic_compare_exchange_strong(&job->reason, &expected, ITO_JS_INTERRUPT_WALL);
            break;
        }
        struct timespec ts;
        clock_gettime(CLOCK_REALTIME, &ts);
        ts.tv_nsec += 50 * 1000000;
        if (ts.tv_nsec >= 1000000000) {
            ts.tv_sec += 1;
            ts.tv_nsec -= 1000000000;
        }
        pthread_cond_timedwait(&job->net_cond, &job->lock, &ts);
    }
    done = job->sync_done;
    job->sync_done = NULL;
    job->sync_id = 0;
    pthread_mutex_unlock(&job->lock);

    if (!done) {
        job->cfg.http.cancel(job->cfg.http.context, id);
        return -1;
    }
    int result = -1;
    if (done->failure == ITO_JS_HTTP_OK) {
        result = done->status;
        if (result == 200 && done->body_len > 0 && tbuf_put(out, done->body, done->body_len) != 0) {
            result = -1;
        }
    } else if (done->failure == ITO_JS_HTTP_REFUSED) {
        tjs__ito_note_refusal(job, ITO_JS_NETWORK_REFUSED);
    }
    done_free(done);
    return result;
}
