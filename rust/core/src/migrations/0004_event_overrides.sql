-- Manual scheduling and time corrections for calendar events.
--
-- The two override columns exist rather than editing `start_at`/`end_at` in
-- place because `upsert_events` rewrites both on every re-sync: a person's
-- local correction to a synced event would be snapped back by the next fetch
-- of the feed that owns it. So the feed's value stays untouched in the base
-- columns and the correction lives beside them; every read takes
-- COALESCE(override, base), and an event nobody has touched reads exactly as
-- before this migration.

ALTER TABLE calendar_events ADD COLUMN start_override_at TEXT;
ALTER TABLE calendar_events ADD COLUMN end_override_at TEXT;
