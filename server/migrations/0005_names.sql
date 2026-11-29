-- 0005 (#303): one self-chosen name per player instead of a display name + generated handle.
--
-- A deliberate exception to "compatible with the previous release": production has no
-- accounts yet and staging is a test bed, so the handle columns go (a rollback past this
-- migration would need them re-added). No generated handle survives anywhere.
DROP INDEX IF EXISTS idx_accounts_handle;
ALTER TABLE accounts DROP COLUMN handle;
ALTER TABLE accounts DROP COLUMN handle_key;
ALTER TABLE accounts DROP COLUMN handle_chosen;

-- The name is `display_name` (NFC, trimmed, spaces collapsed); `name_key` is its key that
-- ignores case and accents (src/names.ts `nameKey`), UNIQUE. NULL = not chosen yet: then
-- `display_name` is only a suggestion (the provider's name or "Player 1234"), the account
-- can't play online, can't be found and isn't in anyone's people list. Every existing
-- account starts here: it is asked for its name the next time it opens online play.
ALTER TABLE accounts ADD COLUMN name_key TEXT;
CREATE UNIQUE INDEX idx_accounts_name ON accounts (name_key);
