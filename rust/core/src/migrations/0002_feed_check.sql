-- 0002: when a feed was last *asked*, which is not the same question as when it
-- last *changed*.
--
-- Automatic refresh needs a stamp per attempt and last_sync_at cannot serve it:
-- that column is written by an import, so a feed whose server answers 304 for a
-- month (or answers 500) would look untouched since the day it was added and be
-- fetched again on every pass. last_checked_at belongs to the fetch side, and
-- success, "not modified" and failure all stamp it — which is exactly what keeps
-- a broken URL from being knocked on once a tick instead of once an interval.
ALTER TABLE calendar_feeds ADD COLUMN last_checked_at TEXT;

-- A feed added before this migration did have its content read at last_sync_at,
-- so counting that as the last check spares an existing database a fetch of
-- every feed the first time a refresh-aware build opens it. Restored feeds are
-- not covered by this: `calendar::restore_feed` leaves the column NULL on
-- purpose, so a restored database asks its sources again soon rather than
-- trusting the exporting machine's bookkeeping.
UPDATE calendar_feeds SET last_checked_at = last_sync_at WHERE last_checked_at IS NULL;
