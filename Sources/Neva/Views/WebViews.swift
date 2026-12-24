import SwiftUI
import WebKit

/// Google sign-in sheet. Its web view exists only while the sheet is open; afterwards
/// the cookies are copied to the app and no web page is used at all.
struct WebSheet: View {
    let kind: WebSheetKind
    @Environment(AppModel.self) private var app
    /// Signed in: Google is sending the sheet on to YouTube Music. That page still loads
    /// (the account's last cookies come with it) but is covered until the sheet closes.
    @ViewState var finishing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle")
                    .foregroundStyle(Color.brand)
                    .accessibilityHidden(true)
                Text(M.t("YouTube Music'te oturum aç", "Sign in to YouTube Music"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(M.t("Kapat", "Close")) {
                    app.engine.webSheet = nil
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            Divider()
            SheetWebView(kind: kind) { finishing = $0 }
                .overlay {
                    if finishing {
                        ZStack {
                            Color(nsColor: .windowBackgroundColor)
                            VStack(spacing: 12) {
                                ProgressView().controlSize(.small)
                                Text(M.t("Giriş tamamlanıyor…", "Finishing sign-in…"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .animation(.soft, value: finishing)
        }
        .frame(width: 920, height: 700)
    }
}

struct SheetWebView: NSViewRepresentable {
    let kind: WebSheetKind
    /// true when the sheet is on its way to YouTube Music (signed in), false if that
    /// page then fails to load.
    var onFinishing: (Bool) -> Void = { _ in }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let kind: WebSheetKind
        var onFinishing: (Bool) -> Void = { _ in }
        private var finished = false
        init(kind: WebSheetKind) { self.kind = kind }

        /// The sign-in is done once YouTube Music's page has loaded: the cookies set on the
        /// way there are all in by then. Only then are they copied and the sheet closed.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !finished, Self.isMusic(webView.url) else { return }
            finished = true
            webView.stopLoading()
            Task { @MainActor in YTMusic.shared.loginFinished() }
        }

        /// Web pages only (YTAuth.isAllowedLoginURL): no files, data, scripts or other
        /// apps' links, wherever a page sends the sheet.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            guard YTAuth.isAllowedLoginURL(url) else { return .cancel }
            if navigationAction.targetFrame?.isMainFrame == true, Self.isMusic(url) { onFinishing(true) }
            return .allow
        }

        // Google's last steps are redirects: the page heading to YouTube Music is seen here.
        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if Self.isMusic(webView.url) { onFinishing(true) }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if Self.isMusic(webView.url) { onFinishing(true) }
        }

        // YouTube Music's page didn't load: the sheet shows what it has again. A load that
        // only gave way to the next one (a redirect, a newer page) doesn't count.
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if !finished, !Self.gaveWay(error) { onFinishing(false) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if !finished, !Self.gaveWay(error) { onFinishing(false) }
        }

        private static func gaveWay(_ error: Error) -> Bool {
            let e = error as NSError
            return (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled)
                || (e.domain == "WebKitErrorDomain" && e.code == 102)   // frame load interrupted
        }

        private static func isMusic(_ url: URL?) -> Bool {
            url?.host?.lowercased() == "music.youtube.com"
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // A link meant for a new window opens in the sheet, if it is a web page.
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
               url.scheme?.lowercased() == "https" {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator {
        let c = Coordinator(kind: kind)
        c.onFinishing = onFinishing
        return c
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = YTMusic.userAgent
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: YTMusic.loginURL))
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onFinishing = onFinishing
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.onFinishing = { _ in }
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }
}
