package castreceiver

import (
	"embed"
	"io/fs"
	"net/http"
	"strings"
)

//go:embed static/*
var staticFS embed.FS

// RegisterRoutes mounts the Custom Google Cast Web Receiver (CAF v3) at /cast/receiver.
func RegisterRoutes(mux *http.ServeMux) {
	handler := Handler()
	mux.Handle("GET /cast/receiver", handler)
	mux.Handle("HEAD /cast/receiver", handler)
	mux.Handle("GET /cast/receiver/", handler)
	mux.Handle("HEAD /cast/receiver/", handler)
}

// Handler returns an http.Handler serving the embedded Cast Web Receiver HTML, CSS, and JS.
func Handler() http.Handler {
	sub, err := fs.Sub(staticFS, "static")
	if err != nil {
		panic("castreceiver: embedded static directory missing: " + err.Error())
	}

	serveAsset := func(w http.ResponseWriter, r *http.Request, name, contentType string) {
		data, readErr := fs.ReadFile(sub, name)
		if readErr != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			_, _ = w.Write(data)
		}
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
			return
		}

		p := strings.TrimPrefix(r.URL.Path, "/cast/receiver")
		switch p {
		case "":
			target := "/cast/receiver/"
			if r.URL.RawQuery != "" {
				target += "?" + r.URL.RawQuery
			}
			http.Redirect(w, r, target, http.StatusFound)
		case "/", "/index.html":
			serveAsset(w, r, "index.html", "text/html; charset=utf-8")
		case "/receiver.css":
			serveAsset(w, r, "receiver.css", "text/css; charset=utf-8")
		case "/receiver.js":
			serveAsset(w, r, "receiver.js", "application/javascript; charset=utf-8")
		default:
			http.NotFound(w, r)
		}
	})
}
