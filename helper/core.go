package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-gmessages/pkg/libgm"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/events"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/gmproto"
	"go.mau.fi/util/exhttp"
)

const sessionCheckInterval = 60 * time.Second

// Core holds the one Google Messages client and everything the app can ask about.
type Core struct {
	out    *Writer
	logs   loggers
	log    zerolog.Logger // app logger
	http   exhttp.ClientSettings
	root   context.Context
	cancel context.CancelFunc
	cache  *cache

	mu        sync.Mutex
	auth      *libgm.AuthData
	cli       *libgm.Client
	gen       uint64 // bumped whenever cli is replaced; events from older clients are ignored
	connected bool
	phoneOK   bool
	pairing   *pairing

	sessMu      sync.Mutex
	lastSession string // base64 of the last session sent ("" = none / null)
}

func newCore(out *Writer, errOut io.Writer) *Core {
	logs := newLoggers(errOut)
	ctx, cancel := context.WithCancel(context.Background())
	c := &Core{
		out:     out,
		logs:    logs,
		log:     logs.app,
		http:    guardedHTTPSettings(),
		root:    ctx,
		cancel:  cancel,
		cache:   newCache(),
		phoneOK: true,
	}
	go c.sessionTicker()
	return c
}

func (c *Core) emit(event string, data any) {
	c.out.send(eventFrame{Event: event, Data: data})
}

// libCtx is a context carrying libgm's (sanitised) logger, so libgm code that
// logs through zerolog.Ctx goes to the same place.
func (c *Core) libCtx(parent context.Context) context.Context {
	return c.logs.lib.WithContext(parent)
}

func (c *Core) reqCtx(timeout time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(c.libCtx(c.root), timeout)
}

// client returns the current client or the right error.
func (c *Core) client() (*libgm.Client, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cli == nil {
		if c.auth == nil || c.auth.Browser == nil {
			return nil, newErr(codeNotPaired, "not paired with a phone")
		}
		return nil, newErr(codeNotConnected, "not connected to Google Messages")
	}
	return c.cli, nil
}

// installClientLocked builds a fresh libgm client for c.auth. Caller holds c.mu.
func (c *Core) installClientLocked() (*libgm.Client, uint64) {
	if c.cli != nil {
		old := c.cli
		old.SetEventHandler(nil)
		go old.Disconnect()
	}
	c.gen++
	gen := c.gen
	cli := libgm.NewClient(c.auth, nil, c.logs.lib, c.http)
	cli.SetEventHandler(func(evt any) { c.handleEvent(gen, evt) })
	c.cli = cli
	c.connected = false
	c.phoneOK = true
	return cli, gen
}

// dropClientLocked disconnects and forgets the client. Caller holds c.mu.
func (c *Core) dropClientLocked() {
	if c.cli != nil {
		old := c.cli
		old.SetEventHandler(nil)
		go old.Disconnect()
	}
	c.cli = nil
	c.gen++
	c.connected = false
}

func (c *Core) isCurrent(gen uint64) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.gen == gen && c.cli != nil
}

type connectionData struct {
	State string  `json:"state"`
	Error *string `json:"error"`
}

func (c *Core) emitConnection(state string, err error) {
	data := connectionData{State: state}
	if err != nil {
		msg := err.Error()
		data.Error = &msg
	}
	c.emit("connection", data)
}

// connect runs FetchConfig + Connect for the client of generation gen.
func (c *Core) connect(cli *libgm.Client, gen uint64) {
	c.emitConnection("connecting", nil)
	ctx, cancel := context.WithTimeout(c.libCtx(c.root), 60*time.Second)
	err := cli.FetchConfig(ctx)
	cancel()
	if err != nil {
		// The bridge carries on without a config; Connect reports the real failure.
		c.log.Warn().Err(err).Msg("fetching config failed")
	} else if cli.AuthData.IsGoogleAccount() && cli.Config.GetDeviceInfo().GetEmail() == "" {
		c.log.Warn().Msg("no Google account in config, cookies are no longer valid")
		c.authExpired(gen)
		return
	}
	if !c.isCurrent(gen) {
		return
	}
	// Connect's context lives as long as the long poll, so it is the root context.
	if err := cli.Connect(c.libCtx(c.root)); err != nil {
		c.log.Warn().Err(err).Msg("connect failed")
		if !c.handleCredentialError(gen, err) && c.isCurrent(gen) {
			c.emitConnection("disconnected", err)
		}
		return
	}
	c.mu.Lock()
	current := c.gen == gen
	if current {
		c.connected = true
	}
	c.mu.Unlock()
	if current {
		c.log.Info().Msg("connected")
		c.emitConnection("connected", nil)
		c.emitSession(false)
	}
}

// handleCredentialError turns a credential failure into logged_out / auth_expired.
func (c *Core) handleCredentialError(gen uint64, err error) bool {
	switch {
	case isUnpairedErr(err):
		c.loggedOut(gen, "pairing rejected by Google ("+shortReason(err)+")")
		return true
	case isAuthExpiredErr(err):
		c.authExpired(gen)
		return true
	}
	return false
}

func shortReason(err error) string {
	switch {
	case errors.Is(err, events.ErrRequestedEntityNotFound):
		return "pairing not found"
	case errors.Is(err, libgm.ErrPairingKeysRejected):
		return "keys rejected"
	case errors.Is(err, libgm.ErrPairingPermissionDenied):
		return "permission denied"
	default:
		return "unknown"
	}
}

// loggedOut: the pairing is gone. Forget everything and tell the app.
func (c *Core) loggedOut(gen uint64, reason string) {
	c.mu.Lock()
	if c.gen != gen {
		c.mu.Unlock()
		return
	}
	c.dropClientLocked()
	c.auth = nil
	c.mu.Unlock()
	c.cache.reset()
	c.log.Warn().Str("reason", reason).Msg("logged out")
	c.emitConnection("disconnected", nil)
	c.emit("logged_out", map[string]string{"reason": reason})
	c.emitSessionNull()
}

// authExpired: Google cookies were rejected. The pairing keys stay; the app
// signs in again and sends cookies.update.
func (c *Core) authExpired(gen uint64) {
	c.mu.Lock()
	if c.gen != gen {
		c.mu.Unlock()
		return
	}
	if c.auth != nil && !c.auth.IsGoogleAccount() {
		// A QR pairing has no Google sign-in to refresh: a rejection means the
		// pairing itself is gone, and the way back is a new QR code.
		c.mu.Unlock()
		c.loggedOut(gen, "pairing expired")
		return
	}
	c.dropClientLocked()
	auth := c.auth
	c.mu.Unlock()
	if auth != nil {
		auth.SetCookies(nil)
	}
	c.log.Warn().Msg("Google cookies rejected")
	c.emitConnection("disconnected", nil)
	c.emit("auth_expired", struct{}{})
	c.emitSession(false)
}

// ---- session persistence ----

func (c *Core) sessionTicker() {
	t := time.NewTicker(sessionCheckInterval)
	defer t.Stop()
	for {
		select {
		case <-c.root.Done():
			return
		case <-t.C:
			c.emitSession(false)
		}
	}
}

type sessionData struct {
	Session *string `json:"session"`
}

// emitSession sends the marshalled AuthData when it differs from the last one sent (or force).
func (c *Core) emitSession(force bool) {
	c.mu.Lock()
	auth := c.auth
	c.mu.Unlock()
	if auth == nil {
		return
	}
	raw, err := json.Marshal(auth)
	if err != nil {
		c.log.Error().Err(err).Msg("failed to marshal session")
		return
	}
	encoded := base64.StdEncoding.EncodeToString(raw)
	c.sessMu.Lock()
	defer c.sessMu.Unlock()
	// A logout or unpair may have run since auth was read; its null was sent
	// under sessMu, so re-check before a stale session could follow it.
	c.mu.Lock()
	current := c.auth
	c.mu.Unlock()
	if current != auth {
		return
	}
	if !force && encoded == c.lastSession {
		return
	}
	c.lastSession = encoded
	c.emit("session", sessionData{Session: &encoded})
}

func (c *Core) emitSessionNull() {
	c.sessMu.Lock()
	defer c.sessMu.Unlock()
	c.lastSession = ""
	c.emit("session", sessionData{Session: nil})
}

func decodeSession(encoded string) (*libgm.AuthData, error) {
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil, errBadRequest("session is not valid base64")
	}
	auth := libgm.NewAuthData()
	if err := json.Unmarshal(raw, auth); err != nil {
		return nil, errBadRequest("session is not a valid session object")
	}
	return auth, nil
}

// ---- libgm events ----

// handleEvent is libgm's event handler. libgm calls it synchronously from its
// polling loop, so anything that talks to Google runs in a goroutine.
func (c *Core) handleEvent(gen uint64, raw any) {
	c.mu.Lock()
	current := c.gen == gen
	c.mu.Unlock()
	if !current {
		return
	}
	switch evt := raw.(type) {
	case *events.ListenFatalError:
		c.log.Warn().Err(evt.Error).Msg("listen fatal error")
		if !c.handleCredentialError(gen, evt.Error) {
			c.setConnected(gen, false)
			c.emitConnection("disconnected", evt.Error)
		}
	case *events.ListenTemporaryError:
		c.log.Info().Err(evt.Error).Msg("listen temporary error")
		c.setConnected(gen, false)
		c.emitConnection("reconnecting", evt.Error)
	case *events.ListenRecovered:
		c.setConnected(gen, true)
		c.emitConnection("connected", nil)
	case *events.PhoneNotResponding:
		c.setPhone(gen, false)
		c.emit("phone", map[string]bool{"responding": false})
	case *events.PhoneRespondingAgain:
		c.setPhone(gen, true)
		c.emit("phone", map[string]bool{"responding": true})
	case *events.PingFailed:
		c.log.Info().Err(evt.Error).Int("error_count", evt.ErrorCount).Msg("ping failed")
		if errors.Is(evt.Error, events.ErrRequestedEntityNotFound) {
			go c.loggedOut(gen, "pairing not found")
		}
	case *gmproto.RevokePairData:
		go c.loggedOut(gen, "pairing revoked on the phone")
	case *events.GaiaLoggedOut:
		go c.loggedOut(gen, "signed out of Google Messages pairing")
	case *events.AuthTokenRefreshed:
		go c.emitSession(true)
	case *gmproto.Conversation:
		c.cache.putConversation(evt)
		c.emit("conversation", c.convertConversation(evt))
	case *libgm.WrappedMessage:
		c.emit("message", c.convertMessage(evt.Message))
	case *gmproto.TypingData:
		c.emit("typing", c.convertTyping(evt))
	case *gmproto.UserAlertEvent:
		c.handleAlert(evt)
	case *gmproto.Settings:
		c.cache.putSettings(evt)
		c.emit("settings", convertSettings(evt))
	case *events.AccountChange, *events.NoDataReceived, *events.HackySetActiveMayFail, *events.PairSuccessful:
		c.log.Debug().Str("event_type", typeName(raw)).Msg("ignored libgm event")
	default:
		c.log.Debug().Str("event_type", typeName(raw)).Msg("unknown libgm event")
	}
}

func typeName(v any) string {
	if v == nil {
		return "nil"
	}
	return strings.TrimPrefix(fmt.Sprintf("%T", v), "*")
}

func (c *Core) setConnected(gen uint64, v bool) {
	c.mu.Lock()
	if c.gen == gen {
		c.connected = v
	}
	c.mu.Unlock()
}

func (c *Core) setPhone(gen uint64, v bool) {
	c.mu.Lock()
	if c.gen == gen {
		c.phoneOK = v
	}
	c.mu.Unlock()
}

var alertKinds = map[gmproto.AlertType]string{
	gmproto.AlertType_BROWSER_INACTIVE:                 "browser_inactive",
	gmproto.AlertType_BROWSER_INACTIVE_FROM_TIMEOUT:    "browser_inactive",
	gmproto.AlertType_BROWSER_INACTIVE_FROM_INACTIVITY: "browser_inactive",
	gmproto.AlertType_BROWSER_ACTIVE:                   "browser_active",
	gmproto.AlertType_MOBILE_BATTERY_LOW:               "mobile_battery_low",
	gmproto.AlertType_MOBILE_DATA_CONNECTION:           "mobile_data_connection",
	gmproto.AlertType_MOBILE_WIFI_CONNECTION:           "mobile_wifi_connection",
}

func (c *Core) handleAlert(evt *gmproto.UserAlertEvent) {
	alert := evt.GetAlertType()
	kind, ok := alertKinds[alert]
	if !ok {
		kind = "other"
	}
	c.log.Debug().Str("alert", alert.String()).Msg("user alert")
	c.emit("alert", map[string]string{"kind": kind, "raw": alert.String()})
	// BROWSER_ACTIVE is when the bridge treats the session as ready to sync.
	if alert == gmproto.AlertType_BROWSER_ACTIVE {
		c.emit("ready", struct{}{})
	}
}

// shutdown disconnects and stops everything within roughly the given time.
func (c *Core) shutdown(timeout time.Duration) {
	c.mu.Lock()
	p := c.pairing
	c.pairing = nil
	cli := c.cli
	c.cli = nil
	c.gen++
	c.mu.Unlock()
	if p != nil {
		p.abort()
	}
	done := make(chan struct{})
	go func() {
		if cli != nil {
			cli.SetEventHandler(nil)
			cli.Disconnect()
		}
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(timeout):
		c.log.Warn().Msg("disconnect took too long, exiting anyway")
	}
	c.cancel()
}
