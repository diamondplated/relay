# Security

Relay is meant to be safe to run on a computer someone else administers, such as a
work laptop. This page says what it protects, how, and where the limits are.

## Reporting a problem

Please report vulnerabilities privately through GitHub's
**Report a vulnerability** button on this repository's Security tab, not in a public
issue.

## What Relay keeps on disk

| What | Where | Readable by an administrator? |
|---|---|---|
| The pairing with your phone (libgm's session, including Google cookies if you used Google sign-in) | One login-Keychain item, sealed with ECIES (P-256, HKDF-SHA256, AES-256-GCM) to a key that lives in this Mac's Secure Enclave | Not from the file: it's ciphertext, and the key can't leave the Secure Enclave, so a backup, a copied disk or another Mac can't open it. See Limits for code running as you on this Mac |
| Muted conversations (conversation IDs only) | A second Keychain item, sealed the same way | No |
| The Google account's email | A third Keychain item, sealed the same way | No |
| Settings (lock on/off, notification detail, Return-to-send) | Relay's preferences file | Yes, but they hold no message content |
| Messages, contacts, pictures, videos, voice notes, drafts | Memory only | Nothing on disk to read |

On a Mac without a Secure Enclave (a virtual machine, for one) the Keychain items are
stored unsealed; Settings → Privacy shows which applies.

Videos and voice notes play straight from memory through an `AVAssetResourceLoader`;
no temporary file is written, and `Relay --self-test` checks that. Window restoration is
off, so AppKit never saves a snapshot of the window. Nothing is sent to the system log.

## What leaves the Mac

The bundled helper (`relay-core`, Go) speaks Google Messages for web's protocol through
[libgm](https://github.com/mautrix/gmessages). It may connect only to
`messages.google.com`, `instantmessaging-pa.googleapis.com` and
`instantmessaging-pa.clients6.google.com`, over HTTPS. The check runs on every request,
redirects included, and again when a connection is dialled. IP addresses, proxies and
plain HTTP are refused. Messages are end-to-end encrypted between Relay and your phone
by Google Messages' own web protocol.

## Other protections

- **App Sandbox and hardened runtime.** The helper inherits the app's sandbox and can't
  reach files outside it. Entitlements: outgoing network, and files you pick yourself.
- **Lock.** Touch ID or your password, on by default once a phone is paired, again
  after sleep, screen lock or screensaver. While locked nothing is drawn, read receipts aren't sent, menu actions and
  Settings are unavailable, and delivered notifications are removed. Turning the lock off
  needs Touch ID or your password first.
- **Notifications.** By default they say only "New message". macOS stores delivered
  notifications in its own database, so who wrote and what appear there only if you ask
  for them in Settings. Banners are drawn by macOS, not by Relay, so the screen-capture
  setting below doesn't cover them.
- **A QR pairing never holds Google cookies.** If Google rejects it, Relay asks for a new
  QR code rather than a Google sign-in. (Google has removed QR pairing in the US.)
- **Screen capture.** Relay asks macOS to leave its windows out of screenshots,
  recordings and screen sharing (`NSWindow.sharingType = .none`). Most tools honour it,
  but macOS doesn't guarantee that every capture method will.
- **Pairing.** Google sign-in is the default, because Google no longer offers QR pairing
  in the US. It runs in a private web view that keeps nothing on disk and whose frames can
  load only Google pages over HTTPS. Its cookies go into the sealed Keychain item and
  nowhere else. Until the phone is paired, the web view's in-memory cookie jar is kept so
  a failed attempt (a timeout, the wrong emoji) can be retried without typing the password
  again. It is emptied once pairing succeeds, when you go back or switch to QR, and after a
  failure a retry can't fix, such as the wrong account. It never outlives Relay. QR pairing, where Google still offers it, never asks
  for your Google password and stores no Google cookies.
- **Signing in with Chrome.** For passkeys, Relay can take the sign-in from Chrome instead.
  It makes a one-time P-256 key pair in memory and opens Messages for web with the public
  half in the address's fragment, which never reaches a server. The Relay Sign-in
  extension seals the cookies Chrome would send to `messages.google.com`, plus the
  account's email, to that key (ECDH with a one-time key, HKDF-SHA256, AES-256-GCM, with
  the attempt's id as associated data), and hands the result to Relay through a
  `relay://` link. The link carries only sealed bytes. Relay refuses anything not sealed
  to the attempt it is waiting on, forgets the key once it opens one, and gives up after
  ten minutes. Junk links don't bring Relay forward. Relay and the extension's banner show
  the same four-letter code, so a page that swapped in its own key shows a different one.
  Only the seven cookies the sign-in uses are sent. The public key travels in a web
  address, so it isn't secret. Someone who read it from Chrome's history could seal their
  own sign-in to Relay while it waits, and Relay would then pair with their account, not
  read yours. The extension
  asks only for `cookies` and `storage` on `messages.google.com` and
  `accounts.google.com`. The pending key stays in Chrome's session storage for ten
  minutes at most, and the page's own scripts never see the key or the cookies.
- **The account's email** is kept so the next sign-in can skip typing it. It is a third
  Keychain item, sealed like the pairing, and deleted on sign-out.

## Limits

- **Code running as you on this Mac is inside the boundary.** An administrator with
  root, or malware running as you, can read Relay's memory while it runs, and can ask
  this Mac's Secure Enclave to open the sealed pairing just as Relay does. Sealing
  protects against copies of the disk, backups and other machines, not against someone
  who already controls the logged-in Mac.
- **The keyboard learns what you type.** macOS keeps on-device typing data
  (autocorrect, predictive text) for every text field. Turn those off in System Settings
  → Keyboard if that matters to you.
- **Saving an attachment** writes it where you choose; that copy is yours to protect.
- **Copying** puts text or a picture on the clipboard, which other apps can read.
- **libgm is unofficial.** It's reverse-engineered, and Google's terms forbid using
  undocumented Google APIs. Google could change or block it at any time, or act against the
  account that uses it.
