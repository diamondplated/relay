# Relay helper protocol

Relay is two programs in one signed app bundle:

- **Relay.app** (Swift): the window, the Keychain, notifications. It never speaks Google's protocol.
- **relay-core** (Go, `helper/`): wraps libgm (`go.mau.fi/mautrix-gmessages/pkg/libgm`), the
  reverse-engineered Google Messages for web protocol. It lives at
  `Relay.app/Contents/Helpers/relay-core` and is started by the app as a child process.

They talk over the helper's **stdin and stdout only**: one JSON object per line (UTF-8, `\n`
terminated, no pretty-printing). There is no socket, no port, no file. stderr carries the
helper's log, which the app keeps in memory for the diagnostics view and never writes to disk.

## Security rules the helper keeps

1. **Nothing on disk.** The helper never creates, writes or reads a file. Attachments arrive
   inline in `message.send` and downloaded media goes back inline. The session lives in memory;
   the app owns persistence (Keychain). The helper runs inside the app's sandbox (inherited), so
   it has network access and no file access anyway.
2. **No listeners.** No `net.Listen`, no HTTP server, no debug endpoints, no pprof.
3. **No secrets in the log.** Cookies, tachyon tokens, AES/HMAC keys, message text, phone numbers
   and names never go to stderr. Log level is `info` unless the app passes `"debug": true` in
   `start`, and even then the rules above hold (libgm's own trace logging stays off).
4. **Dies with the app.** EOF on stdin means the app is gone: disconnect and exit 0 within 2 s.
5. **Only Google.** The helper's HTTP client talks only to the hosts libgm uses
   by name: exactly `messages.google.com`, `instantmessaging-pa.googleapis.com` and
   `instantmessaging-pa.clients6.google.com`. Whole Google domains are not allowed, because they
   include storage and user-hosted content anyone can write to. Any other host, any IP address and
   anything but HTTPS is refused at the transport (custom `http.RoundTripper` and dialer check).

## Frames

Request (app → helper):

```json
{"id": 7, "method": "messages.list", "params": {"conversationID": "123", "count": 30}}
```

Response (helper → app), exactly one per request id:

```json
{"id": 7, "result": { ... }}
{"id": 7, "error": {"code": "phone_not_responding", "message": "human readable"}}
```

Event (helper → app, unsolicited, no id):

```json
{"event": "message", "data": { ... }}
```

Error codes: `bad_request`, `not_paired`, `not_connected`, `phone_not_responding`,
`auth_expired` (cookies or token rejected: the app must sign in to Google again),
`pairing_failed`, `incorrect_emoji`, `pairing_cancelled`, `pairing_timeout`, `no_phone_found`,
`not_found`, `internal`.

All timestamps are **milliseconds since the Unix epoch** (libgm gives microseconds: divide).
All binary blobs are **standard base64** strings. Every `cursor` is an opaque string (or null)
that the app hands back unchanged.

## Methods

### `start`
`{"session": "<base64>"|null, "debug": false}` → `{"state": "unpaired" | "connecting"}`

`session` is the exact string the helper last sent in a `session` event: standard base64 of the
libgm `AuthData` JSON. It is opaque to the app, so uint64 IDs inside it stay exact.
With a session the helper creates the client, `FetchConfig`, `Connect`, and reports progress
through `connection` events. Without one it waits for `pair.qr` or `pair.google`.

### `pair.qr` `{}` → `{}` immediately, then events
QR pairing, the default: no Google sign-in, so the session holds no Google cookies.

- `pair.qr` `{"url": "https://support.google.com/messages/?p=web_computer#?c=..."}`: draw it as a
  QR code. A new one follows every 30 seconds, six in all.
- `pair.done` `{}` / `pair.failed` as below (`pairing_timeout` after the sixth code).

Follows the bridge's QR login: `FetchConfig`, `StartLogin`, `RefreshPhoneRelay` every 30 s, and
on `PairCallback` disconnect, wait 2 s for the phone to store the pairing, then connect.

### `pair.google`
`{"cookies": {"SAPISID": "...", "SID": "...", ...}}` → `{}` immediately, then events:

- `pair.emoji` `{"emoji": "🦊"}`: show it; the user taps the same one on the phone.
- `pair.done` `{}`: followed by a `session` event and the normal connect flow.
- `pair.failed` `{"code": "...", "message": "..."}`

Uses `NewAuthData()`, `SetCookies`, `FetchConfig`, then `DoGaiaPairing` (or
`StartGaiaPairing`/`FinishGaiaPairing`). On `ErrHadMultipleDevices` the helper retries once with
`GaiaHackyDeviceSwitcher++`.

### `pair.cancel` `{}` → `{}`

### `cookies.update`
`{"cookies": {...}}` → `{}`. Replaces the session's Google cookies (after the app re-signs in
because of `auth_expired`) and reconnects without re-pairing.

### `unpair` `{}` → `{}`
`Unpair` (libgm picks the QR or Google-account path), disconnect, forget the client. Then emits `session` with `null`.

### `conversations.list`
`{"folder": "inbox"|"archive"|"spam_blocked", "count": 75, "cursor": <cursor|null>}` →
`{"conversations": [Conversation], "cursor": <cursor|null>}`

### `conversation.get` `{"conversationID": "..."}` → `{"conversation": Conversation}`

### `conversation.update`
`{"conversationID": "...", "action": "archive"|"unarchive"|"delete"|"mute"|"unmute"|"block"|"unblock"|"spam"|"rename", "name": "only for rename"}` → `{}`

### `conversation.start`
`{"numbers": ["+18165551234"], "groupName": null, "rcsGroup": false}` → `{"conversation": Conversation}`
(`GetOrCreateConversation`; for a group the helper first tries RCS when `rcsGroup` is true.)

### `messages.list`
`{"conversationID": "...", "count": 40, "cursor": <cursor|null>}` →
`{"messages": [Message], "cursor": <cursor|null>}`; messages newest last.

### `message.send`
```json
{"conversationID": "...", "tmpID": "tmp_<random>", "text": "hi", "replyToID": null,
 "attachments": [{"data": "<base64, at most 100 MB decoded>", "mime": "image/jpeg", "name": "photo.jpg"}],
 "forceSMS": false}
```
→ `{"messageID": "..."|null}`. The message then arrives as `message` events carrying the same
`tmpID` and moving through `sending` → `sent` → `delivered` → `read` (or `failed`). Each
attachment is a separate send when the conversation is SMS/MMS-only and libgm requires it.
SIM choice follows the conversation's own participant SIM (see `settings`).

### `message.react`
`{"messageID": "...", "emoji": "❤️", "action": "add"|"remove"|"switch"}` → `{}`

### `message.delete` `{"messageID": "..."}` → `{}`

### `message.markRead` `{"conversationID": "...", "messageID": "..."}` → `{}`

### `typing.set` `{"conversationID": "...", "typing": true}` → `{}`

### `media.download`
`{"mediaID": "...", "key": "<base64>", "mime": "image/jpeg"}` → `{"data": "<base64>", "mime": "..."}`
Decrypted in memory and returned inline. The app caches it in memory only.

### `media.fullSize` `{"messageID": "...", "actionMessageID": "..."}` → `{}` (the phone then
sends an updated `message` event whose media has the full-size `mediaID`).

### `avatars.get`
`{"participantIDs": ["..."]}` → `{"avatars": {"<participantID>": "<base64 image>"}}`

### `contacts.list` `{}` → `{"contacts": [Contact]}`
### `contacts.top` `{}` → `{"contacts": [Contact]}`

### `session.takeover` `{}` → `{}`
`SetActiveSession`: make this the active Messages-for-web session after a `browser_inactive`
alert (another browser took over).

### `status` `{}` → `{"paired": bool, "connected": bool, "phoneResponding": bool}`

## Events

- `connection` `{"state": "connecting"|"connected"|"reconnecting"|"disconnected", "error": null}`
- `ready` `{}`: initial sync done; the app should list conversations.
- `phone` `{"responding": true|false}`
- `alert` `{"kind": "browser_inactive"|"browser_active"|"mobile_battery_low"|"mobile_data_connection"|"mobile_wifi_connection"|"other", "raw": "ENUM_NAME"}`
- `logged_out` `{"reason": "..."}`: the pairing was revoked on the phone or by Google. The app
  wipes the Keychain item and shows sign-in.
- `auth_expired` `{}`: Google cookies rejected. The app shows sign-in, then sends
  `cookies.update`.
- `session` `{"session": "<base64>"|null}`: persist exactly this (or delete on null). Sent after
  pairing, after `AuthTokenRefreshed`, and whenever the marshalled AuthData changed (the helper
  checks every 60 s, because libgm rotates cookies silently via `UpdateCookiesFromResponse`).
- `conversation` `Conversation`: created or changed (new last message, unread, name, archive...).
- `message` `Message`: new or changed (status, reactions, media ready, deleted).
- `typing` `{"conversationID": "...", "participantID": "...", "typing": true}`
- `settings` `Settings`

## Types

```text
Conversation {
  id, name, isGroup, isRCS, unread (bool), unreadCount?,
  timestamp (ms of last activity), folder ("inbox"|"archive"|"spam_blocked"),
  muted (bool), readOnly (bool), pinned (bool),
  avatarColor ("#RRGGBB"), avatarParticipantID?,
  latestMessage { id, text, fromMe, timestamp, status, hasMedia, senderName? } | null,
  participants [Participant],
  selfParticipantID?
}
Participant { id, name, firstName?, number (formatted), e164?, isMe, avatarColor, avatarID? , isVisible }
Message {
  id, tmpID?, conversationID, participantID, fromMe, timestamp,
  status ("sending"|"sent"|"delivered"|"read"|"failed"|"received"|"deleted"),
  statusDetail? (failure reason text),
  text, subject?,
  media [Media], reactions [{ "emoji": "❤️", "participantIDs": ["..."], "mine": bool }],
  replyToID?, isSystem (bool, e.g. "X named the conversation"), isRCS (bool)
}
Media {
  id (part id), mediaID, key (base64), mime, name, size,
  width?, height?, thumbnailMediaID?, thumbnailKey?, isFullSize (bool)
}
Contact { id, name, number, avatarColor, participantID? }
Settings { sims [{ "slot": 1, "name": "Google Fi", "number": "...", "color": "#..." }], rcsEnabled, readReceipts, typingIndicators }
```

Fields the phone doesn't send are omitted or `null`; the app treats every optional field as
optional.
