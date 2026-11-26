package main

import (
	"testing"

	"github.com/getsentry/sentry-go"
)

func TestScrubEventDropsTokens(t *testing.T) {
	e := scrubEvent(&sentry.Event{
		Transaction: "DELETE /api/admin/invites/k3J9xQ2mP7vR4tYw8zLb",
		Request: &sentry.Request{
			URL:         "https://gliph.sh/api/hooks/in/k3J9xQ2mP7vR4tYw8zLb?invite=abc",
			QueryString: "invite=abc",
			Headers:     map[string]string{"Authorization": "Bearer x"},
		},
	})
	if e.Transaction != "DELETE /api/admin/invites/:id" {
		t.Fatal(e.Transaction)
	}
	if e.Request.URL != "https://gliph.sh/api/hooks/in/:id" || e.Request.QueryString != "" || e.Request.Headers != nil {
		t.Fatalf("%+v", e.Request)
	}
}
