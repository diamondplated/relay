package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"strings"
	"testing"
	"time"
)

type frame struct {
	ID     json.RawMessage `json:"id"`
	Result json.RawMessage `json:"result"`
	Error  *rpcError       `json:"error"`
	Event  string          `json:"event"`
	Data   json.RawMessage `json:"data"`
}

// harness runs the request loop in-process over pipes.
type harness struct {
	t      *testing.T
	stdin  *io.PipeWriter
	frames chan frame
	done   chan int
	stderr *bytes.Buffer
}

func startHarness(t *testing.T) *harness {
	t.Helper()
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	h := &harness{t: t, stdin: inW, frames: make(chan frame, 64), done: make(chan int, 1), stderr: &bytes.Buffer{}}
	go func() {
		code := run(inR, outW, &syncBuffer{buf: h.stderr})
		outW.Close()
		h.done <- code
	}()
	go func() {
		sc := bufio.NewScanner(outR)
		for sc.Scan() {
			var f frame
			if err := json.Unmarshal(sc.Bytes(), &f); err != nil {
				t.Errorf("helper wrote a line that is not JSON: %q", sc.Text())
				continue
			}
			h.frames <- f
		}
		close(h.frames)
	}()
	return h
}

type syncBuffer struct {
	buf *bytes.Buffer
}

func (s *syncBuffer) Write(p []byte) (int, error) { return s.buf.Write(p) }

func (h *harness) send(line string) {
	h.t.Helper()
	if _, err := io.WriteString(h.stdin, line+"\n"); err != nil {
		h.t.Fatalf("write: %v", err)
	}
}

// response waits for the response with the given raw id, skipping events.
func (h *harness) response(id string) frame {
	h.t.Helper()
	timeout := time.After(5 * time.Second)
	for {
		select {
		case f, ok := <-h.frames:
			if !ok {
				h.t.Fatalf("output closed before response %s", id)
			}
			if f.Event == "" && string(f.ID) == id {
				return f
			}
		case <-timeout:
			h.t.Fatalf("no response for id %s", id)
		}
	}
}

func TestSmokeLoop(t *testing.T) {
	h := startHarness(t)

	h.send(`{"id": 1, "method": "status", "params": {}}`)
	f := h.response("1")
	if f.Error != nil {
		t.Fatalf("status returned error %+v", f.Error)
	}
	var st map[string]bool
	if err := json.Unmarshal(f.Result, &st); err != nil {
		t.Fatalf("status result: %v", err)
	}
	for _, k := range []string{"paired", "connected", "phoneResponding"} {
		if _, ok := st[k]; !ok {
			t.Errorf("status result missing %q: %s", k, f.Result)
		}
	}
	if st["paired"] || st["connected"] {
		t.Errorf("fresh helper should be unpaired and disconnected: %s", f.Result)
	}

	h.send(`this is not json`)
	f = h.response("null")
	if f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("malformed line: want bad_request, got %+v", f)
	}

	h.send(`{"id": 2, "method": "no.such.method"}`)
	if f = h.response("2"); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("unknown method: want bad_request, got %+v", f)
	}

	h.send(`{"id": 3, "method": "messages.list", "params": {"conversationID": 42}}`)
	if f = h.response("3"); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("wrong param type: want bad_request, got %+v", f)
	}

	h.send(`{"id": 4, "method": "messages.list", "params": {"conversationID": "abc"}}`)
	if f = h.response("4"); f.Error == nil || f.Error.Code != codeNotPaired {
		t.Fatalf("unpaired call: want not_paired, got %+v", f)
	}

	h.send(`{"id": 5, "method": "start", "params": {"session": null, "debug": false}}`)
	f = h.response("5")
	if f.Error != nil || !strings.Contains(string(f.Result), `"unpaired"`) {
		t.Fatalf("start without session: got %+v %s", f.Error, f.Result)
	}

	h.send(`{"id": 6, "method": "start", "params": {"session": "%%%not base64"}}`)
	if f = h.response("6"); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("bad session: want bad_request, got %+v", f)
	}

	h.send(`{"id": 7, "method": "pair.google", "params": {"cookies": {"SID": "x"}}}`)
	if f = h.response("7"); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("missing cookies: want bad_request, got %+v", f)
	}

	h.send(`{"id": 8, "method": "message.send", "params": {"conversationID": "c", "attachments": [{"data": "!!", "mime": "image/png"}]}}`)
	if f = h.response("8"); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("bad attachment: want bad_request, got %+v", f)
	}

	h.send(`{"id": "str-9", "method": "conversations.list", "params": {"folder": "trash"}}`)
	if f = h.response(`"str-9"`); f.Error == nil || f.Error.Code != codeBadRequest {
		t.Fatalf("bad folder: want bad_request, got %+v", f)
	}

	// Closing stdin must end the loop promptly with exit code 0.
	start := time.Now()
	h.stdin.Close()
	select {
	case code := <-h.done:
		if code != 0 {
			t.Fatalf("exit code %d", code)
		}
		if d := time.Since(start); d > 2*time.Second {
			t.Fatalf("shutdown took %s", d)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("loop did not end after stdin closed")
	}
}

func TestPanicBecomesInternal(t *testing.T) {
	methods["test.panic"] = func(c *Core, _ json.RawMessage) (any, error) { panic("boom") }
	defer delete(methods, "test.panic")
	h := startHarness(t)
	h.send(`{"id": 1, "method": "test.panic"}`)
	if f := h.response("1"); f.Error == nil || f.Error.Code != codeInternal {
		t.Fatalf("want internal, got %+v", f)
	}
	h.send(`{"id": 2, "method": "status"}`)
	if f := h.response("2"); f.Error != nil {
		t.Fatalf("helper unhealthy after panic: %+v", f.Error)
	}
	h.stdin.Close()
	<-h.done
}
