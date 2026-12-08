package controlplane

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kl3inIT/hypomnema/internal/controlplane/modelgateway"
	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration"
	"github.com/kl3inIT/hypomnema/internal/controlplane/subscription"
	"github.com/kl3inIT/hypomnema/internal/controlplane/vault"
	"github.com/kl3inIT/hypomnema/internal/shared/platform"
	"github.com/kl3inIT/hypomnema/internal/shared/sqlite"
	"github.com/kl3inIT/hypomnema/internal/shared/sqlite/sqlitetest"
)

// readingCodex is a Codex vendor whose limits call answers, for each account's access token, the windows set last.
type readingCodex struct {
	*refusalVendor
	mu       sync.Mutex
	readings map[string][]subscription.Window
}

func (v *readingCodex) Limits(_ context.Context, token subscription.Token) ([]subscription.Window, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.readings[token.AccessToken], nil
}

func (v *readingCodex) set(account string, windows ...subscription.Window) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.readings[account] = windows
}

// codexWaitWorld is a gateway with Codex accounts, each signed in here with its name as its access token, a vendor
// whose limits each test sets, and a backend that answers every request.
type codexWaitWorld struct {
	t *testing.T
	// waits is the gateway's stored model-wide waits, by model, as the scheduler reads them.
	waits   func() map[string]int64
	exec    func(query string, args ...any)
	clock   platform.Clock
	orch    *orchestration.Service
	subs    *subscription.Service
	vendor  *readingCodex
	mux     *http.ServeMux
	key     string
	ids     map[string]string
	mu      sync.Mutex
	bearers []string
}

func newCodexWaitWorld(t *testing.T, names ...string) *codexWaitWorld {
	t.Helper()
	ctx := t.Context()
	db, err := sqlitetest.Open(ctx, sqlite.Config{Path: sqlitetest.Migrated(t, orchestration.Migrate)})
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })

	w := &codexWaitWorld{t: t, clock: platform.SystemClock{}, ids: map[string]string{}}
	w.exec = func(query string, args ...any) {
		_, err := db.ExecContext(ctx, query, args...)
		require.NoError(t, err)
	}
	w.waits = func() map[string]int64 {
		rows, err := db.QueryContext(ctx, "SELECT model, resets_at FROM gateway_model_cooling")
		require.NoError(t, err)
		defer rows.Close() //nolint:errcheck // read only
		out := map[string]int64{}
		for rows.Next() {
			var model string
			var resets int64
			require.NoError(t, rows.Scan(&model, &resets))
			out[model] = resets
		}
		require.NoError(t, rows.Err())
		return out
	}
	logger := slog.New(slog.DiscardHandler)
	var nextID atomic.Int64
	newID := func(prefix string) string { return fmt.Sprintf("%s_%03d", prefix, nextID.Add(1)) }
	w.orch = orchestration.New(db, w.clock, newID)
	keyring, err := vault.ParseKeyring(keygen(t, "test"), "test")
	require.NoError(t, err)
	secrets := vault.New(db, w.clock, newID, keyring, nil)
	for _, name := range names {
		account, err := w.orch.SaveAccountLogin(ctx,
			orchestration.AccountLogin{Runtime: "codex", ExternalID: name, Label: name},
			func(string) string { return vault.Ref(name) })
		require.NoError(t, err)
		_, err = secrets.Create(ctx, vault.NewSecret{
			Name: name, Kind: vault.KindOAuthTokenSet,
			Payload: vault.Payload{vault.KeyAccessToken: name, vault.KeyRefreshToken: "renewal"},
		})
		require.NoError(t, err)
		w.ids[name] = account.ID
	}

	backend := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		w.mu.Lock()
		w.bearers = append(w.bearers, strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "))
		w.mu.Unlock()
		rw.Header().Set("Content-Type", "text/event-stream")
		_, _ = io.WriteString(rw, "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"ok\"}}\n\n")
	}))
	t.Cleanup(backend.Close)

	w.vendor = &readingCodex{refusalVendor: &refusalVendor{runtime: "codex"}, readings: map[string][]subscription.Window{}}
	w.subs = subscription.New(w.orch, secrets, w.clock, logger, w.vendor)
	gateway := modelgateway.New(db, w.clock, newID, gatewayProviders(w.orch),
		func(context.Context, string) (string, error) { return "", nil })
	_, w.key, err = gateway.AddKey(ctx, "test", []string{"*"}, nil)
	require.NoError(t, err)
	w.mux = http.NewServeMux()
	modelgateway.NewServer(gateway, logger, modelgateway.Config{
		Subscriptions: gatewayAccounts{subs: w.subs}, CodexBaseURL: backend.URL,
	}).Register(w.mux)

	return w
}

// ask sends one Codex request and returns its answer and the accounts it was sent under.
func (w *codexWaitWorld) ask() (*httptest.ResponseRecorder, []string) {
	w.t.Helper()
	w.mu.Lock()
	w.bearers = nil
	w.mu.Unlock()
	body := `{"model":"codex-subscription/` + codexRefusalModel + `","input":"hi","stream":true}`
	req := httptest.NewRequestWithContext(w.t.Context(), http.MethodPost, "/v1/responses", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+w.key)
	rec := httptest.NewRecorder()
	w.mux.ServeHTTP(rec, req)
	w.mu.Lock()
	defer w.mu.Unlock()
	return rec, append([]string(nil), w.bearers...)
}

func (w *codexWaitWorld) read(name string) {
	w.t.Helper()
	_, err := w.subs.Limits(w.t.Context(), w.ids[name], true)
	require.NoError(w.t, err)
}

func week(used float64, resets time.Time) subscription.Window {
	return subscription.Window{Name: subscription.WindowWeek, UsedPercent: used, ResetsAt: resets}
}

func fiveHours(used float64, resets time.Time) subscription.Window {
	return subscription.Window{Name: subscription.WindowFiveHours, UsedPercent: used, ResetsAt: resets}
}

// Scenario (issue #2401, row 1, seen on zm on 2026-12-08): every Codex account is blocked, one resting on a usage
// limit until two days from now and another whose weekly window reads 100 %, so the gateway writes that the model is
// free again at the earlier reset. Then the second account's weekly quota comes back early: its next reading shows
// every window below 100 %. The model-wide wait ends with that reading, and the next request is served by it.
func TestAModelWideWaitEndsWhenAnAccountReadsUsableAgain(t *testing.T) {
	t.Parallel()

	w := newCodexWaitWorld(t, "chatgpt", "huutug7")
	ctx := t.Context()
	limited := w.clock.Now().Add(50 * time.Hour).Truncate(time.Millisecond)
	require.NoError(t, w.orch.CoolAccount(ctx, "codex", w.ids["chatgpt"], limited, "usage_limit",
		"The weekly usage window is used up."))
	w.vendor.set("huutug7", fiveHours(0, w.clock.Now().Add(5*time.Hour)), week(100, w.clock.Now().Add(100*time.Hour)))
	w.read("huutug7")

	rec, bearers := w.ask()
	require.Equal(t, http.StatusTooManyRequests, rec.Code, rec.Body.String())
	assert.Empty(t, bearers)
	model := "codex-subscription/" + codexRefusalModel
	require.Equal(t, map[string]int64{model: limited.UnixMilli()}, w.waits(), "the earliest reset of every account")

	w.vendor.set("huutug7", fiveHours(0, w.clock.Now().Add(5*time.Hour)), week(0, w.clock.Now().Add(170*time.Hour)))
	w.read("huutug7")
	assert.Empty(t, w.waits(), "an account serving the model is usable again")

	rec, bearers = w.ask()
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	assert.Equal(t, []string{"huutug7"}, bearers)
}

// Scenario (issue #2401, row 1): a request on a model that the gateway had written as resting on every account is
// answered: an account serves it, so the wait written before the request ends with its answer.
func TestAModelWideWaitEndsWhenARequestOnTheModelSucceeds(t *testing.T) {
	t.Parallel()

	w := newCodexWaitWorld(t, "serving")
	model := "codex-subscription/" + codexRefusalModel
	before := w.clock.Now().Add(-time.Minute).UnixMilli()
	w.exec(`INSERT INTO gateway_model_cooling (route, model, observed_at, resets_at)
		VALUES ('/v1/responses', ?, ?, ?), ('/v1/chat/completions', ?, ?, ?)`,
		model, before, w.clock.Now().Add(48*time.Hour).UnixMilli(),
		model, before, w.clock.Now().Add(48*time.Hour).UnixMilli())

	rec, bearers := w.ask()
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	assert.Equal(t, []string{"serving"}, bearers)
	assert.Empty(t, w.waits(), "the model answered: no account-wide wait stands for it on any route")
}

// Scenario (issue #2401, row 4): a reading shows a Codex account's weekly window used up until its reset. The rest is
// the store's, not only the page's: the scheduler's view of the accounts and `accounts list`, which read the store, show
// it until that reset, with the window it comes from. Its quota back, the rest ends there too.
func TestARestReadFromTheLimitsIsTheStoresRest(t *testing.T) {
	t.Parallel()

	w := newCodexWaitWorld(t, "weekly")
	ctx := t.Context()
	resets := w.clock.Now().Add(100 * time.Hour).Truncate(time.Second)
	w.vendor.set("weekly", fiveHours(10, w.clock.Now().Add(5*time.Hour)), week(100, resets))
	w.read("weekly")

	rest, cooling, err := w.orch.AccountCooldown(ctx, "codex", w.ids["weekly"])
	require.NoError(t, err)
	require.True(t, cooling, "the scheduler and the CLI read the rest from the store")
	assert.Equal(t, resets.UnixMilli(), rest.Until.UnixMilli())
	assert.Equal(t, "usage_limit", rest.Code)
	assert.Equal(t, "The weekly usage window is used up.", rest.Reason, "which window it comes from")

	listed, err := w.orch.ListAccounts(ctx)
	require.NoError(t, err)
	require.Len(t, listed, 1)
	require.NotNil(t, listed[0].CoolingUntil)
	assert.Equal(t, resets.UnixMilli(), listed[0].CoolingUntil.UnixMilli())

	page, err := w.subs.Get(ctx, w.ids["weekly"])
	require.NoError(t, err)
	require.NotNil(t, page.CoolingUntil)
	assert.Equal(t, listed[0].CoolingUntil.UnixMilli(), page.CoolingUntil.UnixMilli(),
		"the page and the store say the same rest")
	assert.Equal(t, rest.Reason, page.CoolingReason)

	w.vendor.set("weekly", fiveHours(10, w.clock.Now().Add(5*time.Hour)), week(0, w.clock.Now().Add(170*time.Hour)))
	w.read("weekly")
	_, cooling, err = w.orch.AccountCooldown(ctx, "codex", w.ids["weekly"])
	require.NoError(t, err)
	assert.False(t, cooling, "the quota is back")
}
