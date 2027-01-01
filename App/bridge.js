// Verbindet die Web-App mit dem iPhone. Läuft vor dem Code der Seite und ersetzt Browser-Funktionen,
// die es in einer App nicht oder nur eingeschränkt gibt. Aussehen und Ablauf der Seite bleiben unverändert.
(() => {
  "use strict";
  if (location.hostname !== "crazyverkehr.floot.app" || window.top !== window || window.__oeffi) return;
  const call = (cmd, args) => window.webkit.messageHandlers.oeffi.postMessage(Object.assign({ cmd }, args || {}));
  const quiet = (p) => p.catch(() => undefined);
  const def = (o, k, value) => {
    try {
      Object.defineProperty(o, k, { value, configurable: true, writable: true });
    } catch (e) {
      console.warn("Nicht ersetzbar:", k, e);
    }
  };

  /* Volle Fläche: erst damit kennt die Seite den Abstand zum Home-Balken */
  const viewport = () => {
    const m = document.querySelector('meta[name="viewport"]');
    if (!m) return false;
    if (!m.content.includes("viewport-fit")) m.content += ",viewport-fit=cover";
    return true;
  };
  if (!viewport()) {
    const mo = new MutationObserver(() => viewport() && mo.disconnect());
    mo.observe(document, { childList: true, subtree: true });
  }

  /* Standort */
  const watches = new Map();
  let nextWatch = 1;
  const position = (c) => ({ coords: c, timestamp: c.timestamp });
  const geoError = (code, message) => ({ code, message, PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 });
  def(navigator, "geolocation", {
    getCurrentPosition(ok, fail, o) {
      const opt = o || {};
      const t = Number.isFinite(opt.timeout) ? opt.timeout : 60000;
      call("geoGet", { maxAge: Number.isFinite(opt.maximumAge) ? opt.maximumAge : 0, timeout: t }).then(
        (r) => (r.error ? fail && fail(geoError(r.error, r.text)) : ok(position(r))),
        () => fail && fail(geoError(2, "Standort nicht verfügbar")),
      );
    },
    watchPosition(ok, fail) {
      const id = nextWatch++;
      watches.set(id, { ok, fail });
      quiet(call("geoWatch", { on: true }));
      return id;
    },
    clearWatch(id) {
      if (watches.delete(id) && watches.size === 0) quiet(call("geoWatch", { on: false }));
    },
  });
  const realQuery = navigator.permissions && navigator.permissions.query.bind(navigator.permissions);
  def(navigator, "permissions", {
    query(d) {
      if (d && d.name === "geolocation") return call("geoStatus").then((state) => ({ state, name: d.name, onchange: null, addEventListener() {}, removeEventListener() {} }));
      return realQuery ? realQuery(d) : Promise.reject(new TypeError("Nicht unterstützt"));
    },
  });

  /* Sprachansagen, Vibration, Bildschirm wach halten */
  def(window, "speechSynthesis", {
    speaking: false,
    pending: false,
    paused: false,
    onvoiceschanged: null,
    speak(u) {
      if (u.text.trim() && u.volume > 0) quiet(call("speak", { text: u.text, lang: u.lang || "de-AT", rate: u.rate || 1 }));
    },
    cancel: () => void quiet(call("speakStop")),
    pause() {},
    resume() {},
    getVoices: () => [],
    addEventListener() {},
    removeEventListener() {},
  });
  def(navigator, "vibrate", () => {
    quiet(call("vibrate"));
    return true;
  });
  let locks = 0;
  def(navigator, "wakeLock", {
    async request() {
      locks++;
      await call("awake", { on: true });
      const lock = {
        type: "screen",
        released: false,
        async release() {
          if (lock.released) return;
          lock.released = true;
          if (--locks === 0) await call("awake", { on: false });
        },
        addEventListener() {},
        removeEventListener() {},
      };
      return lock;
    },
  });

  /* Mitteilungen: die Seite meldet sich wie gewohnt an, geplant wird am iPhone */
  const forgetPush = () => {
    try {
      ["oeffiplaner.pushSub", "floot-push-opt-in", "floot-push-identity"].forEach((k) => localStorage.removeItem(k));
    } catch {
      // Speicher nicht verfügbar
    }
  };
  const Notif = function () {};
  Notif.permission = "default";
  Notif.requestPermission = async () => (Notif.permission = await call("notifyAsk"));
  def(window, "Notification", Notif);
  def(window, "PushManager", function () {});
  let sub = null;
  const makeSub = () => ({
    endpoint: "ios-app",
    options: {},
    toJSON: () => ({ endpoint: "ios-app", keys: {} }),
    unsubscribe: async () => {
      sub = null;
      return true;
    },
  });
  const registration = {
    scope: "/floot-push-sdk/",
    pushManager: { getSubscription: async () => sub, subscribe: async () => (sub = makeSub()) },
    addEventListener() {},
    removeEventListener() {},
  };
  def(navigator, "serviceWorker", {
    controller: null,
    ready: Promise.resolve(registration),
    register: async () => registration,
    getRegistration: async () => registration,
    getRegistrations: async () => [registration],
    addEventListener() {},
    removeEventListener() {},
    startMessages() {},
  });
  const syncNotif = () =>
    quiet(
      call("notifyStatus").then((s) => {
        Notif.permission = s;
        if (s !== "granted") forgetPush();
      }),
    );
  syncNotif();

  const realFetch = window.fetch.bind(window);
  def(window, "fetch", async (input, init) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.href : null;
    if (url && new URL(url, location.href).pathname === "/_api/trip" && init && typeof init.body === "string") {
      const trip = JSON.parse(init.body).json;
      const scheduled = await call("trip", { trip });
      return new Response(JSON.stringify({ json: { ok: true, scheduled } }), { status: 200, headers: { "Content-Type": "application/json" } });
    }
    return realFetch(input, init);
  });

  /* Anmeldung mit Google: im sicheren Anmeldefenster von iOS */
  def(window, "open", (href) => {
    const url = new URL(href, location.href);
    if (url.origin !== location.origin || url.pathname !== "/_api/auth/oauth_authorize") {
      quiet(call("open", { url: url.href }));
      return null;
    }
    const popup = { closed: false, close: () => void (popup.closed = true), focus() {}, postMessage() {} };
    call("login", { url: url.href }).then(
      (payload) => {
        if (!payload) return popup.close();
        const bin = atob(payload.replace(/-/g, "+").replace(/_/g, "/"));
        const data = JSON.parse(new TextDecoder().decode(Uint8Array.from(bin, (c) => c.charCodeAt(0))));
        window.dispatchEvent(new MessageEvent("message", { data, origin: location.origin }));
      },
      () => popup.close(),
    );
    return popup;
  });

  /* Der Hinweis „Zum Home-Bildschirm“ gilt nur im Browser */
  const fixHint = (n) => {
    if (n.nodeType !== 1 || !n.textContent.includes("Zum Home-Bildschirm")) return;
    const w = document.createTreeWalker(n, NodeFilter.SHOW_TEXT);
    while (w.nextNode())
      if (w.currentNode.data.includes("Zum Home-Bildschirm")) w.currentNode.data = "Erlaube sie in den iPhone-Einstellungen unter „Öffi Planer“.";
  };
  document.addEventListener("DOMContentLoaded", () => {
    new MutationObserver((l) => l.forEach((m) => m.addedNodes.forEach(fixHint))).observe(document.body, { childList: true, subtree: true });
  });

  window.__oeffi = {
    pos: (c) => watches.forEach((w) => w.ok(position(c))),
    denied: () => watches.forEach((w) => w.fail && w.fail(geoError(1, "Standort nicht freigegeben"))),
    wake: syncNotif,
  };
})();
