package orchestration

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration/profilestore"
)

// banWords are agy's words for an account Google disabled, as the node reports them (issue #2401, 2026-12-08).
const banWords = "agy: agy account disabled or policy violation: This service has been disabled in this account " +
	"for violation of Terms of Service."

// newAgyOpusWorld is newAgyChainWorld whose narrow chain goes agy, then Opus, then Sonnet, so that a test sees which
// entry after agy a Task takes. Its agy node runs Claude Code too, as a node that runs agy for reviews does, so a Task
// can hand off in its worktree.
func newAgyOpusWorld(t *testing.T, accounts int) (*world, []Account) {
	t.Helper()

	w, out, _ := newAgyChainWorld(t, accounts)
	w.addNode("node_agy", 12, "agy", "claude")
	narrow := "  narrow:\n" +
		"    - {runtime: codex, provider: codex-subscription, model: gpt-6.2-sol}\n" +
		"    - {runtime: claude, provider: claude-subscription, model: claude-opus-5-5}\n"
	require.NoError(t, w.s.Profiles().ApplyRoleRouting(t.Context(), strings.Replace(profilestore.DefaultRoleRouting,
		narrow, "  narrow:\n"+
			"    - {runtime: agy, provider: ag, model: gemini-4-neon-high}\n"+
			"    - {runtime: claude, provider: claude-subscription, model: claude-opus-5-5}\n"+
			"    - {runtime: claude, provider: claude-subscription, model: claude-sonnet-5-5}\n", 1)))

	return w, out
}

// banned ends a Dispatch as agy ends one whose account Google disabled: rate_limited, cooling code auth, no reset.
func banned(t *testing.T, w *world, dispatchID string) {
	t.Helper()
	require.NoError(t, w.finish(w.begin(dispatchID), Outcome{
		Class:  FailureRateLimited,
		Result: Result{Summary: banWords, CoolingCode: CoolingAuth},
	}))
}

func (w *world) account(id string) Account {
	w.t.Helper()
	listed, err := w.s.ListAccounts(w.t.Context())
	require.NoError(w.t, err)
	for _, a := range listed {
		if a.ID == id {
			return a
		}
	}
	w.t.Fatalf("no account %s", id)
	return Account{}
}

// Scenario (issue #2401, row 3, seen on zm on 2026-12-08): a review's first Dispatch fails at once because Google
// banned its Antigravity account. That one account is turned off with agy's words, as the Models page shows a refused
// account, and the Task's next Dispatch runs at once under the other Antigravity account, on the same entry: it
// neither waits for the banned account nor goes down its chain.
func TestABannedAccountIsTurnedOffAndTheTaskMovesToTheNextAccount(t *testing.T) {
	t.Parallel()

	w, accounts := newAgyOpusWorld(t, 2)
	task := w.tasks(NewTask{Ref: "review", Kind: "narrow", Spec: "work"})[0]

	created := w.schedule().Created
	require.Len(t, created, 1)
	require.Equal(t, accounts[0].ID, w.conversation(w.dispatchOf(created[0]).ConversationID).AccountRef)
	banned(t, w, created[0])

	off := w.account(accounts[0].ID)
	assert.Equal(t, AccountDisabled, off.Status)
	assert.Equal(t, OffAccountRefused, off.OffCode)
	assert.Contains(t, off.OffReason, "violation of Terms of Service", "the vendor's words")
	assert.Equal(t, AccountActive, w.account(accounts[1].ID).Status, "only that one account")

	next := w.schedule()
	require.Len(t, next.Created, 1, "wait: %s", w.task(task.ID).WaitingReason)
	d := w.dispatchOf(next.Created[0])
	assert.Equal(t, task.ID, d.TaskID)
	assert.Equal(t, "gemini-4-neon-high", d.Model, "the same entry, agy")
	assert.Equal(t, accounts[1].ID, w.conversation(d.ConversationID).AccountRef, "the next account")
	assert.Empty(t, next.Escalations, "no fallback: the Task stayed on its entry")
}

// Scenario (issue #2401, row 3): every Antigravity account is out, one at its quota and the other banned. The banned
// Task goes at once to the next entry of its chain, Opus, and not past it.
func TestABannedAccountWithNoOtherFreeMovesToTheNextEntry(t *testing.T) {
	t.Parallel()

	w, accounts := newAgyOpusWorld(t, 2)
	quota := w.tasks(NewTask{Ref: "quota", Runtime: "agy", Model: "ag/gemini-4-neon-high", Spec: "q"})[0]
	created := w.schedule().Created
	require.Len(t, created, 1)
	require.Equal(t, quota.ID, w.dispatchOf(created[0]).TaskID)
	resets := t0.Add(3 * time.Hour)
	require.NoError(t, w.finish(w.begin(created[0]), Outcome{
		Class: FailureRateLimited, ResetsAt: &resets,
		Result: Result{Summary: "agy: quota exhausted", CoolingCode: CoolingUsageLimit},
	}))

	task := w.tasks(NewTask{Ref: "review", Kind: "narrow", Spec: "work"})[0]
	created = w.schedule().Created
	require.Len(t, created, 1)
	require.Equal(t, accounts[1].ID, w.conversation(w.dispatchOf(created[0]).ConversationID).AccountRef)
	banned(t, w, created[0])

	next := w.schedule().Created
	require.Len(t, next, 1, "wait: %s", w.task(task.ID).WaitingReason)
	d := w.dispatchOf(next[0])
	assert.Equal(t, task.ID, d.TaskID)
	assert.Equal(t, "claude-subscription/claude-opus-5-5", d.Model, "the next entry, never past it")
}

// Scenario (issue #2401, row 3): a ban is not a rate limit. Two bans in a row on the agy entry leave the third
// Antigravity account to the Task, not the next entry, and a Task pinned to agy is not held for a day: it goes on
// under the next account at once. The rest the ban leaves keeps the vendor's words, not "rate_limited".
func TestABanIsNotARateLimit(t *testing.T) {
	t.Parallel()

	t.Run("two bans in a row", func(t *testing.T) {
		t.Parallel()

		w, accounts := newAgyOpusWorld(t, 3)
		task := w.tasks(NewTask{Ref: "review", Kind: "narrow", Spec: "work"})[0]
		for i := range 2 {
			created := w.schedule().Created
			require.Len(t, created, 1, "wait: %s", w.task(task.ID).WaitingReason)
			require.Equal(t, accounts[i].ID, w.conversation(w.dispatchOf(created[0]).ConversationID).AccountRef)
			banned(t, w, created[0])
			assert.Nil(t, w.task(task.ID).NotBefore, "no rate-limit hold")
		}

		next := w.schedule().Created
		require.Len(t, next, 1, "wait: %s", w.task(task.ID).WaitingReason)
		d := w.dispatchOf(next[0])
		assert.Equal(t, "gemini-4-neon-high", d.Model, "the third account, on the same entry")
		assert.Equal(t, accounts[2].ID, w.conversation(d.ConversationID).AccountRef)
	})

	t.Run("pinned to agy", func(t *testing.T) {
		t.Parallel()

		w, accounts := newAgyOpusWorld(t, 2)
		task := w.tasks(NewTask{Ref: "pinned", Runtime: "agy", Model: "ag/gemini-4-neon-high", Spec: "p"})[0]
		created := w.schedule().Created
		require.Len(t, created, 1)
		banned(t, w, created[0])
		assert.Nil(t, w.task(task.ID).NotBefore, "a ban is no rate-limit hold")

		cooldown, cooling, err := w.s.AccountCooldown(t.Context(), "antigravity", accounts[0].ID)
		require.NoError(t, err)
		require.True(t, cooling)
		assert.Equal(t, CoolingAuth, cooldown.Code)
		assert.Contains(t, cooldown.Reason, "violation of Terms of Service", "the vendor's words, not rate_limited")

		next := w.schedule().Created
		require.Len(t, next, 1, "wait: %s", w.task(task.ID).WaitingReason)
		assert.Equal(t, accounts[1].ID, w.conversation(w.dispatchOf(next[0]).ConversationID).AccountRef)
	})
}
