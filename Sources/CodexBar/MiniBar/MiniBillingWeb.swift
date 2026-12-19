import AppKit
import CodexBarCore
import WebKit

/// One persistent WebKit store per billing account. Background checks never present login windows.
@MainActor
final class MiniBillingWeb: NSObject, WKNavigationDelegate {
    let account: MiniBillingAccount
    let view: WKWebView
    private var window: NSWindow?
    private var stopped = false

    init(account: MiniBillingAccount, slot: UUID) {
        self.account = account
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: slot)
        self.view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        super.init()
        self.view.navigationDelegate = self
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy
    {
        guard navigationAction.targetFrame?.isMainFrame != false else { return .allow }
        guard let url = navigationAction.request.url, url.scheme == "https", let host = url.host,
              url.port == nil || url.port == 443 else { return .cancel }
        let hosts: Set<String> = switch self.account.service {
        case .chatGPT: ["auth.openai.com", "auth0.openai.com", "accounts.google.com", "appleid.apple.com"]
        case .claude: ["auth.anthropic.com", "accounts.google.com", "appleid.apple.com"]
        case .google: ["accounts.google.com", "accounts.google.co.uk"]
        }
        let login = self.window != nil && hosts.contains(host)
        return host == self.account.url.host || login ? .allow : .cancel
    }

    func stop() {
        self.stopped = true
        self.view.stopLoading()
        self.window?.close()
        self.window = nil
    }

    @objc private func reloadBilling() {
        self.view.load(URLRequest(url: self.account.url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func showLogin() {
        let window = NSWindow(
            contentRect: self.view.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = self.view
        window.title = "\(self.account.url.host ?? "") · \(self.account.email)"
        let accessory = NSTitlebarAccessoryViewController()
        let retry = NSButton(
            title: String(localized: "Reload billing", table: "MiniBar"),
            target: self,
            action: #selector(self.reloadBilling))
        retry.sizeToFit()
        accessory.view = retry
        accessory.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(accessory)
        window.center()
        let shift: CGFloat = switch self.account.service {
        case .chatGPT: -36
        case .google: 0
        case .claude: 36
        }
        window.setFrameOrigin(NSPoint(x: window.frame.minX + shift, y: window.frame.minY - shift))
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func read(interactive: Bool) async -> MiniBillingEvent? {
        if interactive { self.showLogin() }
        self.view.load(URLRequest(url: self.account.url, cachePolicy: .reloadIgnoringLocalCacheData))
        let deadline = Date().addingTimeInterval(interactive ? 1200 : 24)
        var lastURL: URL?
        var attempts = 0
        while Date() < deadline, !self.stopped, !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
            if interactive, self.window?.isVisible != true { break }
            guard let url = self.view.url, url.host == self.account.url.host, !self.view.isLoading else { continue }
            if url != lastURL {
                lastURL = url
                attempts = 0
                self.window?.subtitle = url.host ?? ""
            }
            guard attempts < 6 else {
                if !interactive { break }
                if attempts == 6 { self.window?.subtitle = "After signing in, click Reload billing." }
                attempts += 1
                if attempts.isMultiple(of: 10) { attempts = 0 }
                continue
            }
            attempts += 1
            if let event = await self.extract(), !self.stopped {
                self.stop()
                return event
            }
        }
        self.stop()
        return nil
    }

    private func extract() async -> MiniBillingEvent? {
        let script = switch self.account.service {
        case .google: Self.google
        case .chatGPT: Self.chatGPT
        case .claude: Self.claude
        }
        guard let text = try? await self.view.callAsyncJavaScript(
            script,
            arguments: ["expected": self.account.email],
            in: nil,
            contentWorld: .defaultClient) as? String else { return nil }
        if self.account.service == .google { return MiniBillingEvent.google(text) }
        if self.account.service == .chatGPT { return MiniBillingEvent.chatGPT(text) }
        guard let metadata = try? ClaudeSubscriptionMetadata.parse(Data(text.utf8)) else { return nil }
        return MiniBillingEvent.claude(metadata)
    }

    static let chatGPT = #"""
    if (location.origin !== "https://chatgpt.com" || location.pathname !== "/settings/billing") return null;
    const page = document.body.innerText.replace(/\s+/g, " ");
    const owner = [...page.matchAll(/\bBilling email\s*:?\s*([\w.+-]+@[\w.-]+\.[a-z]+)/ig)];
    if (owner.length !== 1 || owner[0][1].toLowerCase() !== expected) return null;
    const lines = page.match(/\byour plan (?:renews|ends|expires)(?: \(at [^()]{1,50}\))? on [a-z]+ \d{1,2}, \d{4}/ig);
    return lines?.length === 1 ? lines[0] : null;
    """#

    /// Read only a single, unambiguous Google AI plan card for the signed-in quota owner.
    static let google = #"""
    if (location.origin !== "https://play.google.com" ||
        !location.pathname.startsWith("/store/account/subscriptions")) return null;
    const owners = [...document.querySelectorAll('[aria-label*="Google Account"]')]
      .flatMap(el => el.getAttribute('aria-label').toLowerCase().match(/[\w.+-]+@[\w.-]+\.[a-z]+/g) || []);
    if (!owners.length || owners.some(email => email !== expected)) return null;
    const plan = /\b(?:Google (?:One )?AI (?:Plus|Pro|Ultra)|Gemini Advanced)\b/i;
    const billing = /\b(next (payment|charge|billing)|renews|expires|ends)\b/i;
    const matches = new Set();
    for (const el of document.querySelectorAll("main *, [role=main] *")) {
      if (el.children.length || !plan.test(el.textContent)) continue;
      for (let node = el; node && !node.matches("main, [role=main], body"); node = node.parentElement) {
        const text = (node.innerText || "").replace(/\s+/g," ").trim();
        if (text.length > 400 || /\bmanage\b.*\bmanage\b/i.test(text)) break;
        if (billing.test(text)) { matches.add(text); break; }
      }
    }
    return matches.size === 1 ? [...matches][0] : null;
    """#

    static let claude = #"""
    if (location.origin !== "https://claude.ai" ||
        !(location.pathname === "/settings/billing" ||
          (location.pathname === "/new" && location.hash === "#settings/billing"))) return null;
    const get = async path => {
      const response = await fetch(path, {cache:"no-store", redirect:"error", mode:"same-origin",
        signal: AbortSignal.timeout(4500), headers:{Accept:"application/json"}});
      if (!response.ok) throw Error("Unavailable");
      return response.json();
    };
    const identity = async () => {
      const account = await get("/api/account");
      if (account.email_address?.toLowerCase() !== expected || account.memberships?.length !== 1) return null;
      const org = account.memberships[0]?.organization?.uuid;
      const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
      if (!uuid.test(org) || !uuid.test(account.uuid)) return null;
      return {org, user:account.uuid};
    };
    const before = await identity();
    if (!before) return null;
    const data = await get("/api/organizations/" + before.org + "/subscription_details");
    const after = await identity();
    if (!after || after.org !== before.org || after.user !== before.user) return null;
    const {status, next_charge_at, next_charge_date, plan_ending_at, plan_ending_before} = data;
    return JSON.stringify({status, next_charge_at, next_charge_date, plan_ending_at, plan_ending_before});
    """#
}
