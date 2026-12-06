package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"
)

type memStore struct {
	notes []Note
	down  bool
}

var errDown = errors.New("down")

func (m *memStore) Ping(context.Context) error {
	if m.down {
		return errDown
	}
	return nil
}

func (m *memStore) List(context.Context) ([]Note, error) {
	if m.down {
		return nil, errDown
	}
	return m.notes, nil
}

func (m *memStore) Add(_ context.Context, text string) (Note, error) {
	if m.down {
		return Note{}, errDown
	}
	n := Note{ID: int64(len(m.notes) + 1), Text: text, CreatedAt: time.Now()}
	m.notes = append(m.notes, n)
	return n, nil
}

func newTest(db store, errorRate float64) (*server, http.Handler) {
	reg := prometheus.NewRegistry()
	s := newServer(db, errorRate, reg)
	return s, s.routes(reg)
}

func do(h http.Handler, method, path, body string) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(method, path, strings.NewReader(body)))
	return rec
}

func TestRoot(t *testing.T) {
	s, h := newTest(&memStore{}, 0)
	rec := do(h, http.MethodGet, "/", "")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"app":"demo-app"`) {
		t.Fatalf("GET / = %d %s", rec.Code, rec.Body)
	}
	if got := testutil.ToFloat64(s.requests.WithLabelValues("/", "GET", "200")); got != 1 {
		t.Fatalf("http_requests_total{route=/,code=200} = %v, want 1", got)
	}
	if rec := do(h, http.MethodGet, "/nope", ""); rec.Code != http.StatusNotFound {
		t.Fatalf("GET /nope = %d, want 404", rec.Code)
	}
}

func TestErrorRate(t *testing.T) {
	s, h := newTest(&memStore{}, 1)
	if rec := do(h, http.MethodGet, "/", ""); rec.Code != http.StatusInternalServerError {
		t.Fatalf("GET / with ERROR_RATE=1 = %d, want 500", rec.Code)
	}
	if got := testutil.ToFloat64(s.requests.WithLabelValues("/", "GET", "500")); got != 1 {
		t.Fatalf("http_requests_total{code=500} = %v, want 1", got)
	}
}

func TestNotes(t *testing.T) {
	_, h := newTest(&memStore{}, 0)
	if rec := do(h, http.MethodPost, "/api/notes", `{"text":"hello"}`); rec.Code != http.StatusCreated {
		t.Fatalf("POST = %d %s", rec.Code, rec.Body)
	}
	if rec := do(h, http.MethodPost, "/api/notes", `{}`); rec.Code != http.StatusBadRequest {
		t.Fatalf("POST without text = %d, want 400", rec.Code)
	}
	rec := do(h, http.MethodGet, "/api/notes", "")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"text":"hello"`) {
		t.Fatalf("GET = %d %s", rec.Code, rec.Body)
	}
	if rec := do(h, http.MethodDelete, "/api/notes", ""); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("DELETE = %d, want 405", rec.Code)
	}
}

func TestDatabaseDown(t *testing.T) {
	_, h := newTest(&memStore{down: true}, 0)
	if rec := do(h, http.MethodGet, "/readyz", ""); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("/readyz with the database down = %d, want 503", rec.Code)
	}
	if rec := do(h, http.MethodGet, "/healthz", ""); rec.Code != http.StatusOK {
		t.Fatalf("/healthz with the database down = %d, want 200", rec.Code)
	}
	if rec := do(h, http.MethodGet, "/api/notes", ""); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("GET /api/notes with the database down = %d, want 503", rec.Code)
	}
}

func TestMetricsEndpoint(t *testing.T) {
	_, h := newTest(&memStore{}, 0)
	do(h, http.MethodGet, "/", "")
	rec := do(h, http.MethodGet, "/metrics", "")
	if !strings.Contains(rec.Body.String(), `http_requests_total{code="200",method="GET",route="/"} 1`) {
		t.Fatalf("/metrics is missing the request counter:\n%s", rec.Body)
	}
}
