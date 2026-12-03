<p align="center"><img src="docs/social-preview.png" alt="Relay: Google Messages on your Mac. Nothing readable ever touches the disk." width="720"></p>

<p align="center">
  <a href="https://github.com/diamondplated/relay/actions/workflows/ci.yml"><img src="https://github.com/diamondplated/relay/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="License: AGPL-3.0"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26 or later">
</p>

# Relay

Text from your Android phone on your Mac. Relay is a native macOS app for
Google Messages, built to be safe to use on a computer someone else looks after.

| | |
|---|---|
| **On disk** | Nothing readable. Messages, media and contacts stay in memory; the pairing is sealed to this Mac's Secure Enclave |
| **On screen** | Touch ID lock once paired, again after sleep; windows left out of screenshots and screen sharing |
| **In notifications** | "New message", nothing more, unless you choose otherwise |
| **On the network** | Three Google hosts over HTTPS, from inside the App Sandbox |
| **Pairing** | Google's own sign-in, then an emoji tap on your phone; the sign-in is never written to disk |

![A conversation](docs/screens/conversation.png)

Relay is not made by or affiliated with Google. It talks to your phone the same way
messages.google.com does, through the unofficial [libgm](https://github.com/mautrix/gmessages)
library. See [the risks](#the-risks) before you use it.

## Features

- Conversations, groups, replies, reactions, typing indicators, read receipts
- Photos, videos, voice notes and files: send by drag, paste or picker; view, play and save
- Search across conversations and loaded messages
- Archive, spam and block, delete, rename RCS groups, new conversations from contacts
- Notifications (detail is your choice), Dock badge, keyboard shortcuts throughout
- Light and dark appearance

## Private by design

- **Nothing readable on disk.** Messages, pictures and media live in memory only;
  videos and voice notes play from memory. The pairing is kept in the Keychain,
  sealed to a key in this Mac's Secure Enclave, so a backup or a copied disk can't
  open it.
- **Locked with Touch ID.** Once a phone is paired, Relay is locked when it opens and
  locks again when the Mac sleeps or the screen locks. While locked it shows nothing and
  sends no read receipts. (Before pairing there's nothing to protect, so it doesn't ask.)
- **Quiet notifications.** By default they say only "New message". (Banners are drawn by
  macOS, so if you choose to show names or text, screen capture can see them.)
- **Hidden from screen sharing.** Relay asks macOS to keep its windows out of
  screenshots, recordings and shared screens.
- **Talks only to Google.** The helper reaches only the three Google hosts Messages for
  web uses, over HTTPS, inside the App Sandbox.

The details, and what no app can protect against, are in [SECURITY.md](SECURITY.md).

## Pairing

![Pairing](docs/screens/pairing.png)

1. Open Relay and choose **Sign in with Google**. Google's own sign-in page opens inside
   the window; use the account Google Messages uses on your phone. macOS lets only web
   browsers use passkeys, so Relay tells Google passkeys aren't available and Google
   offers a tap on your phone or your password instead.
2. Relay shows an emoji. Google Messages on your phone asks which one; tap it.

**Prefer your passkey?** Choose **Use Chrome instead**. Relay opens Messages for web in
Chrome, where passkeys work. Sign in there, then click **Send to Relay** in the Relay
Sign-in extension's banner. The sign-in comes back sealed to a one-time key that only the
waiting Relay holds. Adding the extension is a one-time step: see
[browser/chrome](browser/chrome/README.md).

If pairing fails after you've signed in, **Try Again** goes back the way you signed in.
In Relay's own page it goes straight back to the emoji without asking for your password
again. That sign-in is held in memory only, and dropped
as soon as the phone is paired, you go back, you switch to a QR code, or the failure was
one a retry can't fix (such as the wrong Google account). It never outlives Relay.

Google has removed QR pairing in the US and is removing it elsewhere. Where your phone
still has **Device pairing → QR code scanner** in Google Messages, **Pair with a QR code
instead** works too and keeps no Google cookies. Scan it from inside Google Messages:
a phone's camera only sees a link to Google's help page.

## Building

Relay needs macOS 26 on Apple silicon, Xcode 26 (Swift 6.2) and Go 1.26 or newer.

```bash
./build-app.sh            # builds dist/Relay.app
./build-app.sh --install  # also copies it to /Applications
```

By default the bundle is signed ad hoc, so it runs on the Mac that built it. To sign
with your own certificate, set `RELAY_SIGNING_IDENTITY` (or put the identity in a
`.signing-identity` file, which is git-ignored). The Keychain asks before a build
signed differently may read an existing pairing.

Checks:

```bash
swift test --package-path App                     # the app's logic
go -C helper test -race ./...                     # the helper
dist/Relay.app/Contents/MacOS/Relay --self-test   # sealing, sandbox, helper, playback
dist/Relay.app/Contents/MacOS/Relay --demo        # made-up people, no phone needed
```

## How it's put together

- `App/` is the SwiftUI app. `RelayCore` holds the state, the helper protocol and the
  sealed Keychain store; `Relay` holds the interface.
- `helper/` is `relay-core`, a small Go program around libgm. The app runs it inside
  its own sandbox and talks to it over stdin and stdout only; see
  [docs/PROTOCOL.md](docs/PROTOCOL.md).
- `build-app.sh` builds both, signs the helper and then the app with the hardened
  runtime and App Sandbox, and verifies the result.

## The risks

- **libgm is reverse-engineered.** Google can change Messages for web and break Relay
  at any time.
- **Google's terms.** Google forbids using its undocumented APIs. Using Relay could put
  the Google account at risk, however unlikely; that is your call.
- **Your employer's rules.** Relay keeps your messages off the disk and asks macOS to
  keep its windows out of screenshots, but it can't make running it allowed. Check before
  you install it on a work computer.

## License

Relay is free software under the [GNU Affero General Public License v3](LICENSE),
the same license as libgm, which it is built on. Third-party licences are listed in
[NOTICE.md](NOTICE.md).
