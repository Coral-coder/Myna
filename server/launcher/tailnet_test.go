package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// omiOnly must let the Omi transcription path through and hide everything
// else, so exposing the endpoint (even over Funnel) reveals nothing but the
// secret-protected /stt path.
func TestOmiOnlyPassesSttAndHidesTheRest(t *testing.T) {
	reached := ""
	backend := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reached = r.URL.Path
		w.WriteHeader(http.StatusOK)
	})
	handler := omiOnly(backend)

	allowed := []string{"/stt", "/stt/the-secret", "/stt/the-secret/more"}
	for _, path := range allowed {
		reached = ""
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusOK || reached != path {
			t.Fatalf("expected %s to reach the worker, got code %d reached %q", path, rec.Code, reached)
		}
	}

	hidden := []string{"/", "/browse", "/browse/models", "/ops", "/data", "/state", "/sttx", "/stolen/stt"}
	for _, path := range hidden {
		reached = ""
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusNotFound || reached != "" {
			t.Fatalf("expected %s to be hidden, got code %d reached %q", path, rec.Code, reached)
		}
	}
}
