package profilestore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"strings"

	"github.com/kl3inIT/hypomnema/internal/controlplane/orchestration/internal/store"
)

// seedVersionPrefix starts the id of every version a migration seeds; one that is still a profile's current version
// is a version no operator applied.
const seedVersionPrefix = "pfv_seed"

// SeedDefaults applies, at start, each *.yaml of files whose profile is missing, as ApplyProfile does (issue
// #2438). Missing is no profile of the name, or one still on a migration's seed version, which migrations 00102,
// 00111 and 00115 also treat as not the owner's. A profile on any other version is left as it is, and one the
// operator deleted is not brought back. It returns the names it applied; a file that fails is returned in the
// error after the others were tried. Learned from Keycloak's --import-realm, which skips what exists
// (docs/guides/server/importExport.adoc:154), and Gitea's layers, where the custom one wins over the embedded
// (modules/options/base.go:15-16).
func (s *Store) SeedDefaults(ctx context.Context, files fs.FS) ([]string, error) {
	names, err := fs.Glob(files, "*.yaml")
	if err != nil {
		return nil, fmt.Errorf("listing the default profiles: %w", err)
	}

	var (
		applied []string
		failed  []error
	)

	for _, file := range names {
		name := strings.TrimSuffix(file, ".yaml")

		source, err := fs.ReadFile(files, file)
		if err != nil {
			failed = append(failed, fmt.Errorf("reading %s: %w", file, err))

			continue
		}

		var did bool

		if err := s.write(ctx, func(q *store.Queries, now int64) error {
			missing, err := missingProfile(ctx, q, name)
			if err != nil || !missing {
				return err
			}

			d, err := ParseProfile(name, string(source))
			if err != nil {
				return err
			}

			_, did, _, err = s.ApplyTx(ctx, q, now, d)

			return err
		}); err != nil {
			failed = append(failed, fmt.Errorf("default profile %s: %w", name, err))

			continue
		}

		if did {
			applied = append(applied, name)
		}
	}

	return applied, errors.Join(failed...)
}

// missingProfile reports whether a profile is to be made from its default: there is none, or its current version is
// a migration's seed and it is not deleted.
func missingProfile(ctx context.Context, q *store.Queries, name string) (bool, error) {
	row, err := q.GetProfileEvenDeleted(ctx, name)

	switch {
	case errors.Is(err, sql.ErrNoRows):
		return true, nil
	case err != nil:
		return false, fmt.Errorf("reading profile %s: %w", name, err)
	}

	return !row.DeletedAt.Valid && strings.HasPrefix(row.CurrentVersionID, seedVersionPrefix), nil
}
