package inboxstore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"

	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration/internal/store"
	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration/storeerr"
)

// DeliveryNotice is what the owner is told in the Inbox when a Routine run's delivery outside Hypomnema failed or
// ended unknown (issue #1890, Z3): once per RunID, whatever how often it is called.
type DeliveryNotice struct {
	// RunID identifies the Routine run: a second notice for the same run returns the first item unchanged, even after
	// it closed.
	RunID string
	// ChatID is the chat the Routine was made in, when it has one: the item links to it (FromChat). Empty falls back
	// to FromRoutine with RunID.
	ChatID string
	Title  string
	Notes  string
}

// routineDeliveryHash marks the key as a Routine delivery notice's, never a create's request hash (requestHash's
// sha256).
const routineDeliveryHash = "routine-delivery"

// TellRoutineDelivery adds, as the system, one open owner Inbox item for a Routine run whose external delivery failed
// or ended unknown (issue #1890, Z3), or returns the existing item unchanged (added false) when one already exists for
// that run.
func (s *Store) TellRoutineDelivery(ctx context.Context, n DeliveryNotice) (t Todo, added bool, err error) {
	switch {
	case n.RunID == "" || len(n.RunID) > MaxID:
		return Todo{}, false, fmt.Errorf("%w: a delivery notice has a run id of 1 to %d characters",
			storeerr.ErrInvalid, MaxID)
	case len(n.ChatID) > MaxID:
		return Todo{}, false, fmt.Errorf("%w: a delivery notice's chat id is at most %d characters",
			storeerr.ErrInvalid, MaxID)
	case strings.TrimSpace(n.Title) == "":
		return Todo{}, false, fmt.Errorf("%w: a delivery notice has a title", storeerr.ErrInvalid)
	}

	system := Actor{Kind: System, ID: "routines"}
	key := "hypomnema:routine-delivery:" + n.RunID

	sourceKind, sourceID := FromRoutine, n.RunID
	if n.ChatID != "" {
		sourceKind, sourceID = FromChat, n.ChatID
	}

	ref, err := optionalJSON(&Link{Kind: LinkRun, Ref: n.RunID})
	if err != nil {
		return Todo{}, false, err
	}

	err = s.write(ctx, func(q *store.Queries, now int64) error {
		row, err := q.GetTodoByIdempotencyKey(ctx, nullString(key))

		switch {
		case err == nil && row.IdempotencyHash.String != routineDeliveryHash:
			return fmt.Errorf("%w: the key of a delivery notice is another to-do's", storeerr.ErrConflict)
		case err == nil:
			t, err = s.get(ctx, q, row.ID)

			return err
		case !errors.Is(err, sql.ErrNoRows):
			return fmt.Errorf("reading the delivery notice of %s: %w", n.RunID, err)
		}

		id := s.newID("tdo")
		if err := q.InsertTodo(ctx, store.InsertTodoParams{
			ID: id, Title: truncate(strings.TrimSpace(n.Title), MaxTitle), DueKind: DueNone, AssigneeKind: Me,
			State: Open, Notes: truncate(strings.TrimSpace(n.Notes), MaxNotes),
			SourceKind: sourceKind, SourceID: sourceID, SourceRef: ref,
			CreatedByKind: system.Kind, CreatedBy: system.ID,
			IdempotencyKey: nullString(key), IdempotencyHash: nullString(routineDeliveryHash), Now: now,
		}); err != nil {
			return fmt.Errorf("adding the delivery notice of %s: %w", n.RunID, err)
		}

		made, err := q.GetTodo(ctx, id)
		if err != nil {
			return fmt.Errorf("reading the to-do added: %w", err)
		}

		if err := addEvent(ctx, q, id, now, 1, system, EventCreated, map[string]any{}, fields(made)); err != nil {
			return err
		}

		if err := queuePush(ctx, q, now, system, id); err != nil {
			return err
		}

		added = true
		t, err = s.get(ctx, q, id)

		return err
	})
	if err != nil {
		return Todo{}, false, err
	}

	if added {
		s.emitCreated(ctx, t)
	}

	return t, added, nil
}
