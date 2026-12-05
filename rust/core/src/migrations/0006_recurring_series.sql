-- A cadence becomes a schedulable series: the person's existing cadence plus
-- a start day (the anchor) plus an hour. Occurrences are computed, never
-- stored; the only new data are the series' hour and the days a person chose
-- not to meet.
--
-- `series_time` is a bare wall-clock hour in "HH:MM" text: it is the input a
-- picker hands over and the output a calendar cell reads, and keeping it text
-- means the default (09:00, applied at occurrence-generation time for NULL
-- rows) never needs a backfill.
--
-- The `UPDATE` gives pre-existing cadenced persons a start day: before this
-- migration the due queue rolled off `created_at`, so the creation day is the
-- day the series already meant to start. New persons get their anchor from
-- the form; this is the legacy catch-up, one way.
--
-- `person_skipped_dates` is the skip table: "cancel this 1:1" writes a row,
-- occurrence generation leaves the date out, and no occurrence is ever
-- deleted, because none is ever stored. The FK mirrors the house pattern —
-- deleting the person releases the person's skips with the row.

ALTER TABLE people ADD COLUMN series_time TEXT;

UPDATE people SET cadence_anchor = date(created_at) WHERE cadence != 'none' AND cadence_anchor IS NULL;

CREATE TABLE person_skipped_dates (
    person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    date TEXT NOT NULL,
    PRIMARY KEY (person_id, date)
);
