-- 0007 (#282): a rated match played with the weighted-dice slider. `dice_shift` = the dice's
-- average per-game log-odds shift in this player's favour (negative = against them; 0 / NULL =
-- fair dice), the value the expectation was adjusted by. Kept so the slider calibration can be
-- re-fitted from real results later. Additive only.
ALTER TABLE match_ratings ADD COLUMN dice_shift REAL;
