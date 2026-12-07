-- The item's one free-form note. Blank-allowed by design: NULL is "no note",
-- and the write path normalizes a cleared field back to NULL, so "cleared"
-- and "never had one" are the same state rather than two.
--
-- No backfill: a note is new information a pre-existing item cannot have.

ALTER TABLE action_items ADD COLUMN comment TEXT;
