-- What the owner sees of a Bot's question (issue #2250, part 3): the asking chat shows a row for the ask, a line of the
-- chat that pi is never given (to_coordinator = 0). row_seq is that line; the question's own line in the work chat is
-- asked_seq. Asks made before this have no row.

-- +goose Up
ALTER TABLE bot_asks ADD COLUMN row_seq INTEGER;

-- +goose Down
ALTER TABLE bot_asks DROP COLUMN row_seq;
