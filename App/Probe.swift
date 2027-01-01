#if targetEnvironment(simulator)
import UIKit
import UserNotifications
import WebKit

/// Probelauf im Simulator (nur beim automatischen Bau, nicht in der fertigen App).
enum Probe {
    static let on = ProcessInfo.processInfo.environment["OEFFI_PROBE"] == "1"
    private static var step = 0
    private static let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    private static let seed = """
    const p = (name, lat, lon) => ({ stopId: null, name, lat, lon });
    localStorage.setItem("taktwerk.recent.v1", JSON.stringify([{ from: p("Stephansplatz", 48.2085, 16.3721), to: p("Schloss Schönbrunn", 48.1858, 16.3122) }]));
    location.reload();
    """
    private static let checks = """
    const until = async (f, ms) => { const e = Date.now() + ms; while (Date.now() < e) { const r = f(); if (r) return r; await new Promise((d) => setTimeout(d, 200)); } return null; };
    const btn = (t) => [...document.querySelectorAll("button")].find((b) => (b.getAttribute("aria-label") || b.textContent).includes(t));
    const r = {};
    if (step === "start") {
      r.titel = document.title;
      r.viewport = document.querySelector('meta[name="viewport"]').content;
      r.ansagen = Object.hasOwn(window, "speechSynthesis") && window.speechSynthesis.getVoices().length === 0;
      r.standortRecht = (await navigator.permissions.query({ name: "geolocation" })).state;
      r.standort = await new Promise((d) => navigator.geolocation.getCurrentPosition((p) => d([p.coords.latitude, p.coords.longitude]), (e) => d(e.message), { timeout: 20000 }));
      r.reiter = [...document.querySelectorAll("nav button")].map((b) => b.textContent);
      const probe = document.createElement("div"); probe.style.cssText = "position:fixed;height:env(safe-area-inset-bottom)"; document.body.append(probe);
      r.abstandUnten = probe.offsetHeight; probe.remove();
    } else if (["Abfahrten", "Gemerkt", "Störungen", "Verlauf"].includes(step)) {
      [...document.querySelectorAll("nav button")].find((b) => b.textContent.includes(step)).click();
      await new Promise((d) => setTimeout(d, 4000));
      r.text = document.querySelector("main").innerText.slice(0, 300);
    } else if (step === "suche") {
      [...document.querySelectorAll("nav button")][0].click();
      (await until(() => btn("Stephansplatz"), 10000)).click();
      r.gefunden = !!(await until(() => btn("Route starten"), 45000));
      r.fehler = r.gefunden ? null : document.querySelector("main").innerText.slice(-600);
      const b = btn("Route starten"); if (b) b.scrollIntoView({ block: "center" });
    } else if (step === "route") {
      const all = [...document.querySelectorAll("button")].filter((b) => b.textContent.includes("Route starten"));
      all[all.length - 1].click();
      const bell = await until(() => btn("Mitteilungen für diese Route an"), 15000);
      r.glocke = !!bell; if (bell) bell.click();
      r.mitteilungenAn = !!(await until(() => btn("Mitteilungen für diese Route aus"), 20000));
      await new Promise((d) => setTimeout(d, 5000));
      r.text = document.querySelector('[role="dialog"]')?.innerText.slice(0, 400);
    }
    return r;
    """

    static func run(_ vc: WebViewController) {
        guard on else { return }
        step += 1
        if step == 1 { vc.web.evaluateJavaScript(seed + "; undefined"); return }
        guard step == 2 else { return }
        Task { @MainActor in
            var out: [String: Any] = [:]
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            for (i, s) in ["start", "Abfahrten", "Gemerkt", "Störungen", "Verlauf", "suche", "route"].enumerated() {
                do { out[s] = try await vc.web.callAsyncJavaScript(checks, arguments: ["step": s], in: nil, contentWorld: .page) ?? "leer" }
                catch { out[s] = "FEHLER: \((error as NSError).userInfo)" }
                try? await Task.sleep(nanoseconds: 700_000_000)
                let png = UIGraphicsImageRenderer(bounds: vc.view.bounds).pngData { _ in vc.view.drawHierarchy(in: vc.view.bounds, afterScreenUpdates: true) }
                try? png.write(to: dir.appendingPathComponent("\(i)-\(s).png"))
            }
            let pending = await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix("trip-") }
            out["geplant"] = pending.map { "\($0.content.title) | \($0.content.body) | in \(Int(($0.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval ?? 0)) s" }
            out["bildschirmWach"] = UIApplication.shared.isIdleTimerDisabled
            let d = try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
            try? d.write(to: dir.appendingPathComponent("probe.json"))
        }
    }
}
#endif
