# Relay Sign-in for Chrome

Lets you sign in to Google in Chrome, where your passkey works, and hand that sign-in to
Relay, instead of typing a password into Relay's own sign-in page.

## Adding it (once)

1. In Chrome, open `chrome://extensions` and turn on **Developer mode**.
2. Drag this folder onto that page. In Relay, the Chrome step's **Show the Extension in
   Finder** button reveals the copy inside the app.

## What happens

1. Relay makes a one-time key pair in memory and opens
   `https://messages.google.com/web/authentication#relay=<public key>.<id>` in Chrome.
   The part after `#` never reaches a server.
2. On that page, this extension takes the key out of the address bar at once and keeps it
   in Chrome's session storage, so it survives signing in. After ten minutes it is
   refused and deleted the next time the extension looks; quitting Chrome deletes it too.
3. The banner shows a four-letter code worked out from the attempt's id. Relay shows the
   same code. If they differ, something else put its key in the page, so don't send.
4. When you click **Send to Relay**, the background worker reads the seven cookies Messages
   for web's sign-in uses (`SID`, `HSID`, `SSID`, `APISID`, `SAPISID`, `OSID`,
   `__Secure-1PSIDTS`), as Chrome would send them to `messages.google.com`, and asks
   Google which account they belong to. It seals
   both to Relay's key (ECDH P-256 with a one-time key, HKDF-SHA256, AES-256-GCM with the
   id as associated data) and opens `relay://pair?id=…&box=…`. Chrome asks before
   opening Relay.
5. Relay opens the box with its key, forgets the key, and pairs with your phone. Relay
   also gives up on an attempt after ten minutes.

## What it can touch

- **Permissions:** `cookies` and `storage`, and the hosts `messages.google.com` (to read
  the cookies and show the button) and `accounts.google.com` (to ask which account is
  signed in).
- **Where things go:** nothing is sent anywhere but Google and the `relay://` link. Any app
  that registered that scheme would get only sealed bytes. The page never sees the key or
  the cookies; its script can only ask the worker to send.
- **What the key doesn't prove:** the key and id travel in a web address, so Chrome's
  history may hold them. Someone who read them could seal their *own* Google sign-in to
  Relay while it waits, so that Relay pairs with their account. That needs a way to open
  links on your Mac, only works for the ten minutes Relay waits, and shows their account
  and their phone's emoji, not yours.
- **What can go wrong:** a link meant for another Relay, a stale attempt, or a tampered
  box fails to open, and Relay keeps waiting.
