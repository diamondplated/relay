package main

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"go.mau.fi/mautrix-gmessages/pkg/libgm"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/events"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/gmproto"
)

// pairingTimeout bounds the whole Google-account pairing, emoji tap included.
const pairingTimeout = 5 * time.Minute

// QR codes expire after qrLifetime; a fresh one is shown up to qrCodes times
// (three minutes in all), as Google Messages for web does.
const (
	qrLifetime = 30 * time.Second
	qrCodes    = 6
)

// qrSettle is how long the phone needs to store a new pairing before the
// browser reconnects; reconnecting sooner gets the session unpaired.
var qrSettle = 2 * time.Second

// requiredCookies are the cookies the bridge requires for Google-account pairing.
var requiredCookies = []string{"SID", "HSID", "OSID", "SSID", "APISID", "SAPISID"}

// pairing is one pair.google attempt in flight.
type pairing struct {
	cancel    context.CancelFunc
	cancelled atomic.Bool

	mu   sync.Mutex
	cli  *libgm.Client
	sess *libgm.PairingSession
}

func (p *pairing) set(cli *libgm.Client, sess *libgm.PairingSession) {
	p.mu.Lock()
	p.cli, p.sess = cli, sess
	p.mu.Unlock()
}

// abort is pair.cancel: tell the phone, stop waiting, close the pairing client.
func (p *pairing) abort() {
	p.cancelled.Store(true)
	p.mu.Lock()
	cli, sess := p.cli, p.sess
	p.mu.Unlock()
	if cli != nil && sess != nil {
		ctx, cancel := context.WithTimeout(context.Background(), libgm.GaiaCancelTimeout)
		_ = cli.CancelGaiaPairing(ctx, sess)
		cancel()
	}
	p.cancel()
	if cli != nil {
		cli.Disconnect()
	}
}

type cookiesParams struct {
	Cookies map[string]string `json:"cookies"`
}

func parseCookies(params json.RawMessage) (map[string]string, error) {
	var p cookiesParams
	if err := json.Unmarshal(params, &p); err != nil {
		return nil, errBadRequest("params must be {\"cookies\": {name: value}}")
	}
	if len(p.Cookies) == 0 {
		return nil, errBadRequest("cookies is required")
	}
	if len(p.Cookies) > 100 {
		return nil, errBadRequest("too many cookies")
	}
	for name, value := range p.Cookies {
		if name == "" || value == "" || strings.ContainsAny(name, " ;=\r\n") || strings.ContainsAny(value, ";\r\n") {
			return nil, errBadRequest("cookie names and values must be non-empty and well-formed")
		}
	}
	var missing []string
	for _, name := range requiredCookies {
		if p.Cookies[name] == "" {
			missing = append(missing, name)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		return nil, errBadRequest("missing required cookies: " + strings.Join(missing, ", "))
	}
	return p.Cookies, nil
}

func methodPairGoogle(c *Core, params json.RawMessage) (any, error) {
	cookies, err := parseCookies(params)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(c.libCtx(c.root), pairingTimeout)
	p := &pairing{cancel: cancel}
	c.mu.Lock()
	prev := c.pairing
	c.pairing = p
	c.mu.Unlock()
	if prev != nil {
		prev.abort()
	}
	go c.runPairing(ctx, p, cookies)
	return struct{}{}, nil
}

// methodPairQR starts QR-code pairing: no Google sign-in, the phone scans a
// code. The code arrives as pair.qr events, a new one every 30 seconds.
func methodPairQR(c *Core, _ json.RawMessage) (any, error) {
	ctx, cancel := context.WithTimeout(c.libCtx(c.root), qrLifetime*qrCodes+time.Minute)
	p := &pairing{cancel: cancel}
	c.mu.Lock()
	prev := c.pairing
	c.pairing = p
	c.mu.Unlock()
	if prev != nil {
		prev.abort()
	}
	go c.runQRPairing(ctx, p)
	return struct{}{}, nil
}

// runQRPairing is the bridge's QR login (pkg/connector/login.go).
func (c *Core) runQRPairing(ctx context.Context, p *pairing) {
	auth := libgm.NewAuthData()
	cli := libgm.NewClient(auth, nil, c.logs.lib, c.http)
	cli.SetEventHandler(func(evt any) {
		c.log.Debug().Str("event_type", typeName(evt)).Msg("event during pairing ignored")
	})
	paired := make(chan *gmproto.PairedData, 1)
	callback := func(data *gmproto.PairedData) {
		select {
		case paired <- data:
		default:
		}
	}
	cli.PairCallback.Store(&callback)
	p.set(cli, nil)
	if p.cancelled.Load() {
		return
	}
	if err := cli.FetchConfig(ctx); err != nil {
		cli.Disconnect()
		c.pairFailed(p, err)
		return
	}
	qr, err := cli.StartLogin(ctx)
	if err != nil {
		cli.Disconnect()
		c.pairFailed(p, err)
		return
	}
	// StartLogin starts a long poll that only Disconnect ends; every way out
	// of this loop goes through it, a cancel that landed mid-StartLogin too.
	for shown := 1; ; shown++ {
		if !c.emitQR(p, qr) {
			cli.Disconnect()
			return
		}
		timer := time.NewTimer(qrLifetime)
		select {
		case <-paired:
			timer.Stop()
			cli.Disconnect()
			select {
			case <-time.After(qrSettle):
			case <-ctx.Done():
				c.pairFailed(p, ctx.Err())
				return
			}
			c.pairSucceeded(p, auth)
			return
		case <-ctx.Done():
			timer.Stop()
			cli.Disconnect()
			c.pairFailed(p, ctx.Err())
			return
		case <-timer.C:
		}
		if shown >= qrCodes {
			select {
			case <-paired:
				// Scanned just as the last code ran out: the phone has the pairing, keep it.
				cli.Disconnect()
				time.Sleep(qrSettle)
				c.pairSucceeded(p, auth)
			default:
				cli.Disconnect()
				c.pairFailed(p, newErr(codePairingTimeout, "The code wasn't scanned in time. Try again."))
			}
			return
		}
		next, err := cli.RefreshPhoneRelay()
		if err != nil {
			cli.Disconnect()
			c.pairFailed(p, err)
			return
		}
		qr = next
	}
}

// emitQR shows a code unless this attempt was cancelled or replaced. The check
// and the send happen under c.mu, which abort's caller also takes, so a dead
// attempt's code can't reach the app after a newer attempt began.
func (c *Core) emitQR(p *pairing, url string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if p.cancelled.Load() || c.pairing != p {
		return false
	}
	c.emit("pair.qr", map[string]string{"url": url})
	return true
}

func methodPairCancel(c *Core, _ json.RawMessage) (any, error) {
	c.mu.Lock()
	p := c.pairing
	c.pairing = nil
	c.mu.Unlock()
	if p != nil {
		p.abort()
	}
	return struct{}{}, nil
}

func (c *Core) pairFailed(p *pairing, err error) {
	defer p.cancel()
	c.mu.Lock()
	if c.pairing == p {
		c.pairing = nil
	}
	c.mu.Unlock()
	if p.cancelled.Load() {
		return // the app cancelled; it doesn't need to hear about it
	}
	re := pairingError(err)
	c.log.Warn().Str("code", re.Code).Err(err).Msg("pairing failed")
	c.emit("pair.failed", re)
}

// runPairing is the Google-account ("Gaia") pairing flow from the bridge's login.go.
func (c *Core) runPairing(ctx context.Context, p *pairing, cookies map[string]string) {
	for attempt := 0; attempt < 2; attempt++ {
		auth := libgm.NewAuthData()
		auth.SetCookies(maps.Clone(cookies))
		cli := libgm.NewClient(auth, nil, c.logs.lib, c.http)
		cli.GaiaHackyDeviceSwitcher = attempt
		cli.SetEventHandler(func(evt any) {
			c.log.Debug().Str("event_type", typeName(evt)).Msg("event during pairing ignored")
		})
		p.set(cli, nil)
		if p.cancelled.Load() {
			return
		}
		if err := cli.FetchConfig(ctx); err != nil {
			c.pairFailed(p, err)
			return
		}
		bgCtx, bgCancel := context.WithCancel(ctx)
		emoji, sess, err := cli.StartGaiaPairing(ctx, bgCtx)
		if err != nil {
			cli.Disconnect()
			bgCancel()
			if errors.Is(err, libgm.ErrHadMultipleDevices) && attempt == 0 && !p.cancelled.Load() {
				c.log.Info().Msg("several phones on the account, retrying with the next one")
				continue
			}
			c.pairFailed(p, err)
			return
		}
		p.set(cli, sess)
		if p.cancelled.Load() {
			bgCancel()
			return
		}
		c.emit("pair.emoji", map[string]string{"emoji": emoji})
		_, err = cli.FinishGaiaPairing(ctx, sess)
		cli.Disconnect()
		bgCancel()
		if err != nil {
			c.pairFailed(p, err)
			return
		}
		c.pairSucceeded(p, auth)
		return
	}
}

func (c *Core) pairSucceeded(p *pairing, auth *libgm.AuthData) {
	defer p.cancel()
	c.mu.Lock()
	if c.pairing != p || p.cancelled.Load() {
		c.mu.Unlock()
		return
	}
	c.pairing = nil
	c.auth = auth
	cli, gen := c.installClientLocked()
	c.mu.Unlock()
	c.cache.reset()
	c.log.Info().Msg("paired with phone")
	c.emit("pair.done", struct{}{})
	c.emitSession(true)
	go c.connect(cli, gen)
}

// pairingError maps libgm's pairing errors onto protocol codes, with the
// bridge's user-facing wording.
func pairingError(err error) *rpcError {
	var re *rpcError
	switch {
	case errors.As(err, &re):
		return re
	case errors.Is(err, libgm.ErrIncorrectEmoji):
		return newErr(codeIncorrectEmoji, "The wrong emoji was chosen on the phone. Please try again.")
	case errors.Is(err, libgm.ErrPairingCancelled):
		return newErr(codePairingCancelled, "Pairing was cancelled on the phone.")
	case errors.Is(err, libgm.ErrPairingTimeout), errors.Is(err, context.DeadlineExceeded):
		return newErr(codePairingTimeout, "Pairing timed out. Please try again.")
	case errors.Is(err, libgm.ErrNoDevicesFound):
		return newErr(codeNoPhoneFound, "No phone found. Make sure account pairing is enabled in Google Messages on your phone.")
	case errors.Is(err, libgm.ErrPhoneNotFound):
		return newErr(codeNoPhoneFound, "Your phone isn't ready for pairing. Open Google Messages on your phone, then try again.")
	case errors.Is(err, libgm.ErrPhoneInactive):
		return newErr(codeNoPhoneFound, "Google Messages on your phone hasn't connected to this Google account recently. Open it, tap your profile picture, then Device pairing, and try again.")
	case errors.Is(err, libgm.ErrPairingInitTimeout):
		return newErr(codePhoneNotResponding, "Phone not responding. Make sure it is online and account pairing is enabled in Google Messages.")
	case errors.Is(err, events.ErrCallerNoPermission):
		return newErr(codePairingFailed, "Google didn't allow this account to pair with Google Messages for Web (common with Workspace and supervised accounts).")
	case isAuthExpiredErr(err):
		return newErr(codeAuthExpired, "Google rejected the sign-in. Sign in to Google again.")
	case errors.Is(err, context.Canceled):
		return newErr(codePairingCancelled, "Pairing was cancelled.")
	default:
		return newErr(codePairingFailed, "Pairing failed: "+err.Error())
	}
}
