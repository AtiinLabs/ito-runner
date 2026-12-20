/*
 * Ito embedding API for the txiki.js runtime.
 *
 * Every evaluation creates a fresh runtime on the calling thread, runs one script or
 * module to settlement under explicit limits, and tears the runtime down again. The
 * caller owns the thread: it must have a stack of at least `stack_bytes` + 2 MiB.
 * Nothing in this header requires a process-wide TJS_Initialize call.
 */
#ifndef ITO_JS_H
#define ITO_JS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum ito_js_status {
    ITO_JS_OK = 0,
    ITO_JS_INVALID,          /* the request itself was malformed */
    ITO_JS_SYNTAX,           /* source failed to compile */
    ITO_JS_EXCEPTION,        /* uncaught exception or rejection */
    ITO_JS_TIMED_OUT,        /* wall deadline */
    ITO_JS_CPU_LIMIT,        /* CPU budget of the evaluation thread */
    ITO_JS_CANCELLED,        /* ito_js_job_interrupt(ITO_JS_INTERRUPT_CANCEL) */
    ITO_JS_HEAP_LIMIT,
    ITO_JS_STACK_LIMIT,
    ITO_JS_OUTPUT_LIMIT,
    ITO_JS_NON_STRING,       /* completion value is not a primitive string */
    ITO_JS_UNSETTLED,        /* the event loop drained with the result still pending */
    ITO_JS_MODULE_LOAD,      /* an import could not be resolved or loaded */
    ITO_JS_REQUEST_LIMIT,    /* the request budget was exhausted */
    ITO_JS_NETWORK_REFUSED,  /* network access was requested but is not permitted */
    ITO_JS_BOOTSTRAP,        /* the runtime could not be created */
    ITO_JS_FS_LIMIT          /* the private directory cannot be listed at all */
} ito_js_status;

typedef enum ito_js_interrupt_reason {
    ITO_JS_INTERRUPT_NONE = 0,
    ITO_JS_INTERRUPT_CANCEL = 1,
    ITO_JS_INTERRUPT_WALL = 2
} ito_js_interrupt_reason;

typedef enum ito_js_kind {
    ITO_JS_KIND_SCRIPT = 0,  /* classic script with top-level await; completion value is the result */
    ITO_JS_KIND_MODULE = 1   /* ES module; its awaited `default` export is the result */
} ito_js_kind;

/* How fetch, XMLHttpRequest and http(s) module imports reach the network. The runtime has no
 * network stack of its own: every request is handed to the host through `ito_js_http_host`. */
typedef enum ito_js_network {
    ITO_JS_NETWORK_NONE = 0,    /* every request is refused */
    ITO_JS_NETWORK_HOST = 1     /* requests go to ito_js_config.http */
} ito_js_network;

typedef enum ito_js_http_kind { ITO_JS_HTTP_XHR = 0, ITO_JS_HTTP_SCRIPT = 1 } ito_js_http_kind;
typedef enum ito_js_http_redirect { ITO_JS_HTTP_FOLLOW = 0, ITO_JS_HTTP_MANUAL = 1, ITO_JS_HTTP_ERROR = 2 } ito_js_http_redirect;

typedef enum ito_js_http_failure {
    ITO_JS_HTTP_OK = 0,
    ITO_JS_HTTP_NETWORK = 1,
    ITO_JS_HTTP_TIMED_OUT = 2,
    ITO_JS_HTTP_CANCELLED = 3,
    ITO_JS_HTTP_REFUSED = 4,      /* host policy refused the request */
    ITO_JS_HTTP_TOO_LARGE = 5
} ito_js_http_failure;

typedef struct ito_js_http_request {
    uint64_t id;
    int kind;                      /* ito_js_http_kind */
    int redirect;                  /* ito_js_http_redirect */
    uint32_t timeout_ms;           /* 0 = host default */
    const char *method;
    const char *url;
    const char *const *headers;    /* name, value, name, value, ... */
    size_t header_count;           /* number of pairs */
    const uint8_t *body;
    size_t body_len;
} ito_js_http_request;

typedef struct ito_js_http_response {
    int failure;                   /* ito_js_http_failure; the rest is ignored unless OK */
    int status;
    const char *final_url;
    const char *const *headers;    /* name, value, name, value, ... */
    size_t header_count;
    const uint8_t *body;
    size_t body_len;
} ito_js_http_response;

typedef struct ito_js_http_host {
    void *context;
    /* Called on the evaluation thread. Must copy the request and return at once; the answer
     * comes through ito_js_job_http_complete from any thread. */
    void (*start)(void *context, const ito_js_http_request *request);
    /* Best effort, any thread; completing a cancelled request is optional. */
    void (*cancel)(void *context, uint64_t id);
} ito_js_http_host;

typedef enum ito_js_log_level { ITO_JS_LOG_INFO = 0, ITO_JS_LOG_ERROR = 1 } ito_js_log_level;

typedef struct ito_js_module {
    const char *name;
    const char *source;
    size_t source_len;
} ito_js_module;

typedef void (*ito_js_console_fn)(void *context, int level, const char *text, size_t length);

typedef struct ito_js_config {
    int kind;                    /* ito_js_kind */
    const char *source;
    size_t source_len;
    uint32_t wall_ms;            /* 0 = no wall limit (caller's watchdog only) */
    uint32_t cpu_ms;             /* 0 = no CPU limit */
    uint64_t heap_bytes;         /* 0 = no limit; counts the runtime's own bootstrap heap too */
    uint64_t stack_bytes;        /* QuickJS stack guard; 0 = 1 MiB */
    uint32_t max_output_bytes;
    uint32_t max_requests;
    int network;                 /* ito_js_network */
    ito_js_http_host http;       /* required when network == ITO_JS_NETWORK_HOST */
    const char *origin;          /* base URL for `location` and relative requests, or NULL */
    const char *fs_root;         /* absolute private directory for tjs fs APIs, or NULL (fs unavailable) */
    uint64_t fs_quota_bytes;     /* cap on the directory's size, growth included; 0 = 16 MiB. The directory may hold
                                  * at most 10,000 files and directories, counted when the job runs; a directory beyond that (or too deep to count)
                                  * runs with the quota treated as full: nothing can be created or written, deleting is allowed. */
    const ito_js_module *modules;
    size_t module_count;
    ito_js_console_fn console;
    void *console_context;
} ito_js_config;

typedef struct ito_js_result {
    int status;                  /* ito_js_status */
    char *text;                  /* malloc'd UTF-8 result when status == ITO_JS_OK */
    size_t text_len;
    uint32_t wall_ms;
    uint32_t cpu_ms;
    uint32_t requests;
} ito_js_result;

typedef struct ito_js_job ito_js_job;

/* Process-wide one-time setup (none is needed today). Returns 1 when evaluations can run. Idempotent and thread-safe. */
int ito_js_initialize(void);

/* Copies the configuration. NULL on invalid configuration or allocation failure. */
ito_js_job *ito_js_job_create(const ito_js_config *config);

/* Blocks until the evaluation settles, fails, or is interrupted. At most one call per job. */
void ito_js_job_run(ito_js_job *job, ito_js_result *result);

/* Any thread, any time between create and destroy; safe before, during and after run. */
void ito_js_job_interrupt(ito_js_job *job, int reason);

/* Delivers the answer to a request started through ito_js_http_host. Any thread. The response is
 * copied. Unknown ids and answers after the evaluation ended are dropped. */
void ito_js_job_http_complete(ito_js_job *job, uint64_t id, const ito_js_http_response *response);

/* Only after run has returned (or never ran). */
void ito_js_job_destroy(ito_js_job *job);

void ito_js_result_dispose(ito_js_result *result);

/* Version of the embedded runtime, e.g. "26.11.0". */
const char *ito_js_runtime_version(void);

#ifdef __cplusplus
}
#endif

#endif
