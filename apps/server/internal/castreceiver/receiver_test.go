package castreceiver_test

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/castreceiver"
)

func TestCastReceiverRoutesAndHeaders(t *testing.T) {
	mux := http.NewServeMux()
	castreceiver.RegisterRoutes(mux)

	// Bare /cast/receiver redirects to /cast/receiver/ so relative asset URLs resolve.
	for _, tc := range []struct {
		path string
		want string
	}{
		{"/cast/receiver", "/cast/receiver/"},
		{"/cast/receiver?book_id=b1&token=t1", "/cast/receiver/?book_id=b1&token=t1"},
	} {
		for _, method := range []string{http.MethodGet, http.MethodHead} {
			req := httptest.NewRequest(method, tc.path, nil)
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, req)
			if rec.Code != http.StatusFound {
				t.Fatalf("%s %s expected 302 redirect, got %d", method, tc.path, rec.Code)
			}
			if got := rec.Header().Get("Location"); got != tc.want {
				t.Fatalf("%s %s Location = %q, want %q", method, tc.path, got, tc.want)
			}
		}
	}

	cases := []struct {
		path        string
		contentType string
	}{
		{"/cast/receiver/", "text/html; charset=utf-8"},
		{"/cast/receiver/receiver.css", "text/css; charset=utf-8"},
		{"/cast/receiver/receiver.js", "application/javascript; charset=utf-8"},
	}

	for _, tc := range cases {
		for _, method := range []string{http.MethodGet, http.MethodHead} {
			req := httptest.NewRequest(method, tc.path, nil)
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, req)

			if rec.Code != http.StatusOK {
				t.Fatalf("%s %s expected 200, got %d", method, tc.path, rec.Code)
			}
			if got := rec.Header().Get("Content-Type"); got != tc.contentType {
				t.Fatalf("%s %s Content-Type = %q, want %q", method, tc.path, got, tc.contentType)
			}
			if got := rec.Header().Get("Cache-Control"); got != "no-cache, no-store, must-revalidate" {
				t.Fatalf("%s %s Cache-Control = %q", method, tc.path, got)
			}
			if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "*" {
				t.Fatalf("%s %s Access-Control-Allow-Origin = %q", method, tc.path, got)
			}
			body, _ := io.ReadAll(rec.Body)
			if method == http.MethodGet && len(body) == 0 {
				t.Fatalf("%s %s expected non-empty body", method, tc.path)
			}
			if method == http.MethodHead && len(body) != 0 {
				t.Fatalf("%s %s expected empty body, got %d bytes", method, tc.path, len(body))
			}
			if tc.path == "/cast/receiver/" && method == http.MethodGet {
				html := string(body)
				if !strings.Contains(html, `"./receiver.css"`) || !strings.Contains(html, `"./receiver.js"`) {
					t.Fatalf("expected relative receiver asset URLs in index.html")
				}
				if strings.Contains(html, "/cast/receiver/receiver.") {
					t.Fatalf("unexpected root-relative /cast/receiver/receiver.* URL in index.html")
				}
			}
		}
	}

	// Unknown asset returns 404.
	req := httptest.NewRequest(http.MethodGet, "/cast/receiver/unknown.js", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for unknown asset, got %d", rec.Code)
	}

	// POST returns 405.
	req = httptest.NewRequest(http.MethodPost, "/cast/receiver", nil)
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("expected 405 for POST /cast/receiver, got %d", rec.Code)
	}
}
