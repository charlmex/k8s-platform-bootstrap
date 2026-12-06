// demo-app is the platform's example tenant workload: a small notes API backed
// by Postgres (a CloudNativePG cluster on the platform). It exists to exercise
// what a team gets from the platform: a signed image, a database with
// backups, metrics, a canary rollout and an SLO.
//
// Endpoints:
//
//	GET  /            app name, version and the pod that answered
//	GET  /api/notes   the latest 50 notes
//	POST /api/notes   {"text": "..."} adds one
//	GET  /healthz     liveness: the process is up
//	GET  /readyz      readiness: the database answers
//	GET  /metrics     Prometheus metrics
//
// Configuration (environment):
//
//	DATABASE_URL  Postgres connection string (required)
//	PORT          listen port (default 8080)
//	ERROR_RATE    fraction of requests to / that fail with 500 (default 0).
//	              For demonstrating that a bad canary is rolled back.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

// Set at build time: -ldflags "-X main.version=1.2.3".
var version = "dev"

type Note struct {
	ID        int64     `json:"id"`
	Text      string    `json:"text"`
	CreatedAt time.Time `json:"created_at"`
}

// store is what the handlers need from the database, so tests can swap it.
type store interface {
	Ping(ctx context.Context) error
	List(ctx context.Context) ([]Note, error)
	Add(ctx context.Context, text string) (Note, error)
}

type pgStore struct{ pool *pgxpool.Pool }

func (s pgStore) Ping(ctx context.Context) error { return s.pool.Ping(ctx) }

func (s pgStore) migrate(ctx context.Context) error {
	_, err := s.pool.Exec(ctx, `CREATE TABLE IF NOT EXISTS notes (
		id         bigserial PRIMARY KEY,
		text       text        NOT NULL,
		created_at timestamptz NOT NULL DEFAULT now())`)
	return err
}

func (s pgStore) List(ctx context.Context) ([]Note, error) {
	rows, err := s.pool.Query(ctx, `SELECT id, text, created_at FROM notes ORDER BY id DESC LIMIT 50`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	notes := []Note{}
	for rows.Next() {
		var n Note
		if err := rows.Scan(&n.ID, &n.Text, &n.CreatedAt); err != nil {
			return nil, err
		}
		notes = append(notes, n)
	}
	return notes, rows.Err()
}

func (s pgStore) Add(ctx context.Context, text string) (Note, error) {
	n := Note{Text: text}
	err := s.pool.QueryRow(ctx,
		`INSERT INTO notes (text) VALUES ($1) RETURNING id, created_at`, text).Scan(&n.ID, &n.CreatedAt)
	return n, err
}

type server struct {
	db        store
	errorRate float64
	hostname  string
	requests  *prometheus.CounterVec
	duration  *prometheus.HistogramVec
}

func newServer(db store, errorRate float64, reg prometheus.Registerer) *server {
	host, _ := os.Hostname()
	s := &server{
		db:        db,
		errorRate: errorRate,
		hostname:  host,
		requests: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "http_requests_total",
			Help: "HTTP requests by route, method and status code.",
		}, []string{"route", "method", "code"}),
		duration: prometheus.NewHistogramVec(prometheus.HistogramOpts{
			Name:    "http_request_duration_seconds",
			Help:    "HTTP request latency by route.",
			Buckets: []float64{.005, .01, .025, .05, .1, .25, .5, 1, 2.5},
		}, []string{"route"}),
	}
	reg.MustRegister(s.requests, s.duration)
	return s
}

// statusRecorder remembers the status code a handler wrote.
type statusRecorder struct {
	http.ResponseWriter
	code int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.code = code
	r.ResponseWriter.WriteHeader(code)
}

// instrument counts and times a route. Health checks and /metrics are left
// out, so the SLO only sees real traffic.
func (s *server) instrument(route string, h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, code: http.StatusOK}
		h(rec, r)
		s.requests.WithLabelValues(route, r.Method, strconv.Itoa(rec.code)).Inc()
		s.duration.WithLabelValues(route).Observe(time.Since(start).Seconds())
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func (s *server) root(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
		return
	}
	if s.errorRate > 0 && rand.Float64() < s.errorRate {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "injected failure (ERROR_RATE)"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"app": "demo-app", "version": version, "pod": s.hostname})
}

func (s *server) notes(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	switch r.Method {
	case http.MethodGet:
		notes, err := s.db.List(ctx)
		if err != nil {
			slog.Error("list notes", "err", err)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "database unavailable"})
			return
		}
		writeJSON(w, http.StatusOK, notes)
	case http.MethodPost:
		var in struct {
			Text string `json:"text"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&in); err != nil || in.Text == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": `send {"text": "..."}`})
			return
		}
		n, err := s.db.Add(ctx, in.Text)
		if err != nil {
			slog.Error("add note", "err", err)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "database unavailable"})
			return
		}
		writeJSON(w, http.StatusCreated, n)
	default:
		w.Header().Set("Allow", "GET, POST")
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
	}
}

func (s *server) ready(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.db.Ping(ctx); err != nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"status": "database unavailable"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *server) routes(gatherer prometheus.Gatherer) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", s.instrument("/", s.root))
	mux.HandleFunc("/api/notes", s.instrument("/api/notes", s.notes))
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("/readyz", s.ready)
	mux.Handle("/metrics", promhttp.HandlerFor(gatherer, promhttp.HandlerOpts{}))
	return mux
}

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))
	if err := run(); err != nil {
		slog.Error("exiting", "err", err)
		os.Exit(1)
	}
}

func run() error {
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		return errors.New("DATABASE_URL is not set")
	}
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	errorRate, _ := strconv.ParseFloat(os.Getenv("ERROR_RATE"), 64)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()
	db := pgStore{pool}

	// The database may come up after the app (first deploy): keep trying.
	// Readiness stays false until it answers, so no traffic arrives early.
	go func() {
		for {
			if err := db.migrate(ctx); err == nil {
				slog.Info("database ready")
				return
			} else {
				slog.Warn("database not ready, retrying", "err", err)
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(3 * time.Second):
			}
		}
	}()

	reg := prometheus.NewRegistry()
	reg.MustRegister(prometheus.NewGoCollector(), prometheus.NewProcessCollector(prometheus.ProcessCollectorOpts{}))
	s := newServer(db, errorRate, reg)

	srv := &http.Server{Addr: ":" + port, Handler: s.routes(reg), ReadHeaderTimeout: 5 * time.Second}
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
	}()
	slog.Info("listening", "port", port, "version", version, "error_rate", errorRate)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}
