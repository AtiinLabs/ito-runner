/* Compute-only guest ABI. This file is compiled into WASM, NEVER native. */
#include "quickjs.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

__attribute__((import_module("ito_control"), import_name("poll")))
extern int ito_control_poll(void);

static int failure;
static char *output;
static uint32_t output_length;
static int used;
/* The evaluation's fixed wall-clock instant in milliseconds since the Unix epoch,
   supplied by the host. It is the only time source: Date.now() and every clock
   libc can ask for read this single value, so no program can observe elapsed time. */
static int64_t clock_epoch_ms;

/* Reached through ito-libc-traps.c (--wrap of the WASI clock import). Realtime and
   monotonic clocks report the fixed instant; CPU-time clocks stay trapped there. */
uint64_t ito_clock_nanoseconds(void) {
    return (uint64_t)clock_epoch_ms * UINT64_C(1000000);
}

void ito_qjs_record_failure(JSContext *ctx, int status) {
    (void)ctx;
    if (!failure)
        failure = status;
}

static int interrupt(JSContext *ctx, void *opaque) {
    (void)ctx;
    (void)opaque;
    int status = ito_control_poll();
    if (!failure && status)
        failure = status;
    return failure != 0;
}

/* A reproducible, explicitly non-cryptographic seed provider for Math.random
   and hash-table seeds. It is not an OS entropy implementation. Outer VM fuel
   bounds adversarial hash collisions independently of the guest engine. */
static int seed_bytes(void *opaque, uint8_t *bytes, size_t length) {
    uint64_t *state = opaque;
    for (size_t i = 0; i < length; i++) {
        *state ^= *state << 13;
        *state ^= *state >> 7;
        *state ^= *state << 17;
        bytes[i] = (unsigned char)*state;
    }
    return 0;
}

uint32_t ito_alloc(uint32_t length) {
    if (used || length == 0 || length > 512 * 1024 + 1)
        return 0;
    return (uint32_t)(uintptr_t)malloc(length);
}

/* Status values match BoundedScriptError; exception contents are never read. */
int ito_evaluate(uint32_t pointer, uint32_t length, uint32_t max_output,
                 int64_t epoch_ms) {
    if (used || !pointer || length > 512 * 1024 ||
        max_output < 1 || max_output > 65536 ||
        epoch_ms < 0 || epoch_ms > INT64_C(8640000000000000))
        return 1;
    used = 1;
    clock_epoch_ms = epoch_ms;
    const char *source = (const char *)(uintptr_t)pointer;
    uint64_t seed = UINT64_C(0x69746f2d636f7265);
    JSRuntimeOptions options = {
        .version = JS_RUNTIME_OPTIONS_VERSION,
        .random_bytes = seed_bytes,
        .random_opaque = &seed
    };
    int status = 6;
    JSRuntime *rt = JS_NewRuntime3(&options);
    if (!rt)
        return status;
    JS_SetMemoryLimit(rt, 32 * 1024 * 1024);
    /* Reserve half the physical C stack for overflow reporting and unwinding.
       Giving QuickJS the entire shadow stack lets error construction overwrite
       guest globals after its guard trips. Outer VM stacks remain independently
       bounded at 512 KiB. */
    JS_SetMaxStackSize(rt, 256 * 1024);
    JS_SetInterruptHandler(rt, interrupt, NULL);
    JSContext *ctx = JS_NewContextRaw(rt);
    if (!ctx)
        goto free_runtime;
    /* Pure compute intrinsics only. Date reads the host-fixed instant above. No
       promise job queue, shared memory, weak callbacks, module loader, timers or
       OS binding is installed. */
    if (JS_AddIntrinsicBaseObjects(ctx) || JS_AddIntrinsicDate(ctx) ||
        JS_AddIntrinsicEval(ctx) || JS_AddIntrinsicJSON(ctx) ||
        JS_AddIntrinsicRegExp(ctx) || JS_AddIntrinsicMapSet(ctx) ||
        JS_AddIntrinsicProxy(ctx) || JS_AddIntrinsicTypedArrays(ctx))
        goto free_context;
    /* The typed-array intrinsic also installs shared-memory globals. Nothing here
       can share memory or block, so remove them rather than expose dead surface. */
    {
        static const char *const removed[] = { "SharedArrayBuffer", "Atomics" };
        JSValue global = JS_GetGlobalObject(ctx);
        for (size_t i = 0; i < sizeof removed / sizeof removed[0]; i++) {
            JSAtom atom = JS_NewAtom(ctx, removed[i]);
            if (atom == JS_ATOM_NULL || JS_DeleteProperty(ctx, global, atom, 0) != 1) {
                JS_FreeAtom(ctx, atom);
                JS_FreeValue(ctx, global);
                goto free_context;
            }
            JS_FreeAtom(ctx, atom);
        }
        JS_FreeValue(ctx, global);
    }
    JSValue value = JS_Eval(ctx, source, length, "<script>",
        JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
    status = 2;
    if (JS_IsException(value))
        goto free_value;
    /* Deterministic phase boundary: compilation is finished and evaluation has
       not started. Cancellation requested before this point is observed here
       regardless of how much work the program would later do. */
    int boundary = ito_control_poll();
    if (boundary && !failure)
        failure = boundary;
    status = 3;
    if (failure)
        goto free_value;
    value = JS_EvalFunction(ctx, value);
    status = 3;
    if (JS_IsException(value))
        goto free_value;
    status = 9;
    if (!JS_IsString(value))
        goto free_value;
    size_t bytes_length;
    const char *bytes = JS_ToCStringLen(ctx, &bytes_length, value);
    status = 6;
    if (!bytes)
        goto free_value;
    status = 8;
    if (bytes_length <= max_output) {
        output = malloc(bytes_length ? bytes_length : 1);
        if (output) {
            memcpy(output, bytes, bytes_length);
            output_length = (uint32_t)bytes_length;
            status = 0;
        } else {
            status = 6;
        }
    }
    JS_FreeCString(ctx, bytes);
free_value:
    JS_FreeValue(ctx, value);
free_context:
    JS_FreeContext(ctx);
free_runtime:
    JS_FreeRuntime(rt);
    return failure ? failure : status;
}

uint32_t ito_output_pointer(void) { return (uint32_t)(uintptr_t)output; }
uint32_t ito_output_length(void) { return output_length; }
