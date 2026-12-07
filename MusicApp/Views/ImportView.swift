import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

/// M1: 音源読み込み画面（ファイルアプリ / カメラロール / YouTube URL）
struct ImportView: View {
    @State private var showFileImporter = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var youtubeURLText: String = ""
    @State private var importedSources: [AudioSource] = []
    @State private var isImporting = false
    @State private var errorMessage: String?

    private let importService = AudioImportService()
    private let conversionService = AudioConversionService()

    var body: some View {
        NavigationStack {
            Form {
                Section("ファイルアプリから読み込み") {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("ファイルを選択", systemImage: "folder")
                    }
                }

                Section("カメラロールから読み込み") {
                    PhotosPicker(selection: $photoPickerItem, matching: .videos) {
                        Label("動画を選択", systemImage: "video")
                    }
                }

                Section("YouTube URLから読み込み") {
                    TextField("https://www.youtube.com/watch?v=...", text: $youtubeURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await importFromYouTube() }
                    } label: {
                        Label("取得する", systemImage: "arrow.down.circle")
                    }
                    .disabled(youtubeURLText.isEmpty || isImporting)
                }

                if !importedSources.isEmpty {
                    Section("読み込み済みの音源") {
                        ForEach(importedSources) { source in
                            Text(source.title)
                        }
                    }
                }

                if isImporting {
                    Section {
                        HStack {
                            ProgressView()
                            Text("処理中...")
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("音源読み込み")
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
    }

    private var supportedContentTypes: [UTType] {
        AudioFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) } +
        VideoFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
    }

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await importAndNormalize(from: url) }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func importAndNormalize(from url: URL) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            var source = try importService.importFromFile(url: url)
            source.normalizedFileURL = try await conversionService.normalize(source)
            importedSources.append(source)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFromPhotoPicker() async {
        guard let item = photoPickerItem else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            guard let movie = try await item.loadTransferable(type: MovieFile.self) else {
                errorMessage = "動画の読み込みに失敗しました"
                return
            }
            var source = try importService.importFromFile(url: movie.url)
            source.normalizedFileURL = try await conversionService.normalize(source)
            importedSources.append(source)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFromYouTube() async {
        isImporting = true
        defer { isImporting = false }
        do {
            var source = try await importService.importFromYouTube(urlString: youtubeURLText)
            source.normalizedFileURL = try await conversionService.normalize(source)
            importedSources.append(source)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// PhotosPicker から動画を取得するための Transferable ラッパー
private struct MovieFile: Transferable {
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
