import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 音源の読み込み（全タブ共通・読み込んだ音源はタブ間で共有）
struct SourceCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?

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
                }
            } else {
                Text("音源が読み込まれていません")
                    .foregroundStyle(.secondary)
            }

            if model.isImporting {
                ProgressView("変換中…")
            }

            HStack {
                Button {
                    showFileImporter = true
                } label: {
                    Label("ファイル", systemImage: "folder")
                }
                PhotosPicker(selection: $photoItem, matching: .videos) {
                    Label("カメラロール", systemImage: "photo.on.rectangle")
                }
                Button {} label: {
                    Label("URL", systemImage: "link")
                }
                .disabled(true) // M7
            }
            .buttonStyle(.bordered)
            .labelStyle(.titleAndIcon)
            .font(.subheadline)
            .disabled(model.isImporting)
        }
        .padding(.vertical, 4)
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
