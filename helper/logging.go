package main

import (
	"encoding/json"
	"io"
	"sync"
	"sync/atomic"

	"github.com/rs/zerolog"
)

// levelGate drops events below a level that can change at runtime (start's
// "debug" flag arrives after the loggers exist).
type levelGate struct {
	min atomic.Int32
	w   io.Writer
}

func (g *levelGate) Write(p []byte) (int, error) { return g.w.Write(p) }

func (g *levelGate) WriteLevel(level zerolog.Level, p []byte) (int, error) {
	if int32(level) < g.min.Load() {
		return len(p), nil
	}
	return g.w.Write(p)
}

func (g *levelGate) set(level zerolog.Level) { g.min.Store(int32(level)) }

// lockedWriter keeps lines from the two loggers from interleaving.
type lockedWriter struct {
	mu sync.Mutex
	w  io.Writer
}

func (l *lockedWriter) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.w.Write(p)
}

// libgmSafeStrings are the only string fields of libgm's log lines that are
// passed through. Every other string or object field is replaced, because libgm
// logs things like decrypted payloads, response bodies, device lists and URLs
// at warn/error level in a few places.
var libgmSafeStrings = map[string]bool{
	"level": true, "time": true, "message": true, "error": true, "component": true,
	"action_type": true, "message_action": true, "bugle_route": true, "message_type": true,
	"retry_in": true, "backoff": true,
}

// sanitizer rewrites each libgm log line, keeping numbers and booleans and
// only the allow-listed string fields.
type sanitizer struct {
	w io.Writer
}

func (s sanitizer) Write(p []byte) (int, error) {
	var m map[string]any
	if err := json.Unmarshal(p, &m); err != nil {
		return len(p), nil // never pass through something we can't inspect
	}
	for k, v := range m {
		switch v.(type) {
		case bool, float64, nil:
		case string:
			if !libgmSafeStrings[k] {
				m[k] = "[redacted]"
			}
		default:
			m[k] = "[redacted]"
		}
	}
	out, err := json.Marshal(m)
	if err != nil {
		return len(p), nil
	}
	out = append(out, '\n')
	_, _ = s.w.Write(out)
	return len(p), nil
}

type loggers struct {
	app     zerolog.Logger
	lib     zerolog.Logger
	appGate *levelGate
	libGate *levelGate
}

// newLoggers: the app logger is gated at info (debug on request). libgm's
// logger is hard-capped at info so its trace content logging can never run,
// gated at warn (info on request) and sanitised.
func newLoggers(errOut io.Writer) loggers {
	shared := &lockedWriter{w: errOut}
	appGate := &levelGate{w: shared}
	appGate.set(zerolog.InfoLevel)
	libGate := &levelGate{w: sanitizer{w: shared}}
	libGate.set(zerolog.WarnLevel)
	return loggers{
		app:     zerolog.New(appGate).Level(zerolog.DebugLevel).With().Timestamp().Str("component", "relay-core").Logger(),
		lib:     zerolog.New(libGate).Level(zerolog.InfoLevel).With().Timestamp().Str("component", "libgm").Logger(),
		appGate: appGate,
		libGate: libGate,
	}
}

func (l loggers) setDebug(debug bool) {
	if debug {
		l.appGate.set(zerolog.DebugLevel)
		l.libGate.set(zerolog.InfoLevel)
	} else {
		l.appGate.set(zerolog.InfoLevel)
		l.libGate.set(zerolog.WarnLevel)
	}
}
