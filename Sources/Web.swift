import SwiftUI
import WebKit

enum Ayar {
    /// Uygulamanın açtığı datatocka sunucusu.
    static let adres = URL(string: "https://datatocka.ru/")!
}

/// Uygulama ile içindeki datatocka sayfası arasındaki köprü.
/// Sayfa → uygulama: `window.webkit.messageHandlers.datatocka.postMessage({type: 'scan', upload: '…'})`
///   (Model › Scanner › Scan; frontend ScanLauncher.vue). Uygulama kamerayı sayfanın üstünde açar.
/// Uygulama → sayfa: kamera kapanınca `window` üzerinde `datatocka-scan` olayı, detail.status = 'saved' | 'cancelled'.
final class Kopru: NSObject, ObservableObject, WKScriptMessageHandler {
    @Published var gorev: Gorev?
    weak var web: WKWebView?

    func userContentController(_ uc: WKUserContentController, didReceive mesaj: WKScriptMessage) {
        guard mesaj.frameInfo.isMainFrame, mesaj.frameInfo.request.url?.host == Ayar.adres.host,
              let govde = mesaj.body as? [String: Any], govde["type"] as? String == "scan",
              let y = govde["upload"] as? String, let g = Gorev(yukleme: y), gorev == nil
        else { return }
        gorev = g
    }

    /// Kamera kapandı: sayfaya haber ver; Safari'den gelen görevde dönüş sayfasını aç.
    func bitti(_ g: Gorev, kaydedildi: Bool) {
        gorev = nil
        if let d = g.donus {
            web?.load(URLRequest(url: d))
            return
        }
        let durum = kaydedildi ? "saved" : "cancelled"
        web?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('datatocka-scan', { detail: { status: '\(durum)' } }))")
    }
}

/// datatocka sitesi tam ekran (adres çubuğu yok). Giriş çerezleri uygulamanın kendi deposunda kalır.
struct WebGorunum: UIViewRepresentable {
    let kopru: Kopru

    func makeCoordinator() -> Yonetici { Yonetici() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.userContentController.add(ZayifIsleyici(kopru), name: "datatocka")
        c.allowsInlineMediaPlayback = true
        c.applicationNameForUserAgent = "Mobile/15E148 datatockaApp"
        let w = WKWebView(frame: .zero, configuration: c)
        w.navigationDelegate = context.coordinator
        w.uiDelegate = context.coordinator
        w.allowsBackForwardNavigationGestures = true
        w.isOpaque = false
        w.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)   // #060708 (manifest)
        kopru.web = w
        w.load(URLRequest(url: Ayar.adres))
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// WKUserContentController işleyiciyi güçlü tutar: döngü olmasın diye araya zayıf bağlı aracı.
private final class ZayifIsleyici: NSObject, WKScriptMessageHandler {
    weak var hedef: WKScriptMessageHandler?
    init(_ hedef: WKScriptMessageHandler) { self.hedef = hedef }
    func userContentController(_ uc: WKUserContentController, didReceive m: WKScriptMessage) {
        hedef?.userContentController(uc, didReceive: m)
    }
}

/// Safari'nin kendiliğinden yaptığı ama gömülü sayfada elle yapılması gerekenler: alert / confirm / prompt,
/// yeni pencere (target=_blank), dosya indirme (paylaş sayfasıyla Dosyalar'a kaydet), tel: / mailto:, bağlantı hatası.
final class Yonetici: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private var indirilen: [ObjectIdentifier: URL] = [:]

    // MARK: Gezinme

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url else { decisionHandler(.cancel); return }
        if !["http", "https", "about", "blob", "data"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)   // tel:, mailto:, haritalar…
            decisionHandler(.cancel)
            return
        }
        decisionHandler(a.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let ek = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        decisionHandler(!r.canShowMIMEType || ek.lowercased().hasPrefix("attachment") ? .download : .allow)
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        let kod = (e as NSError).code
        guard kod != NSURLErrorCancelled, kod != 102 /* WebKit: indirmeye dönüştü */ else { return }
        w.loadHTMLString("""
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <body style="background:#060708;color:#ddd;font:17px -apple-system;text-align:center;padding-top:40vh">
            <p>datatocka açılamadı.<br><small>\(e.localizedDescription)</small></p>
            <p><a style="color:#7fd6cf" href="\(Ayar.adres.absoluteString)">Tekrar dene</a></p></body>
            """, baseURL: nil)
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }

    // MARK: Pencereler

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        // target=_blank: datatocka sayfası aynı yerde açılır, başka site Safari'de.
        if let url = a.request.url {
            if url.host == Ayar.adres.host || url.scheme == "blob" { w.load(a.request) } else { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Tamam", style: .default) { _ in completionHandler() })
        guard sun(a, w) else { completionHandler(); return }
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Vazgeç", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "Tamam", style: .default) { _ in completionHandler(true) })
        guard sun(a, w) else { completionHandler(false); return }
    }

    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?,
                 initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = UIAlertController(title: nil, message: p, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "Vazgeç", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "Tamam", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        guard sun(a, w) else { completionHandler(nil); return }
    }

    // MARK: İndirme: geçici klasöre, bitince paylaş sayfası (Dosyalar'a kaydet, AirDrop…)

    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename ad: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let klasor = FileManager.default.temporaryDirectory.appendingPathComponent("indirilen-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: klasor, withIntermediateDirectories: true)
        let hedef = klasor.appendingPathComponent(ad.isEmpty ? "dosya" : ad)
        indirilen[ObjectIdentifier(d)] = hedef
        completionHandler(hedef)
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let url = indirilen.removeValue(forKey: ObjectIdentifier(d)), let w = d.webView else { return }
        let p = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        p.popoverPresentationController?.sourceView = w
        p.popoverPresentationController?.sourceRect = CGRect(x: w.bounds.midX, y: w.bounds.maxY - 40, width: 1, height: 1)
        _ = sun(p, w)
    }

    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) {
        indirilen.removeValue(forKey: ObjectIdentifier(d))
        guard let w = d.webView else { return }
        let a = UIAlertController(title: "İndirilemedi", message: e.localizedDescription, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Tamam", style: .default))
        _ = sun(a, w)
    }

    /// En üstteki ekrandan gösterir; gösterecek yer yoksa false.
    private func sun(_ vc: UIViewController, _ w: WKWebView) -> Bool {
        guard var ust = w.window?.rootViewController else { return false }
        while let p = ust.presentedViewController { ust = p }
        ust.present(vc, animated: true)
        return true
    }
}
