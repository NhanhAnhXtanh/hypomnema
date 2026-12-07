package githost

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestCheckRepo(t *testing.T) {
	t.Parallel()

	ctx := context.Background()

	t.Run("gitlab project access token reads project A and gets 404 on project B", func(t *testing.T) {
		t.Parallel()

		client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			assert.Equal(t, "Bearer glpat-proj-a", r.Header.Get("Authorization"))
			assert.Equal(t, "git.company.example", r.URL.Host)

			switch r.URL.EscapedPath() {
			case "/api/v4/projects/team%2Fsub%2Fproject-a":
				return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
			case "/api/v4/projects/team%2Fsub%2Fproject-b":
				return &http.Response{StatusCode: http.StatusNotFound, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
			default:
				return &http.Response{StatusCode: http.StatusInternalServerError, Body: io.NopCloser(strings.NewReader(``))}, nil
			}
		})}

		ok, err := CheckRepo(ctx, client, GitLab,
			Repo{Host: "git.company.example", Path: "team/sub/project-a"}, "glpat-proj-a")
		require.NoError(t, err)
		assert.True(t, ok)

		ok, err = CheckRepo(ctx, client, GitLab,
			Repo{Host: "git.company.example", Path: "team/sub/project-b"}, "glpat-proj-a")
		require.NoError(t, err)
		assert.False(t, ok)

		ok, err = CheckRepo(ctx, client, GitLab,
			Repo{Host: "git.company.example", Path: "team/sub/boom"}, "glpat-proj-a")
		require.Error(t, err)
		assert.False(t, ok)
		assert.NotContains(t, err.Error(), "glpat-proj-a")
	})

	t.Run("github.com and enterprise", func(t *testing.T) {
		t.Parallel()

		var seen []string

		client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			seen = append(seen, r.URL.String())

			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
		})}

		ok, err := CheckRepo(ctx, client, GitHub, Repo{Host: GitHubHost, Path: "kl3inIT/hypomnema"}, "ghp-tok")
		require.NoError(t, err)
		assert.True(t, ok)

		ok, err = CheckRepo(ctx, client, GitHub, Repo{Host: "ghe.company.example", Path: "org/app"}, "ghp-tok")
		require.NoError(t, err)
		assert.True(t, ok)

		assert.Equal(t, []string{
			"https://api.github.com/repos/kl3inIT/hypomnema",
			"https://ghe.company.example/api/v3/repos/org/app",
		}, seen)
	})
}

func TestCheckRepoRefusesMetadataOnlyGitLabGuestToken(t *testing.T) {
	t.Parallel()

	ctx := context.Background()

	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.EscapedPath() {
		case "/api/v4/projects/team%2Fprivate-app":
			// A Guest member on a private GitLab project can read project metadata.
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{}`))}, nil
		case "/team/private-app.git/info/refs":
			// Git Smart HTTP clone/fetch is refused with 403 for Guest on a private project.
			return &http.Response{StatusCode: http.StatusForbidden, Body: io.NopCloser(strings.NewReader(``))}, nil
		default:
			return &http.Response{StatusCode: http.StatusNotFound, Body: io.NopCloser(strings.NewReader(``))}, nil
		}
	})}

	ok, err := CheckRepo(ctx, client, GitLab,
		Repo{Host: "git.company.example", Path: "team/private-app"}, "glpat-guest")
	require.NoError(t, err)
	assert.False(t, ok, "a token that cannot git-upload-pack must not be treated as able to read the repo")
}
