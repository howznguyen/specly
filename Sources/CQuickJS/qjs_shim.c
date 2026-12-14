#include "qjs_shim.h"
#include "quickjs.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct qjs_box {
    JSRuntime *rt;
    JSContext *ctx;
    int time_limit_ms;
    int timed_out;
    struct timespec deadline;
};

static int interrupt_handler(JSContext *ctx, void *opaque) {
    (void)ctx;
    qjs_box *box = (qjs_box *)opaque;
    if (!box || box->time_limit_ms <= 0) return 0;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if ((now.tv_sec > box->deadline.tv_sec) ||
        (now.tv_sec == box->deadline.tv_sec && now.tv_nsec > box->deadline.tv_nsec)) {
        box->timed_out = 1;
        return 1;
    }
    return 0;
}

qjs_box *qjs_new(size_t mem_limit, int time_limit_ms) {
    qjs_box *box = (qjs_box *)calloc(1, sizeof(qjs_box));
    if (!box) return NULL;
    box->rt = JS_NewRuntime();
    if (!box->rt) {
        free(box);
        return NULL;
    }
    if (mem_limit > 0) JS_SetMemoryLimit(box->rt, mem_limit);
    JS_SetMaxStackSize(box->rt, 1024 * 1024);
    box->time_limit_ms = time_limit_ms;
    box->timed_out = 0;
    JS_SetInterruptHandler(box->rt, interrupt_handler, box);
    // Standard ES intrinsics only: no filesystem, network, or OS access.
    box->ctx = JS_NewContext(box->rt);
    if (!box->ctx) {
        JS_FreeRuntime(box->rt);
        free(box);
        return NULL;
    }
    return box;
}

void qjs_set_time_limit(qjs_box *box, int time_limit_ms) {
    if (!box) return;
    box->time_limit_ms = time_limit_ms;
}

int qjs_timed_out(qjs_box *box) {
    if (!box) return 0;
    return box->timed_out;
}

static char *dup_cstring(JSContext *ctx, JSValueConst v) {
    const char *s = JS_ToCString(ctx, v);
    char *r = strdup(s ? s : "");
    if (s) JS_FreeCString(ctx, s);
    return r;
}

int qjs_eval(qjs_box *box, const char *code, size_t len, const char *filename, char **out) {
    if (!box || !box->ctx || !out) return 1;
    // Swift actors may migrate across cooperative worker threads between sequential evaluations.
    JS_UpdateStackTop(box->rt);
    box->timed_out = 0;
    if (box->time_limit_ms > 0) {
        clock_gettime(CLOCK_MONOTONIC, &box->deadline);
        box->deadline.tv_sec += box->time_limit_ms / 1000;
        box->deadline.tv_nsec += (long)(box->time_limit_ms % 1000) * 1000000L;
        if (box->deadline.tv_nsec >= 1000000000L) {
            box->deadline.tv_sec++;
            box->deadline.tv_nsec -= 1000000000L;
        }
    }
    JSValue v = JS_Eval(box->ctx, code, len, filename, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        JSValue exc = JS_GetException(box->ctx);
        char *msg = dup_cstring(box->ctx, exc);
        JSValue stack = JS_GetPropertyStr(box->ctx, exc, "stack");
        if (!JS_IsUndefined(stack) && !JS_IsNull(stack) && !JS_IsException(stack)) {
            char *st = dup_cstring(box->ctx, stack);
            if (msg && st && st[0] != '\0') {
                size_t total = strlen(msg) + strlen(st) + 2;
                char *both = (char *)malloc(total);
                if (both) {
                    strcpy(both, msg);
                    strcat(both, "\n");
                    strcat(both, st);
                    free(msg);
                    msg = both;
                }
            }
            free(st);
        }
        JS_FreeValue(box->ctx, stack);
        JS_FreeValue(box->ctx, exc);
        *out = msg;
        return 1;
    }
    *out = dup_cstring(box->ctx, v);
    JS_FreeValue(box->ctx, v);
    return 0;
}

size_t qjs_memory_used(qjs_box *box) {
    if (!box || !box->rt) return 0;
    JSMemoryUsage u;
    JS_ComputeMemoryUsage(box->rt, &u);
    return (size_t)u.memory_used_size;
}

void qjs_free_string(char *s) {
    free(s);
}

void qjs_free(qjs_box *box) {
    if (!box) return;
    if (box->ctx) JS_FreeContext(box->ctx);
    if (box->rt) JS_FreeRuntime(box->rt);
    free(box);
}
