import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// 音源の読み込み（全タブ共通・読み込んだ音源はタブ間で共有）
struct SourceCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showURLInput = false
    @State private var urlText = ""
    @State private var shareItem: ShareFile?
    @State private var showHistory = false
    @State private var showYouTube = false

    private static let fileTypes: [UTType] = [.audio, .movie, .audiovisualContent]
        + ["flac", "ogg", "opus"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let source = model.source {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name).font(.headline).lineLimit(2)
                        Text(TimeFormat.string(source.duration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                // 長押しで保存・共有
                .contextMenu {
                    Button {
                        Task { await export(source, format: .wav) }
                    } label: {
                        Label("WAVで保存・共有", systemImage: "waveform")
                    }
                    Button {
                        Task { await export(source, format: .m4a) }
                    } label: {
                        Label("M4Aで保存・共有", systemImage: "music.note")
                    }
                }
            } else {
                Text("音源が読み込まれていません")
                    .foregroundStyle(.secondary)
            }

            if model.isImporting {
                if let progress = model.importProgress {
                    ProgressView(value: progress) {
                        Text(model.importMessage ?? "読み込み中…").font(.subheadline)
                    }
                } else {
                    ProgressView(model.importMessage ?? "変換中…")
                }
            }

            HStack(spacing: 10) {
                IconButton(systemName: "folder", label: "ファイルから読み込む") {
                    showFileImporter = true
                }
                PhotosPicker(selection: $photoItem, matching: .videos) {
                    IconCircle(systemName: "photo.on.rectangle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("カメラロールから読み込む")
                IconButton(systemName: "magnifyingglass", label: "YouTubeで探す") {
                    showYouTube = true
                }
                IconButton(systemName: "link", label: "URLから読み込む") {
                    urlText = ""
                    showURLInput = true
                }
                Spacer(minLength: 0)
                IconButton(systemName: "clock.arrow.circlepath", label: "履歴") {
                    showHistory = true
                }
            }
            .disabled(model.isImporting)
        }
        .padding(.vertical, 4)
        .alert("URLから読み込む", isPresented: $showURLInput) {
            TextField("https://www.youtube.com/…", text: $urlText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("キャンセル", role: .cancel) {}
            Button("読み込む") {
                let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: text) else {
                    model.errorMessage = YouTubeImportError.invalidURL.localizedDescription
                    return
                }
                Task { await model.importURL(url) }
            }
        } message: {
            Text("YouTubeの動画URLを入力してください（youtu.be も可）")
        }
        .fullScreenCover(isPresented: $showYouTube) {
            YouTubeSearchView { url in
                Task { await model.importURL(url) }
            }
        }
        .sheet(isPresented: $showHistory) {
            HistoryView(history: model.history)
                .environmentObject(model)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
                .presentationDetents([.medium, .large])
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): Task { await model.importFile(url) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                await model.importPhoto(item)
                photoItem = nil
            }
        }
    }
}

extension SourceCard {
    /// 読み込んだ音源（内部形式）を WAV / M4A に書き出して共有シートを出す
    fileprivate func export(_ source: AudioSource, format: MixFormat) async {
        let url = FileStore.exportURL(base: source.name, suffix: "source", ext: format.rawValue)
        let input = source.url
        do {
            try await Task.detached(priority: .userInitiated) {
                try MixExporter.export(tracks: [input], gains: [1], format: format, to: url)
            }.value
            shareItem = ShareFile(url: url)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 共有シート（ファイルに保存・AirDrop など）
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct IconCircle: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.tint)
            .frame(width: 38, height: 38)
            .background(Color.accentColor.opacity(0.12), in: Circle())
    }
}

private struct IconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { IconCircle(systemName: systemName) }
            .buttonStyle(.borderless)
            .accessibilityLabel(label)
    }
}
