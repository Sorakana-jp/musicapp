import SwiftUI
import WebKit

/// アプリ内で YouTube（モバイル版）を開いて検索し、選んだ動画をそのまま読み込む
struct YouTubeSearchView: View {
    /// 動画を選んで「読み込む」を押したときに呼ぶ
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var currentURL: URL?
    @State private var canGoBack = false
    @State private var goBack = 0

    /// 今のページが動画なら、読み込みに渡す URL（watch?v= / shorts / youtu.be）
    private var videoURL: URL? {
        guard let url = currentURL, let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix("youtu.be"), url.pathComponents.count > 1 { return url }
        guard host.hasSuffix("youtube.com") else { return nil }
        if url.path == "/watch",
           let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
           !id.isEmpty {
            return URL(string: "https://www.youtube.com/watch?v=\(id)")
        }
        if url.path.hasPrefix("/shorts/"), url.pathComponents.count > 2 {
            return URL(string: "https://www.youtube.com/shorts/\(url.pathComponents[2])")
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            YouTubeWebView(currentURL: $currentURL, canGoBack: $canGoBack, goBack: goBack)
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom) {
                    Button {
                        guard let url = videoURL else { return }
                        dismiss()
                        onPick(url)
                    } label: {
                        Label(videoURL == nil ? "動画を選んでください" : "この動画を読み込む",
                              systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.primary)
                    .controlSize(.large)
                    .disabled(videoURL == nil)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
                .navigationTitle("YouTubeで探す")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("閉じる") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            goBack += 1
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!canGoBack)
                        .accessibilityLabel("戻る")
                    }
                }
        }
    }
}

/// WKWebView。YouTube は画面遷移せずに URL だけ変わるので、URL の変化を監視する
private struct YouTubeWebView: UIViewRepresentable {
    @Binding var currentURL: URL?
    @Binding var canGoBack: Bool
    let goBack: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(view)
        view.load(URLRequest(url: URL(string: "https://m.youtube.com/")!))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if goBack != context.coordinator.lastGoBack {
            context.coordinator.lastGoBack = goBack
            if view.canGoBack { view.goBack() }
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        // 閉じたら動画の再生も止める
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        coordinator.observations = []
    }

    final class Coordinator {
        var parent: YouTubeWebView
        var observations: [NSKeyValueObservation] = []
        var lastGoBack = 0

        init(_ parent: YouTubeWebView) { self.parent = parent }

        func observe(_ view: WKWebView) {
            observations = [
                view.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                    let url = view.url
                    DispatchQueue.main.async { self?.parent.currentURL = url }
                },
                view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                    let value = view.canGoBack
                    DispatchQueue.main.async { self?.parent.canGoBack = value }
                },
            ]
        }
    }
}
