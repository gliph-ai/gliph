package main

// Error reporting through any Sentry-protocol collector (gliph.sh: Pushleft's
// Errors page). Off unless SENTRY_DSN is set, so a self-host and the tests send
// nothing anywhere. The server never holds message plaintext, so an event can
// carry nothing a client encrypted; request bodies are not attached.

import (
	"encoding/json"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"github.com/getsentry/sentry-go"
	sentryhttp "github.com/getsentry/sentry-go/http"
)

// errorReporting starts the SDK and wraps h, or returns h unchanged without a DSN.
func errorReporting(h http.Handler) http.Handler {
	dsn := os.Getenv("SENTRY_DSN")
	if dsn == "" {
		return h
	}
	env := os.Getenv("SENTRY_ENVIRONMENT")
	if env == "" {
		env = "production"
	}
	if err := sentry.Init(sentry.ClientOptions{
		Dsn:              dsn,
		Release:          "gliph@" + version,
		Environment:      env,
		EnableTracing:    true,
		TracesSampleRate: 0.1,
		BeforeSend: func(e *sentry.Event, _ *sentry.EventHint) *sentry.Event {
			return scrubEvent(e)
		},
		BeforeSendTransaction: func(e *sentry.Event, _ *sentry.EventHint) *sentry.Event {
			return scrubEvent(e)
		},
	}); err != nil {
		log.Printf("sentry: %v", err)
		return h
	}
	log.Printf("sentry: reporting errors (%s)", env)
	wrapped := sentryhttp.New(sentryhttp.Options{Repanic: true}).Handle(h)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// A socket is one request for hours: as a trace it is noise. Panics in
		// it still reach net/http's own recover and the log.
		if r.URL.Path == "/ws" || r.URL.Path == "/plugin" || r.URL.Path == "/api/game/socket" {
			h.ServeHTTP(w, r)
			return
		}
		wrapped.ServeHTTP(w, r)
	})
}

// scrubEvent keeps tokens out of reports: invite codes ride in query strings,
// and invite, hook and file tokens in paths. Query, cookies and headers are
// dropped; every long path segment becomes ":id".
func scrubEvent(e *sentry.Event) *sentry.Event {
	if e.Request != nil {
		e.Request.QueryString, e.Request.Cookies, e.Request.Headers, e.Request.Data = "", "", nil, ""
		if u, err := url.Parse(e.Request.URL); err == nil {
			e.Request.URL = u.Scheme + "://" + u.Host + scrubPath(u.Path)
		}
	}
	e.Transaction = scrubPath(e.Transaction)
	for _, sp := range e.Spans {
		sp.Name, sp.Description = scrubPath(sp.Name), scrubPath(sp.Description)
	}
	return e
}

// ponytail: length, not a route table; 16+ characters covers every token and id
// gliph hands out. A route with a short secret segment would need a pattern here.
func scrubPath(p string) string {
	segs := strings.Split(p, "/")
	for i, s := range segs {
		if len(s) >= 16 {
			segs[i] = ":id"
		}
	}
	return strings.Join(segs, "/")
}

// flushErrors gives queued events a moment to leave before the process exits.
func flushErrors() { sentry.Flush(2 * time.Second) }

// errorsDSN hands the browser client the DSN it reports to. A DSN only lets its
// holder send events, and every browser bundle carries one anyway.
func errorsDSN(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]string{
		"dsn":         os.Getenv("SENTRY_DSN"),
		"environment": strings.TrimSpace(os.Getenv("SENTRY_ENVIRONMENT")),
	})
}
