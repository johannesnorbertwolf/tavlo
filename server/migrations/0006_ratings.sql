-- 0006 (#281): Elo. One overall rating per account (all variants), whole numbers, start 1500;
-- provisional while rated_matches < 10. Additive only: the previous release ignores it all.
ALTER TABLE accounts ADD COLUMN rating INTEGER NOT NULL DEFAULT 1500;
ALTER TABLE accounts ADD COLUMN rated_matches INTEGER NOT NULL DEFAULT 0;

-- One row per player of a rated match: written once, in the same D1 batch as the two
-- accounts' new ratings (src/rating.ts `applyMatchRating`). `nonce` ties the batch's
-- statements to the attempt that inserted the rows, so a replay never applies twice.
CREATE TABLE match_ratings (
  match_id              TEXT NOT NULL,
  account_id            TEXT NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
  opponent_id           TEXT,
  variant               TEXT NOT NULL,
  score                 REAL NOT NULL,
  rating_before         INTEGER NOT NULL,
  rating_after          INTEGER NOT NULL,
  delta                 INTEGER NOT NULL,
  rated_matches_before  INTEGER NOT NULL,
  nonce                 TEXT NOT NULL,
  created_at            INTEGER NOT NULL,
  PRIMARY KEY (match_id, account_id)
);
CREATE INDEX idx_match_ratings_account ON match_ratings (account_id, created_at);

-- Rated matches per variant (for per-variant ratings later; not shown yet).
CREATE TABLE account_variant_stats (
  account_id     TEXT NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
  variant        TEXT NOT NULL,
  rated_matches  INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (account_id, variant)
);
