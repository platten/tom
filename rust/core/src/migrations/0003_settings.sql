-- 0003: what the user chose about *this* installation, which is not the same kind
-- of thing as the rows in every other table.
--
-- A preference lives here rather than in a file beside the database because the
-- database is the only thing TOM keeps; a second store would be a second thing to
-- find, to back up and to explain. `value` is INTEGER because the one preference
-- so far is a number of minutes — a later one that is not will add a column or
-- widen this one, which is what a migration is for.
--
-- Three states, deliberately: no row means "nobody has ever chosen" and reads as
-- the built-in default; a NULL means "chosen: never"; a number means that many.
-- Merging the first two would make switching a schedule off and back on forget
-- what it was, and merging the last two would make "never" indistinguishable from
-- "whatever the default is".
--
-- No CHECK on the range, unlike the `cadence` and `status` columns of
-- `0001_init.sql`: the bounds are
-- checked in `repository::settings`, so that a bad value answers with a sentence
-- rather than `constraint failed`, and so a row written by a build with different
-- bounds still opens here instead of failing the migration of the whole database.
--
-- This table is not in a JSON backup and a restore leaves it alone: how often to
-- ask a server is how *this machine* behaves, not something the user recorded, and
-- a restore that reset it would turn a deliberate "never" back into an hour
-- without mentioning it.
CREATE TABLE settings (
  key TEXT PRIMARY KEY,
  value INTEGER
);
