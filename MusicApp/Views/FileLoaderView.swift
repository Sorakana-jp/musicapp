import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

/// 各タブ共通の「ファイル読み込み」部分。
/// ファイルアプリ / カメラロール / YouTube URL から読み込み、AppStore.currentSource にセットする。
struct FileLoaderView: View {
    @EnvironmentObject var store: AppStore

    @State private var showFileImporter = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var youtubeURLText: String = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source = store.currentSource {
                HStack {
                    Image(systemName: "waveform.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(source.title)
                        .font(.subheadline.bold())
                    Spacer()
                    if isLoading {
                        ProgressView()
                    }
                }
            } else {
                Text("音源が読み込まれていません")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("ファイル", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                PhotosPicker(selection: $photoPickerItem, matching: .videos) {
                    Label("カメラロール", systemImage: "video")
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                TextField("YouTube URL", text: $youtubeURLText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取得") {
                    Task { await importFromYouTube() }
                }
                .disabled(youtubeURLText.isEmpty || isLoading)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImportResult(result)
        }
        .onChange(of: photoPickerItem) { _, newItem in
            guard newItem != nil else { return }
            Task { await importFromPhotoPicker() }
        }
    }

    private var supportedContentTypes: [UTType] {
        AudioFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) } +
        VideoFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
    }

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await load(from: url) }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func load(from url: URL) async {
        isLoading = true
        errorMessage = nil
        do {
            try await store.loadAndNormalize(from: url)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func importFromPhotoPicker() async {
        guard let item = photoPickerItem else { return }
        isLoading = true
        errorMessage = nil
        do {
            guard let movie = try await item.loadTransferable(type: MovieFile.self) else {
                errorMessage = "動画の読み込みに失敗しました"
                isLoading = false
                return
            }
            try await store.loadAndNormalize(from: movie.url)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func importFromYouTube() async {
        isLoading = true
        errorMessage = nil
        do {
            try await store.loadFromYouTube(urlString: youtubeURLText)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

/// PhotosPicker から動画を取得するための Transferable ラッパー
struct MovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("mov")
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: received.file, to: destination)
            return MovieFile(url: destination)
        }
    }
}
