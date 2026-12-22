import SwiftUI
import WebKit

/// Opens Microsoft's official Windows 11 ARM64 download portal and intercepts
/// the generated time-limited direct `.iso` download link into ImageManager.
struct MicrosoftISOWebView: View {
    @Environment(\.dismiss) private var dismiss
    let onCapturedISOURL: (URL, String?) -> Void

    @State private var currentURLString: String = ImageManager.microsoftWin11PortalURL.absoluteString
    @State private var capturedBanner: String? = nil

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let banner = capturedBanner {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(WinARMTheme.ok)
                        Text(banner).font(.footnote).lineLimit(2)
                        Spacer()
                    }
                    .padding(10)
                    .background(WinARMTheme.ok.opacity(0.18))
                } else {
                    Text("Выберите редакцию и язык на странице Microsoft — как только начнётся загрузка `.iso`, WinARM перехватит её в менеджер с докачкой.")
                        .font(.caption)
                        .foregroundColor(WinARMTheme.textSecondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WinARMTheme.card)
                }

                PortalWebRepresentable(
                    startURL: ImageManager.microsoftWin11PortalURL,
                    onURLChange: { currentURLString = $0 },
                    onISOIntercepted: { url, suggestedName in
                        capturedBanner = "Перехвачено: \(suggestedName ?? url.lastPathComponent)"
                        onCapturedISOURL(url, suggestedName)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            dismiss()
                        }
                    }
                )
            }
            .navigationTitle("Microsoft Win11 ARM64")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }
}

private struct PortalWebRepresentable: UIViewRepresentable {
    let startURL: URL
    let onURLChange: (String) -> Void
    let onISOIntercepted: (URL, String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onURLChange: onURLChange, onISOIntercepted: onISOIntercepted)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        wv.load(URLRequest(url: startURL))
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onURLChange: (String) -> Void
        let onISOIntercepted: (URL, String?) -> Void

        init(onURLChange: @escaping (String) -> Void,
             onISOIntercepted: @escaping (URL, String?) -> Void) {
            self.onURLChange = onURLChange
            self.onISOIntercepted = onISOIntercepted
        }

        private func isISODownload(_ url: URL) -> Bool {
            let lower = url.absoluteString.lowercased()
            return url.pathExtension.lowercased() == "iso" ||
                   lower.contains(".iso?") ||
                   lower.contains("software.download.prss.microsoft.com")
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url {
                onURLChange(url.absoluteString)
                if isISODownload(url) {
                    onISOIntercepted(url, url.lastPathComponent)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let url = navigationResponse.response.url {
                let mime = navigationResponse.response.mimeType?.lowercased() ?? ""
                let suggested = navigationResponse.response.suggestedFilename
                if isISODownload(url) || mime == "application/x-iso9660-image" ||
                   (suggested?.lowercased().hasSuffix(".iso") == true) {
                    onISOIntercepted(url, suggested)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }
    }
}
