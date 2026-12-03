// Relay Sign-in, on Messages for web: picks up the key Relay put in the
// address, takes it straight out of the address bar, and offers one button.
// The page itself never sees the key or the cookies; the button only asks
// this extension's background worker to do the sealing.
(() => {
  const match = /(?:^|[#&])relay=([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)/.exec(location.hash);
  if (match) history.replaceState(history.state, "", location.pathname + location.search);
  const ask = (message) => chrome.runtime.sendMessage(message).catch(() => ({ ok: false }));

  const ready = match ? ask({ type: "remember", token: match[1] }) : ask({ type: "pending" });
  ready.then((state) => {
    if (!state?.ok || !state.token) return;
    const show = () => banner(state.signedIn, state.code);
    if (document.body) show(); else addEventListener("DOMContentLoaded", show, { once: true });
  });

  function banner(signedIn, code) {
    const host = document.createElement("div");
    host.style.cssText = "all: initial; position: fixed; z-index: 2147483647; top: 16px; left: 50%; transform: translateX(-50%);";
    const root = host.attachShadow({ mode: "closed" });
    root.innerHTML = `
      <style>
        .card { font: 14px/1.4 -apple-system, BlinkMacSystemFont, sans-serif; color: #1d1d1f; background: #fff;
                border-radius: 14px; box-shadow: 0 8px 30px rgba(0,0,0,.18), 0 0 0 .5px rgba(0,0,0,.1);
                padding: 14px 16px; display: flex; gap: 14px; align-items: center; min-width: 380px; max-width: 520px; }
        .mark { width: 36px; height: 36px; border-radius: 9px; flex: none; display: grid; place-items: center;
                background: linear-gradient(#3b87ff, #1754db); color: #fff; font-size: 18px; }
        .text { flex: 1; }
        .title { font-weight: 600; }
        .detail { color: #6e6e73; font-size: 12.5px; }
        button { font: inherit; font-weight: 600; border: 0; border-radius: 8px; padding: 7px 14px; cursor: pointer; }
        .primary { background: #1a73e8; color: #fff; }
        .primary[disabled] { opacity: .6; cursor: default; }
        .quiet { background: transparent; color: #6e6e73; padding: 7px 8px; }
        .error { color: #c5221f; }
        @media (prefers-color-scheme: dark) {
          .card { background: #2c2c2e; color: #f5f5f7; box-shadow: 0 8px 30px rgba(0,0,0,.5), 0 0 0 .5px rgba(255,255,255,.12); }
          .detail, .quiet { color: #a1a1a6; }
        }
      </style>
      <div class="card" role="dialog" aria-label="Relay sign-in">
        <div class="mark" aria-hidden="true">✉︎</div>
        <div class="text">
          <div class="title"></div>
          <div class="detail"></div>
        </div>
        <button class="quiet" type="button">Not now</button>
        <button class="primary" type="button"></button>
      </div>`;
    const title = root.querySelector(".title");
    const detail = root.querySelector(".detail");
    const primary = root.querySelector(".primary");
    const quiet = root.querySelector(".quiet");

    const set = (t, d, button, error = false) => {
      title.textContent = t;
      detail.textContent = d;
      detail.classList.toggle("error", error);
      primary.textContent = button ?? "";
      primary.hidden = !button;
    };

    if (signedIn) {
      set(`Send this sign-in to Relay · ${code}`,
          `Send only if Relay shows ${code} too. It's sealed so only that Relay can open it.`, "Send to Relay");
      primary.onclick = async () => {
        primary.disabled = true;
        set("Sending…", "Chrome will ask to open Relay. Allow it.", "Send to Relay");
        const result = await ask({ type: "send" });
        primary.disabled = false;
        if (result?.ok) {
          set("Sent to Relay", "Switch back to Relay and tap the emoji on your phone.", null);
          quiet.textContent = "Close";
        } else {
          set("Couldn't send", result?.error ?? "Try again from Relay.", "Try Again", true);
        }
      };
    } else {
      set("Sign in to Google first", "Use your passkey. You'll come back here to send it to Relay.", "Sign In");
      primary.onclick = () => {
        location.href = "https://accounts.google.com/ServiceLogin?continue=" +
          encodeURIComponent("https://messages.google.com/web/authentication");
      };
    }
    quiet.onclick = () => {
      if (quiet.textContent === "Not now") ask({ type: "dismiss" });
      host.remove();
    };
    document.documentElement.appendChild(host);
  }
})();
