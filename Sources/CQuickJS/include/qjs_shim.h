#pragma once
#include <stddef.h>
#include <stdint.h>

/// Small, Swift-friendly facade over QuickJS-NG (JSValue is awkward to use from Swift directly).
typedef struct qjs_box qjs_box;

/// Creates an isolated QuickJS-NG runtime and context with standard ES intrinsics only
/// (no filesystem, network, or OS bindings).
/// `mem_limit` in bytes (0 = unlimited), `time_limit_ms` per `qjs_eval` call (0 = unlimited).
qjs_box *qjs_new(size_t mem_limit, int time_limit_ms);

/// Updates the per-eval CPU time limit in milliseconds (0 = unlimited).
void qjs_set_time_limit(qjs_box *box, int time_limit_ms);

/// Evaluates `code` as a global script. Returns 0 on success, 1 on exception.
/// `*out` receives a malloc'd UTF-8 string: the result converted to string, or "Name: message\nstack".
int qjs_eval(qjs_box *box, const char *code, size_t len, const char *filename, char **out);

/// Returns 1 if the most recent `qjs_eval` was aborted by the CPU time limit interrupt handler.
int qjs_timed_out(qjs_box *box);

/// Frees a string returned by `qjs_eval`.
void qjs_free_string(char *s);

/// Frees a `qjs_box` runtime and context.
void qjs_free(qjs_box *box);

/// Memory currently used by the runtime, in bytes.
size_t qjs_memory_used(qjs_box *box);
