/* tom_bridge — the C ABI the Swift app loads with dlopen.
 *
 * Everything crosses as JSON text over four functions. There is no link-time
 * coupling: the app resolves these four symbols at runtime, from inside the
 * bundle (`Contents/Frameworks/libtom_bridge.dylib`) or, when running
 * unbundled, from the workspace's `target/debug/` at the repo root. A
 * `Service` (one Nitrite/Fjall document store)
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
 * `path` NULL opens an in-memory store (tests, previews); otherwise `path`
 * names the *directory* holding the store's files, created when missing. No
 * migration ever runs — the document store reads what it finds. The first
 * file-backed open runs the one-time legacy import (marker-guarded; a refusal
 * does not block the open) and writes the default `schema.json` beside the
 * store; an existing schema file is never rewritten. On success
 * `*out_handle` receives the handle (`*out_message`, if given, is left NULL);
 * on failure `*out_message`, if given, receives a one-sentence reason written
 * for a user to read. `out_handle` may be NULL, in which case a successful
 * open is reported as an error rather than leaking the database.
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
 * response fields are always present, as null when absent — the one exception
 * is `get_schema`'s `warning`, which is omitted entirely when there is none.
 * The caller frees
 * `*out_json` with `tom_free_string`. The call is synchronous. Storage is a
 * Nitrite/Fjall document store: single-collection writes are atomic on their
 * own, and the multi-statement paths that need it (a restore, a skip paired
 * with its hand-scheduled event, the legacy import) run inside one explicit
 * transaction — committed on success, rolled back on failure. A series save,
 * by contrast, is a single person-document write — atomic on its own, not an
 * explicit group. A read-modify-write path
 * without such a group is not one transaction. The same handle may be called
 * from different threads (the store is mutex-guarded), one call at a
 * time per thread. */
int tom_call(uint64_t handle, const char *request_json, char **out_json);

/* Free a string returned by tom_open or tom_call. NULL is a no-op. */
void tom_free_string(char *s);

/* Close a handle and drop its database. NULL (0) is a no-op; closing twice
 * is undefined. The caller guarantees no `tom_call` is in flight on the
 * handle when it closes: close drops the store immediately and never waits
 * for a concurrent caller — racing a close against a call is use-after-free,
 * exactly like any dangling pointer. */
void tom_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif /* TOM_BRIDGE_H */
