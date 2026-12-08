package profilestore_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kl3inIT/hypomnema/deploy/profiles"
	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration"
	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration/profilestore"
	"github.com/kl3inIT/hypomnema/internal/shared/platform"
	"github.com/kl3inIT/hypomnema/internal/shared/sqlite"
	"github.com/kl3inIT/hypomnema/internal/shared/sqlite/sqlitetest"
)

// Scenario (issue #2438): a new deployment's profiles are the files', where its migrations seeded older ones.
func TestAFreshStoreGetsTheDeploymentProfiles(t *testing.T) {
	t.Parallel()

	s := newSeedStore(t)
	ctx := t.Context()

	applied, err := s.SeedDefaults(ctx, profiles.Files)
	require.NoError(t, err)
	assert.ElementsMatch(t, profilestore.Roles, applied)

	for _, role := range profilestore.Roles {
		raw, err := profiles.Files.ReadFile(role + ".yaml")
		require.NoError(t, err)

		want, err := profilestore.DecodeSource(string(raw))
		require.NoError(t, err)

		got, err := s.GetProfile(ctx, role)
		require.NoError(t, err)
		assert.Equal(t, want.Description, got.Description, role)
		assert.Equal(t, want.Instructions, got.Instructions, role)
		assert.NotContains(t, got.VersionID, "pfv_seed", role)
	}
}

// Scenario: a profile an operator applied is never changed, nor one an operator deleted brought back; a second start
// makes no new version.
func TestSeedingKeepsWhatTheOperatorMadeAndIsIdempotent(t *testing.T) {
	t.Parallel()

	s := newSeedStore(t)
	ctx := t.Context()

	own, _, err := s.ApplyProfile(ctx, "", "name: reviewer\ndescription: mine\ninstructions: my rules\n")
	require.NoError(t, err)

	applied, err := s.SeedDefaults(ctx, profiles.Files)
	require.NoError(t, err)
	assert.NotContains(t, applied, "reviewer")

	got, err := s.GetProfile(ctx, "reviewer")
	require.NoError(t, err)
	assert.Equal(t, own.VersionID, got.VersionID)
	assert.Equal(t, "my rules", got.Instructions)

	before, err := s.GetProfile(ctx, "explorer")
	require.NoError(t, err)

	applied, err = s.SeedDefaults(ctx, profiles.Files)
	require.NoError(t, err)
	assert.Empty(t, applied)

	after, err := s.GetProfile(ctx, "explorer")
	require.NoError(t, err)
	assert.Equal(t, before.VersionID, after.VersionID)
}

// A profile that ran is marked deleted and kept (DeleteProfile); an operator who deleted it does not get it back. One
// never used is removed entirely and is then a missing profile like any other.
func TestSeedingDoesNotBringBackADeletedProfile(t *testing.T) {
	t.Parallel()

	db, err := sqlitetest.Open(t.Context(), sqlite.Config{Path: sqlitetest.Migrated(t, orchestration.Migrate)})
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })

	s := profilestore.New(db, &fakeClock{now: time.Date(2026, 12, 8, 9, 0, 0, 0, time.UTC)}, platform.NewID, func() {})
	ctx := t.Context()

	_, err = db.ExecContext(ctx, "UPDATE profiles SET deleted_at = 1 WHERE name = 'explorer'")
	require.NoError(t, err)

	applied, err := s.SeedDefaults(ctx, profiles.Files)
	require.NoError(t, err)
	assert.NotContains(t, applied, "explorer")

	_, err = s.GetProfile(ctx, "explorer")
	require.Error(t, err)
}
