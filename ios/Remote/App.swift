import UIKit
import WebKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = RemoteViewController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

final class RemoteViewController: UIViewController, WKNavigationDelegate {
    private let page = Bundle.main.url(forResource: "remote", withExtension: "html")
    private let background = UIColor(red: 1, green: 130/255, blue: 54/255, alpha: 1)
    private weak var currentBrowser: WKWebView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = background
        openRemote()
    }

    @objc private func openRemote() {
        view.subviews.forEach { $0.removeFromSuperview() }
        guard let page = page else {
            showRecovery()
            return
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(
            TVBridge(page: page), contentWorld: .page, name: "remote"
        )
        let browser = WKWebView(frame: view.bounds, configuration: config)
        browser.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        browser.navigationDelegate = self
        browser.isOpaque = false
        browser.backgroundColor = background
        browser.underPageBackgroundColor = background
        browser.scrollView.backgroundColor = background
        browser.scrollView.contentInsetAdjustmentBehavior = .never
        browser.scrollView.bounces = false
        browser.allowsLinkPreview = false
        currentBrowser = browser
        view.addSubview(browser)
        if browser.loadFileURL(page, allowingReadAccessTo: page) == nil { showRecovery() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let page = page, action.targetFrame?.isMainFrame == true,
              let url = action.request.url, url.isFileURL,
              url.resolvingSymlinksInPath() == page.resolvingSymlinksInPath() else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A file may load successfully even if its startup script failed.
        let ready = "typeof window.webkit?.messageHandlers?.remote?.postMessage === 'function' && typeof document.getElementById('device')?.onclick === 'function'"
        webView.evaluateJavaScript(ready) { [weak self, weak webView] result, _ in
            guard let self, let webView, self.currentBrowser === webView else { return }
            if result as? Bool != true { self.showRecovery() }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if currentBrowser === webView { showRecovery() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if currentBrowser === webView { showRecovery() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if currentBrowser === webView { showRecovery() }
    }

    private func showRecovery() {
        currentBrowser?.navigationDelegate = nil
        currentBrowser?.removeFromSuperview()
        currentBrowser = nil
        let label = UILabel()
        label.text = "Telly couldn't load the remote. Try again or reopen the app."
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        var style = UIButton.Configuration.filled()
        style.title = "Try again"
        style.baseBackgroundColor = UIColor(red: 38/255, green: 23/255, blue: 42/255, alpha: 1)
        style.baseForegroundColor = UIColor(red: 1, green: 240/255, blue: 207/255, alpha: 1)
        style.buttonSize = .large
        let retry = UIButton(configuration: style)
        retry.addTarget(self, action: #selector(openRemote), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, retry])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -32),
            stack.centerYAnchor.constraint(equalTo: safe.centerYAnchor)
        ])
    }
}
