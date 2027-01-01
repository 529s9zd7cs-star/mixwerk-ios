import AuthenticationServices
import Network
import SafariServices
import UIKit
import UserNotifications
import WebKit

final class WebViewController: UIViewController {
    static let host = "crazyverkehr.floot.app"
    static let start = URL(string: "https://crazyverkehr.floot.app/")!
    static let loginScheme = "app.floot.ua6f35ba49bf546b396ee54e643991632"

    private(set) var web: WKWebView!
    let location = LocationService()
    lazy var trips = TripMonitor(location: location)
    private let speech = Speech()
    private let cover = UIView()
    private let offline = UIStackView()
    private let network = NWPathMonitor()
    private var loginSession: ASWebAuthenticationSession?
    private var failed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let paper = UIColor(named: "Papier")!
        view.backgroundColor = paper

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let script = try! String(contentsOf: Bundle.main.url(forResource: "bridge", withExtension: "js")!, encoding: .utf8)
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "oeffi")

        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = paper
        web.scrollView.backgroundColor = paper
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsBackForwardNavigationGestures = true
        web.allowsLinkPreview = false
        #if targetEnvironment(simulator)
        web.isInspectable = true
        #endif
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        // Oben unter der Statusleiste, unten bis zum Rand: Die Seite hält selbst Abstand zum Home-Balken.
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        buildOffline(paper)
        buildCover(paper)

        location.onLocation = { [weak self] l in
            guard UIApplication.shared.applicationState != .background else { return }
            self?.emit("pos", LocationService.json(l))
        }
        location.onDenied = { [weak self] in self?.emit("denied", [:]) }

        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emit("wake", [:])
                await self?.trips.tick()
            }
        }
        network.pathUpdateHandler = { [weak self] p in
            guard p.status == .satisfied else { return }
            DispatchQueue.main.async { if self?.failed == true { self?.load() } }
        }
        network.start(queue: .global(qos: .utility))
        load()
    }

    @objc func load() {
        failed = false
        offline.isHidden = true
        if let u = web.url, u.host == Self.host { web.load(URLRequest(url: u)) } else { web.load(URLRequest(url: Self.start)) }
    }

    private func emit(_ name: String, _ data: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: data), let s = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.__oeffi && window.__oeffi.\(name)(\(s)); undefined", completionHandler: nil)
    }

    // MARK: Startbild und Offline-Hinweis

    private func fill(_ v: UIView) {
        v.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: view.topAnchor), v.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor), v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func buildCover(_ paper: UIColor) {
        cover.backgroundColor = paper
        fill(cover)
        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(logo)
        NSLayoutConstraint.activate([logo.centerXAnchor.constraint(equalTo: cover.centerXAnchor), logo.centerYAnchor.constraint(equalTo: cover.centerYAnchor)])
    }

    private func uncover() {
        guard cover.superview != nil else { return }
        UIView.animate(withDuration: 0.25, animations: { self.cover.alpha = 0 }, completion: { _ in self.cover.removeFromSuperview() })
    }

    private func buildOffline(_ paper: UIColor) {
        let title = UILabel()
        title.text = "Keine Verbindung"
        title.font = .preferredFont(forTextStyle: .title2)
        let text = UILabel()
        text.text = "Der Öffi Planer braucht Internet für Routen und Echtzeitdaten. Sobald du wieder online bist, geht es automatisch weiter."
        text.font = .preferredFont(forTextStyle: .body)
        text.numberOfLines = 0
        text.textAlignment = .center
        var c = UIButton.Configuration.filled()
        c.title = "Erneut versuchen"
        c.baseBackgroundColor = UIColor(red: 0.914, green: 0.341, blue: 0.165, alpha: 1)
        let button = UIButton(configuration: c)
        button.addTarget(self, action: #selector(load), for: .touchUpInside)
        [title, text, button].forEach(offline.addArrangedSubview)
        offline.axis = .vertical
        offline.alignment = .center
        offline.spacing = 16
        offline.isHidden = true
        offline.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(offline)
        NSLayoutConstraint.activate([
            offline.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            offline.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            offline.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])
    }

    private func showOffline(_ error: Error) {
        let e = error as NSError
        // Abgebrochen (neue Seite) oder absichtlich umgeleitet: kein Fehler
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        failed = true
        web.isHidden = true
        offline.isHidden = false
        uncover()
    }

    private func openOutside(_ url: URL) {
        if url.scheme == "https" || url.scheme == "http" {
            present(SFSafariViewController(url: url), animated: true)
        } else if ["mailto", "tel"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Seitenwechsel

extension WebViewController: WKNavigationDelegate {
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url, a.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }
        if url.host == Self.host && url.scheme == "https" && a.targetFrame != nil || url.scheme == "about" { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if a.targetFrame == nil, url.host == Self.host { w.load(a.request) } else { openOutside(url) }
    }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        // Neue Seite: alles beenden, was die alte noch offen hatte. Mitteilungen einer Route laufen weiter.
        location.watch(false)
        speech.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        web.isHidden = false
        uncover()
        #if targetEnvironment(simulator)
        Probe.run(self)
        #endif
    }

    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { showOffline(e) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { showOffline(e) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { load() }
}

// MARK: - Fenster, Rückfragen, Kompass

extension WebViewController: WKUIDelegate {
    func webView(_ w: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == Self.host ? .grant : .deny)
    }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Abbrechen", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }
}

// MARK: - Anmeldung

extension WebViewController: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { view.window! }

    private func login(_ url: URL, reply: @escaping (Any?, String?) -> Void) {
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: Self.loginScheme) { [weak self] back, _ in
            self?.loginSession = nil
            let payload = back.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "payload" }?.value }
            reply(payload ?? "", nil)
        }
        s.presentationContextProvider = self
        loginSession = s
        if !s.start() {
            loginSession = nil
            reply("", nil)
        }
    }
}

// MARK: - Aufrufe aus bridge.js

extension WebViewController: WKScriptMessageHandlerWithReply {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler reply: @escaping (Any?, String?) -> Void) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == Self.host,
              let b = m.body as? [String: Any], let cmd = b["cmd"] as? String else { return reply(nil, "Nicht erlaubt") }
        let on = b["on"] as? Bool ?? false
        switch cmd {
        case "geoStatus":
            reply(location.status, nil)
        case "geoGet":
            let ms = { (k: String, d: Double) in (b[k] as? Double ?? d) / 1000 }
            location.get(maxAge: ms("maxAge", 0), timeout: ms("timeout", 60000)) { r in
                switch r {
                case .success(let l): reply(LocationService.json(l), nil)
                case .failure(let e): reply(["error": e.code, "text": e.text], nil)
                }
            }
        case "geoWatch":
            location.watch(on)
            reply(true, nil)
        case "speak":
            speech.speak(b["text"] as? String ?? "", lang: b["lang"] as? String ?? "de-AT", rate: Float(b["rate"] as? Double ?? 1))
            reply(true, nil)
        case "speakStop":
            speech.stop()
            reply(true, nil)
        case "vibrate":
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            reply(true, nil)
        case "awake":
            UIApplication.shared.isIdleTimerDisabled = on
            reply(true, nil)
        case "notifyStatus":
            UNUserNotificationCenter.current().getNotificationSettings { s in
                DispatchQueue.main.async { reply(Self.state(s.authorizationStatus), nil) }
            }
        case "notifyAsk":
            var options: UNAuthorizationOptions = [.alert, .sound]
            #if targetEnvironment(simulator)
            if Probe.on { options.insert(.provisional) }
            #endif
            UNUserNotificationCenter.current().requestAuthorization(options: options) { ok, _ in
                DispatchQueue.main.async { reply(ok ? "granted" : "denied", nil) }
            }
        case "trip":
            guard let t = b["trip"] as? [String: Any] else { return reply(nil, "Ungültige Route") }
            if t["action"] as? String == "stop" {
                Task { await trips.stop(t["tripId"] as? String ?? ""); reply(false, nil) }
                return
            }
            guard let d = try? JSONSerialization.data(withJSONObject: t), let trip = try? JSONDecoder().decode(TripMonitor.Trip.self, from: d) else {
                return reply(nil, "Ungültige Route")
            }
            Task { reply(await trips.start(trip), nil) }
        case "login":
            guard let u = (b["url"] as? String).flatMap(URL.init), u.host == Self.host else { return reply("", nil) }
            login(u, reply: reply)
        case "open":
            if let u = (b["url"] as? String).flatMap(URL.init) { openOutside(u) }
            reply(true, nil)
        default:
            reply(nil, "Unbekannt: \(cmd)")
        }
    }

    private static func state(_ s: UNAuthorizationStatus) -> String {
        switch s {
        case .authorized, .provisional, .ephemeral: return "granted"
        case .denied: return "denied"
        default: return "default"
        }
    }
}
