# Relay

A private Mac app for texting from your Android phone, through Google Messages.
Built for one person's Mac; not published anywhere.

![A conversation](docs/screens/conversation.png)
![A group](docs/screens/group.png)

## Using it

1. Open Relay and choose **Sign in with Google**. Google's own sign-in page opens
   in a private window that can only go to Google.
2. Your phone shows an emoji. Tap the matching one in Google Messages.
3. Your conversations appear. Leave the phone on and connected; Relay talks to it
   the same way messages.google.com does.

## What it keeps, and where

- **Your Google session:** one item in your login Keychain, never synced to
  iCloud, sealed with a key that lives in this Mac's Secure Enclave. A copy in a
  backup or on another Mac can't be opened; you'd sign in again there.
- **Messages, photos, contacts:** in memory only. Quitting Relay forgets them.
- **Videos and voice notes you play:** a temporary file inside Relay's sandbox,
  deleted when the player closes and again at every launch.
- **Settings and the list of muted chats:** Relay's own preferences.

Relay locks with Touch ID (on by default) and locks again when the Mac sleeps,
the screen locks or the screensaver starts. Notifications show only who wrote,
not what, unless you turn previews on.

## How it's built

- `App/`: the SwiftUI app (macOS 26). `RelayCore` holds the model, the helper
  protocol and the Keychain; `Relay` holds the interface.
- `helper/`: `relay-core`, a small Go program built on
  [libgm](https://github.com/mautrix/gmessages) that speaks Google Messages'
  web protocol. It runs inside the app's sandbox and talks to the app only over
  its own stdin and stdout (`docs/PROTOCOL.md`). It can reach only the three
  Google hosts Messages for web uses, over HTTPS; everything else, IP addresses
  and proxies included, is refused (and named in Settings → Diagnostics).
- `build-app.sh [--install]` builds both, signs the helper and then the app with
  hardened runtime and the App Sandbox, verifies the signature, and with
  `--install` copies it to /Applications.

Tests: `cd App && swift test` and `cd helper && go test ./...`.
Look without a phone: `Relay.app/Contents/MacOS/Relay --demo` (made-up people).
Check the installed build: `Relay.app/Contents/MacOS/Relay --self-test`.

## Known limits

- libgm is unofficial and reverse-engineered. Google says use of its undocumented
  APIs breaks its terms, so this carries some risk to the Google account.
- libgm is AGPL-3.0, so this repository stays private.
- Mute is kept on this Mac only; Google Messages for web has no mute to sync.
- Archive and unarchive follow libgm's best guess and haven't been checked
  against a real phone yet.
