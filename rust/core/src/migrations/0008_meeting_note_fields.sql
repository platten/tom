-- The meeting's note fields become the classic 1:1 reflection structure:
-- Roses, Thorns, Help Needed, and the pre-existing field renamed to
-- Other Notes. The rename is the whole data migration — existing notes ride
-- untouched into `other_notes_md`, and the three new columns default to
-- empty, so no row is back-filled with anything it never had.
--
-- Order matters: the FTS index is over the renamed columns, so the old
-- triggers and table (which still read `notes_md`) come down first, the
-- index is rebuilt from the content table, and the triggers are recreated
-- over the new column list. The rebuild's data is derivable from `meetings`
-- itself, so the destructive step loses nothing.

ALTER TABLE meetings RENAME COLUMN notes_md TO other_notes_md;
ALTER TABLE meetings ADD COLUMN roses_md TEXT NOT NULL DEFAULT '';
ALTER TABLE meetings ADD COLUMN thorns_md TEXT NOT NULL DEFAULT '';
ALTER TABLE meetings ADD COLUMN help_needed_md TEXT NOT NULL DEFAULT '';

DROP TRIGGER meetings_fts_ai;
DROP TRIGGER meetings_fts_ad;
DROP TRIGGER meetings_fts_au;
DROP TABLE meetings_fts;

CREATE VIRTUAL TABLE meetings_fts USING fts5(
  summary, other_notes_md, roses_md, thorns_md, help_needed_md,
  content='meetings', content_rowid='id',
  tokenize = "unicode61 remove_diacritics 2", prefix = '2 3'
);
INSERT INTO meetings_fts(meetings_fts) VALUES('rebuild');

CREATE TRIGGER meetings_fts_ai AFTER INSERT ON meetings BEGIN
  INSERT INTO meetings_fts(rowid, summary, other_notes_md, roses_md, thorns_md, help_needed_md)
  VALUES (new.id, new.summary, new.other_notes_md, new.roses_md, new.thorns_md, new.help_needed_md);
END;
CREATE TRIGGER meetings_fts_ad AFTER DELETE ON meetings BEGIN
  INSERT INTO meetings_fts(meetings_fts, rowid, summary, other_notes_md, roses_md, thorns_md, help_needed_md)
  VALUES ('delete', old.id, old.summary, old.other_notes_md, old.roses_md, old.thorns_md, old.help_needed_md);
END;
CREATE TRIGGER meetings_fts_au AFTER UPDATE OF summary, other_notes_md, roses_md, thorns_md, help_needed_md ON meetings BEGIN
  INSERT INTO meetings_fts(meetings_fts, rowid, summary, other_notes_md, roses_md, thorns_md, help_needed_md)
  VALUES ('delete', old.id, old.summary, old.other_notes_md, old.roses_md, old.thorns_md, old.help_needed_md);
  INSERT INTO meetings_fts(rowid, summary, other_notes_md, roses_md, thorns_md, help_needed_md)
  VALUES (new.id, new.summary, new.other_notes_md, new.roses_md, new.thorns_md, new.help_needed_md);
END;
