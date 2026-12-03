package main

import (
	"context"
	"errors"
	"net/http"

	"go.mau.fi/mautrix-gmessages/pkg/libgm"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/events"
)

const (
	codeBadRequest         = "bad_request"
	codeNotPaired          = "not_paired"
	codeNotConnected       = "not_connected"
	codePhoneNotResponding = "phone_not_responding"
	codeAuthExpired        = "auth_expired"
	codePairingFailed      = "pairing_failed"
	codeIncorrectEmoji     = "incorrect_emoji"
	codePairingCancelled   = "pairing_cancelled"
	codePairingTimeout     = "pairing_timeout"
	codeNoPhoneFound       = "no_phone_found"
	codeNotFound           = "not_found"
	codeInternal           = "internal"
)

type rpcError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *rpcError) Error() string { return e.Code + ": " + e.Message }

func errBadRequest(msg string) *rpcError { return &rpcError{Code: codeBadRequest, Message: msg} }

func newErr(code, msg string) *rpcError { return &rpcError{Code: code, Message: msg} }

// isAuthExpiredErr: Google rejected the cookies, the pairing itself may still be fine.
func isAuthExpiredErr(err error) bool {
	if errors.Is(err, events.ErrInvalidCredentials) || errors.Is(err, libgm.ErrNoCookies) {
		return true
	}
	var httpErr events.HTTPError
	if errors.As(err, &httpErr) && httpErr.Resp != nil && httpErr.Resp.StatusCode == http.StatusUnauthorized {
		return true
	}
	return false
}

// isUnpairedErr: the pairing with the phone is gone and must be redone.
func isUnpairedErr(err error) bool {
	return errors.Is(err, events.ErrRequestedEntityNotFound) ||
		errors.Is(err, libgm.ErrPairingKeysRejected) ||
		errors.Is(err, libgm.ErrPairingPermissionDenied)
}

// toRPCError maps any error from a handler to a protocol error. The message is
// libgm's error text, which carries no cookies, tokens or message content.
func toRPCError(err error) *rpcError {
	var re *rpcError
	if errors.As(err, &re) {
		return re
	}
	switch {
	case errors.Is(err, libgm.ErrPhoneNotResponding):
		return newErr(codePhoneNotResponding, "the phone did not respond; open Google Messages on it and check its connection")
	case errors.Is(err, libgm.ErrConnectionClosed), errors.Is(err, libgm.ErrNoServerResponse), errors.Is(err, libgm.ErrClientIsNil):
		return newErr(codeNotConnected, err.Error())
	case isAuthExpiredErr(err):
		return newErr(codeAuthExpired, "Google rejected the sign-in; sign in to Google again")
	case isUnpairedErr(err):
		return newErr(codeNotPaired, "the pairing with the phone is gone; pair again")
	case errors.Is(err, context.DeadlineExceeded):
		return newErr(codePhoneNotResponding, "timed out waiting for Google Messages")
	case errors.Is(err, errHostRefused):
		return newErr(codeInternal, err.Error())
	default:
		return newErr(codeInternal, err.Error())
	}
}
