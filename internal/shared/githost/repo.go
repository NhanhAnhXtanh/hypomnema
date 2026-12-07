package githost

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
)

// CheckRepo reports whether token can read repo on its host of kind (issue #2319):
// on GitHub GET /repos/:owner/:repo (api.github.com or /api/v3 on GitHub Enterprise);
// on GitLab GET /api/v4/projects/:id (with url.PathEscape(repo.Path)).
//
// HTTP 200 returns (true, nil). HTTP 401, 403, 404 and 410 return (false, nil).
// Any other status or transport error returns (false, err). As ReadIdentity and
// ReadRequest, the token goes to the host alone, and no error holds what the host
// answered beyond its status code.
func CheckRepo(ctx context.Context, client *http.Client, kind Kind, repo Repo, token string) (bool, error) {
	if token == "" {
		return false, nil
	}

	var u *url.URL

	switch kind {
	case GitHub:
		if strings.Count(repo.Path, "/") != 1 {
			return false, nil
		}

		u = &url.URL{Scheme: "https", Host: "api.github.com", Path: "/repos/" + repo.Path}
		if repo.Host != GitHubHost {
			u = &url.URL{Scheme: "https", Host: repo.Host, Path: "/api/v3/repos/" + repo.Path}
		}
	case GitLab:
		u = &url.URL{
			Scheme:  "https",
			Host:    repo.Host,
			Path:    "/api/v4/projects/" + repo.Path,
			RawPath: "/api/v4/projects/" + url.PathEscape(repo.Path),
		}
	default:
		return false, fmt.Errorf("unknown kind of host %q", kind)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return false, fmt.Errorf("asking %s for repository %s: %w", repo.Host, repo.Path, err)
	}

	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")

	sameOrigin := *client
	sameOrigin.CheckRedirect = func(next *http.Request, via []*http.Request) error {
		if next.URL.Scheme != "https" || next.URL.Host != via[0].URL.Host || len(via) >= maxRedirects {
			return http.ErrUseLastResponse
		}

		return nil
	}

	resp, err := sameOrigin.Do(req)
	if err != nil {
		return false, fmt.Errorf("asking %s for repository %s: %w", repo.Host, repo.Path, transportError(err))
	}
	defer resp.Body.Close() //nolint:errcheck // a read-only probe; nothing is left to report

	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 1<<16))

	switch resp.StatusCode {
	case http.StatusOK:
		return true, nil
	case http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound, http.StatusGone:
		return false, nil
	default:
		return false, fmt.Errorf("%s answered HTTP %d about repository %s", repo.Host, resp.StatusCode, repo.Path)
	}
}
