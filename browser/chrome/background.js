// Relay Sign-in: seals this browser's Google Messages sign-in to the key the
// waiting Relay app put in the page's address, and hands it to Relay through
// a relay:// link. It keeps nothing but that pending key, in session storage,
// for ten minutes at most, and sends nothing anywhere but Relay and Google.

const TTL_MS = 10 * 60 * 1000;
const MESSAGES = "https://messages.google.com/web/";
const LIST_ACCOUNTS = "https://accounts.google.com/ListAccounts?gpsia=1&source=ChromiumBrowser&json=standard";
const TOKEN = /^[A-Za-z0-9_-]{87}\.[A-Za-z0-9_-]{22}$/;
const REQUIRED = ["SID", "HSID", "SSID", "APISID", "SAPISID", "OSID"];
// Exactly what Messages for web's sign-in uses, and nothing else from the jar.
const WANTED = new Set([...REQUIRED, "__Secure-1PSIDTS"]);
const CODE_LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const INFO = new TextEncoder().encode("relay browser handoff v1");

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  handle(message, sender).then(reply, (error) => reply({ ok: false, error: String(error?.message ?? error) }));
  return true;
});

async function handle(message, sender) {
  // Only this extension's own script, in a tab on Messages for web.
  if (sender.id !== chrome.runtime.id || !sender.tab || !sender.url?.startsWith("https://messages.google.com/")) {
    throw new Error("Not from Messages for web.");
  }
  switch (message?.type) {
    case "remember":
      if (!TOKEN.test(message.token ?? "")) throw new Error("That Relay link is malformed.");
      await chrome.storage.session.set({ pending: { token: message.token, at: Date.now() } });
      return { ok: true, token: true, code: await code(message.token), signedIn: await signedIn() };
    case "pending": {
      const token = await pendingToken();
      return { ok: true, token: Boolean(token), code: token ? await code(token) : null,
               signedIn: token ? await signedIn() : false };
    }
    case "dismiss":
      await chrome.storage.session.remove("pending");
      return { ok: true };
    case "send":
      return send(sender.tab.id);
    default:
      throw new Error("Unknown request.");
  }
}

async function pendingToken() {
  const { pending } = await chrome.storage.session.get("pending");
  if (!pending || Date.now() - pending.at > TTL_MS || !TOKEN.test(pending.token)) {
    await chrome.storage.session.remove("pending");
    return null;
  }
  return pending.token;
}

async function messagesCookies() {
  // What Chrome would send to Messages for web: for a repeated name, the
  // cookie with the most specific domain wins, as messages.google.com sees it.
  const all = await chrome.cookies.getAll({ url: MESSAGES });
  const byName = new Map();
  for (const cookie of all.sort((a, b) => a.domain.replace(/^\./, "").length - b.domain.replace(/^\./, "").length)) {
    if (WANTED.has(cookie.name)) byName.set(cookie.name, cookie.value);
  }
  return byName;
}

// The same four letters Relay shows beside its Chrome step (BrowserHandoff.code).
async function code(token) {
  const id = token.split(".")[1];
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(id)));
  return Array.from(digest.slice(0, 4), (byte) => CODE_LETTERS[byte % CODE_LETTERS.length]).join("");
}

async function signedIn() {
  return (await messagesCookies()).has("SAPISID");
}

async function account() {
  try {
    const response = await fetch(LIST_ACCOUNTS, { credentials: "include", cache: "no-store" });
    if (!response.ok) return null;
    const list = JSON.parse(await response.text());
    const email = list?.[1]?.[0]?.[3];
    return typeof email === "string" && email.includes("@") ? email : null;
  } catch {
    return null;
  }
}

async function send(tabId) {
  const token = await pendingToken();
  if (!token) throw new Error("Relay isn't waiting any more. Start again from Relay.");
  const cookies = await messagesCookies();
  const missing = REQUIRED.filter((name) => !cookies.has(name));
  if (missing.includes("SAPISID")) throw new Error("Sign in to Google first.");
  if (missing.length) throw new Error("Reload this page once, then send again.");
  const [publicPart, id] = token.split(".");
  const plaintext = new TextEncoder().encode(JSON.stringify({
    id,
    cookies: Object.fromEntries(cookies),
    account: await account(),
  }));
  const box = await seal(unbase64url(publicPart), id, plaintext);
  await chrome.storage.session.remove("pending");
  // Chrome asks before opening Relay; the link carries only sealed bytes.
  await chrome.tabs.update(tabId, { url: `relay://pair?id=${id}&box=${box}` });
  return { ok: true };
}

// ECDH P-256 with a one-time key, HKDF-SHA256, AES-256-GCM with the handoff id
// as associated data: the same construction BrowserHandoff.open undoes.
async function seal(recipientRaw, id, plaintext) {
  const curve = { name: "ECDH", namedCurve: "P-256" };
  const recipient = await crypto.subtle.importKey("raw", recipientRaw, curve, false, []);
  const ephemeral = await crypto.subtle.generateKey(curve, false, ["deriveBits"]);
  const ephemeralRaw = new Uint8Array(await crypto.subtle.exportKey("raw", ephemeral.publicKey));
  const secret = await crypto.subtle.deriveBits({ name: "ECDH", public: recipient }, ephemeral.privateKey, 256);
  const hkdf = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveKey"]);
  const salt = new Uint8Array([...ephemeralRaw, ...recipientRaw]);
  const key = await crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt, info: INFO }, hkdf,
    { name: "AES-GCM", length: 256 }, false, ["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: new TextEncoder().encode(id) },
    key, plaintext);
  return [ephemeralRaw, iv, new Uint8Array(sealed)].map(base64url).join(".");
}

function base64url(bytes) {
  let text = "";
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function unbase64url(text) {
  const padded = text.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((text.length + 3) % 4);
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
}

export { seal, code, base64url, unbase64url };
