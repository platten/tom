-- A manual person assignment that outlives the next fetch.
--
-- `upsert_events` recomputes `person_id` from the attendee match on every
-- re-sync, so an assignment written into that column is snapped back by the
-- next fetch of the feed that owns the event — the same trap 0004 escaped for
-- times. The assignment therefore lives beside the base column: every read
-- takes COALESCE(person_override_id, person_id), a re-sync rewrites only its
-- own matched value, and an event nobody has assigned reads exactly as before
-- this migration. The FK mirrors the base column's: deleting the person
-- releases the assignment with the row.

ALTER TABLE calendar_events ADD COLUMN person_override_id INTEGER REFERENCES people(id) ON DELETE SET NULL;
