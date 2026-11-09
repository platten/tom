CREATE TABLE people (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  email TEXT,
  team TEXT,
  cadence TEXT NOT NULL DEFAULT 'none' CHECK (cadence IN ('none','weekly','biweekly','monthly')),
  cadence_anchor TEXT,
  color_seed INTEGER NOT NULL DEFAULT 0,
  notes TEXT NOT NULL DEFAULT '',
  is_archived INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE meetings (
  id INTEGER PRIMARY KEY,
  person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
  occurred_at TEXT NOT NULL,
  duration_min INTEGER,
  channel TEXT,
  summary TEXT NOT NULL DEFAULT '',
  notes_md TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX idx_meetings_person ON meetings(person_id, occurred_at DESC);

CREATE TABLE action_items (
  id INTEGER PRIMARY KEY,
  person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
  source_meeting_id INTEGER REFERENCES meetings(id) ON DELETE SET NULL,
  text TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','done','carried')),
  carried_from_id INTEGER REFERENCES action_items(id) ON DELETE SET NULL,
  carry_count INTEGER NOT NULL DEFAULT 0,
  pinned INTEGER NOT NULL DEFAULT 0,
  done_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX idx_items_open ON action_items(status, person_id, pinned DESC, created_at);
CREATE INDEX idx_items_carried_from ON action_items(carried_from_id);

CREATE VIRTUAL TABLE people_fts USING fts5(
  name, notes,
  content='people', content_rowid='id',
  tokenize = "unicode61 remove_diacritics 2", prefix = '2 3'
);
CREATE TRIGGER people_fts_ai AFTER INSERT ON people BEGIN
  INSERT INTO people_fts(rowid, name, notes) VALUES (new.id, new.name, new.notes);
END;
CREATE TRIGGER people_fts_ad AFTER DELETE ON people BEGIN
  INSERT INTO people_fts(people_fts, rowid, name, notes) VALUES ('delete', old.id, old.name, old.notes);
END;
CREATE TRIGGER people_fts_au AFTER UPDATE OF name, notes ON people BEGIN
  INSERT INTO people_fts(people_fts, rowid, name, notes) VALUES ('delete', old.id, old.name, old.notes);
  INSERT INTO people_fts(rowid, name, notes) VALUES (new.id, new.name, new.notes);
END;

CREATE VIRTUAL TABLE meetings_fts USING fts5(
  summary, notes_md,
  content='meetings', content_rowid='id',
  tokenize = "unicode61 remove_diacritics 2", prefix = '2 3'
);
CREATE TRIGGER meetings_fts_ai AFTER INSERT ON meetings BEGIN
  INSERT INTO meetings_fts(rowid, summary, notes_md) VALUES (new.id, new.summary, new.notes_md);
END;
CREATE TRIGGER meetings_fts_ad AFTER DELETE ON meetings BEGIN
  INSERT INTO meetings_fts(meetings_fts, rowid, summary, notes_md) VALUES ('delete', old.id, old.summary, old.notes_md);
END;
CREATE TRIGGER meetings_fts_au AFTER UPDATE OF summary, notes_md ON meetings BEGIN
  INSERT INTO meetings_fts(meetings_fts, rowid, summary, notes_md) VALUES ('delete', old.id, old.summary, old.notes_md);
  INSERT INTO meetings_fts(rowid, summary, notes_md) VALUES (new.id, new.summary, new.notes_md);
END;

CREATE VIRTUAL TABLE action_items_fts USING fts5(
  text,
  content='action_items', content_rowid='id',
  tokenize = "unicode61 remove_diacritics 2", prefix = '2 3'
);
CREATE TRIGGER action_items_fts_ai AFTER INSERT ON action_items BEGIN
  INSERT INTO action_items_fts(rowid, text) VALUES (new.id, new.text);
END;
CREATE TRIGGER action_items_fts_ad AFTER DELETE ON action_items BEGIN
  INSERT INTO action_items_fts(action_items_fts, rowid, text) VALUES ('delete', old.id, old.text);
END;
CREATE TRIGGER action_items_fts_au AFTER UPDATE OF text ON action_items BEGIN
  INSERT INTO action_items_fts(action_items_fts, rowid, text) VALUES ('delete', old.id, old.text);
  INSERT INTO action_items_fts(rowid, text) VALUES (new.id, new.text);
END;

CREATE TABLE calendar_feeds (
  id INTEGER PRIMARY KEY,
  label TEXT NOT NULL,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('url','file')),
  source TEXT NOT NULL,
  etag TEXT,
  last_sync_at TEXT,
  UNIQUE (source_kind, source)
);

CREATE TABLE calendar_events (
  id INTEGER PRIMARY KEY,
  feed_id INTEGER NOT NULL REFERENCES calendar_feeds(id) ON DELETE CASCADE,
  uid TEXT NOT NULL,
  person_id INTEGER REFERENCES people(id) ON DELETE SET NULL,
  summary TEXT NOT NULL,
  attendees TEXT NOT NULL DEFAULT '',
  start_at TEXT NOT NULL,
  end_at TEXT,
  UNIQUE (feed_id, uid)
);
CREATE INDEX idx_events_start ON calendar_events(start_at);
