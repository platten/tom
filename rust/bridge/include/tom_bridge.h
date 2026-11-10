/* tom_bridge — the C ABI the Swift app loads with dlopen.
 *
 * Everything crosses as JSON text over four functions. There is no link-time
 * coupling: the app resolves these four symbols at runtime, from inside the
 * bundle (`Contents/Frameworks/libtom_bridge.dylib`) or, when running
 * unbundled, from the workspace's `target/debug/` at the repo root. A
 * `Service` (one SQLite connection)
 * lives behind an opaque `uint64_t` handle; nothing else crosses.
 *
 * All returned strings are heap-allocated UTF-8 ending in a single NUL, and
 * belong to the caller: free every non-NULL string with `tom_free_string`.
 * Every `char**` out-parameter may be NULL (meaning "I do not want the
 * message"), and is set to NULL by the callee only where documented below —
 * on failure paths a message is always written when the pointer is given.
 */
#ifndef TOM_BRIDGE_H
#define TOM_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Return codes: every function reports 0 for success, 1 for failure. */
#define TOM_OK 0
#define TOM_ERR 1

/* Open a database and hand back its handle.
 *
 * `path` NULL opens an in-memory database (tests, previews); otherwise the
 * file at `path` is created and migrated if missing. On success `*out_handle`
 * receives the handle (`*out_message`, if given, is left NULL); on failure
 * `*out_message`, if given, receives a one-sentence reason written for a
 * user to read. `out_handle` may be NULL, in which case a successful open is
 * reported as an error rather than leaking the database.
 *
 * The handle is a pointer-sized integer; close it exactly once with
 * `tom_close`. Using it after closing is undefined, like any dangling
 * pointer. */
int tom_open(const char *path, uint64_t *out_handle, char **out_message);

/* One call. `request_json` is a UTF-8 NUL-terminated JSON object:
 *
 *   {"method":"create_person","params":{"draft":{"name":"Ada", ...}}}
 *
 * Method names and parameter field names are the snake_case Rust names
 * (`create_person`, `person_id`, `ics_text`). `params` is always present —
 * the empty object `{}` when the method takes no parameters. Optional
 * parameters may be null or missing; enums are lowercase strings ("weekly",
 * "open", "url"); dates are "YYYY-MM-DD"; timestamps are ISO-8601 UTC
 * ("2026-11-09T14:30:00Z", with fractional seconds present only when
 * nonzero).
 *
 * `*out_json`, if given, always receives the reply envelope as JSON text —
 * valid JSON on every path, including malformed requests and panics:
 *
 *   success  {"ok":  ...}    (an object, array, string, number, or null)
 *   failure  {"err": "one sentence"}
 *
 * the return code is TOM_OK exactly when the envelope carries "ok". Optional
 * response fields are always present, as null when absent. The caller frees
 * `*out_json` with `tom_free_string`. The call is synchronous: every
 * operation is a local SQLite transaction. The same handle may be called
 * from different threads (the connection is mutex-guarded), one call at a
 * time per thread. */
int tom_call(uint64_t handle, const char *request_json, char **out_json);

/* Free a string returned by tom_open or tom_call. NULL is a no-op. */
void tom_free_string(char *s);

/* Close a handle and drop its database. NULL (0) is a no-op; closing twice
 * is undefined. */
void tom_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif /* TOM_BRIDGE_H */
