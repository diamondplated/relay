// relay-core: the Google Messages helper process for Relay.
//
// It speaks newline-delimited JSON on stdin/stdout (see docs/PROTOCOL.md) and
// logs to stderr. It never opens a listener and never touches the filesystem.
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
	"time"
)

// maxLineBytes caps one request line. message.send carries attachments inline
// (each up to 100 MB decoded, ~134 MB as base64), so the cap sits above that.
const maxLineBytes = 160 << 20

func main() {
	os.Exit(run(os.Stdin, os.Stdout, os.Stderr))
}

// Writer serialises frames onto stdout, one JSON object per line.
type Writer struct {
	mu sync.Mutex
	w  io.Writer
}

func (w *Writer) send(frame any) {
	data, err := json.Marshal(frame)
	if err != nil {
		data, _ = json.Marshal(eventFrame{Event: "connection", Data: map[string]any{"state": "disconnected", "error": "failed to encode frame"}})
	}
	data = append(data, '\n')
	w.mu.Lock()
	defer w.mu.Unlock()
	_, _ = w.w.Write(data)
}

type request struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
}

type responseFrame struct {
	ID     json.RawMessage `json:"id"`
	Result any             `json:"result,omitempty"`
	Error  *rpcError       `json:"error,omitempty"`
}

type eventFrame struct {
	Event string `json:"event"`
	Data  any    `json:"data"`
}

// run is the whole helper: it returns when stdin ends.
func run(in io.Reader, out io.Writer, errOut io.Writer) int {
	w := &Writer{w: out}
	core := newCore(w, errOut)
	core.log.Info().Msg("relay-core started")

	reader := bufio.NewReaderSize(in, 64<<10)
	for {
		line, tooLong, err := readLine(reader)
		if tooLong {
			w.send(responseFrame{ID: json.RawMessage("null"), Error: errBadRequest("request line too long")})
		} else if len(bytes.TrimSpace(line)) > 0 {
			core.dispatch(line)
		}
		if err != nil {
			if !errors.Is(err, io.EOF) {
				core.log.Warn().Err(err).Msg("stdin read failed")
			}
			break
		}
	}
	core.log.Info().Msg("stdin closed, shutting down")
	core.shutdown(1500 * time.Millisecond)
	return 0
}

// readLine reads one '\n'-terminated line, discarding (and flagging) lines over maxLineBytes.
func readLine(r *bufio.Reader) (line []byte, tooLong bool, err error) {
	var buf []byte
	for {
		chunk, rerr := r.ReadSlice('\n')
		if !tooLong {
			if len(buf)+len(chunk) > maxLineBytes {
				tooLong = true
				buf = nil
			} else {
				buf = append(buf, chunk...)
			}
		}
		if errors.Is(rerr, bufio.ErrBufferFull) {
			continue
		}
		return buf, tooLong, rerr
	}
}

// dispatch parses one line and handles it in its own goroutine, so a slow
// phone round trip never holds up other requests.
func (c *Core) dispatch(line []byte) {
	var req request
	if err := json.Unmarshal(line, &req); err != nil {
		c.out.send(responseFrame{ID: json.RawMessage("null"), Error: errBadRequest("malformed JSON")})
		return
	}
	id := req.ID
	if !validID(id) {
		c.out.send(responseFrame{ID: json.RawMessage("null"), Error: errBadRequest("missing or invalid id")})
		return
	}
	if req.Method == "" {
		c.out.send(responseFrame{ID: id, Error: errBadRequest("missing method")})
		return
	}
	go func() {
		result, rerr := c.handleSafely(req)
		if rerr != nil {
			c.out.send(responseFrame{ID: id, Error: rerr})
			return
		}
		if result == nil {
			result = struct{}{}
		}
		c.out.send(responseFrame{ID: id, Result: result})
	}()
}

func validID(id json.RawMessage) bool {
	if len(id) == 0 {
		return false
	}
	var v any
	if err := json.Unmarshal(id, &v); err != nil {
		return false
	}
	switch v.(type) {
	case float64, string:
		return true
	default:
		return false
	}
}

func (c *Core) handleSafely(req request) (result any, rerr *rpcError) {
	defer func() {
		if p := recover(); p != nil {
			c.log.Error().Str("method", req.Method).Str("panic_type", fmt.Sprintf("%T", p)).Msg("panic while handling request")
			result, rerr = nil, &rpcError{Code: codeInternal, Message: "internal error"}
		}
	}()
	handler, ok := methods[req.Method]
	if !ok {
		return nil, errBadRequest("unknown method")
	}
	params := bytes.TrimSpace(req.Params)
	if len(params) == 0 || bytes.Equal(params, []byte("null")) {
		params = []byte("{}")
	}
	res, err := handler(c, params)
	if err != nil {
		return nil, toRPCError(err)
	}
	return res, nil
}
