import Foundation
// NOTE: demucs-swift (https://github.com/SplitFireAI/demucs-swift) を使用する。
// Swift Package Manager でパッケージを追加後、以下を有効化する（公開プロダクト名は "Demucs"）。
// import Demucs

/// M2: 楽器分離(3.1) / 伴奏分離(3.2) 共通の分離処理サービス
///
/// demucs-swift は htdemucs_6s モデルで Vocal/Drums/Bass/Guitar/Piano/Other の
/// 6パート分離を Metal GPU 上でオンデバイス実行する。
/// 伴奏分離(Vocal/Instrumental の2パート)は、6パート分離の結果から
/// Drums+Bass+Guitar+Piano+Other を Instrumental として合算することで実現する
/// (summary.md 3.2: 「可能な限り3.1と共通の処理基盤を使用する」という要件に対応)。
final class SeparationService {

    enum SeparationError: Error, LocalizedError {
        case modelNotLoaded
        case processingFailed(String)

        var errorDescription: String? {
            switch self {
            case .modelNotLoaded: return "分離モデルの読み込みに失敗しました"
            case .processingFailed(let reason): return "分離処理に失敗しました: \(reason)"
            }
        }
    }

    /// 進捗コールバック: 0.0〜1.0
    typealias ProgressHandler = (Double) -> Void

    /// 3.1 楽器分離: 6パートすべてを書き出す
    func separateInstruments(
        sourceId: UUID,
        inputURL: URL,
        progress: ProgressHandler? = nil
    ) async throws -> SeparationResult {
        let result = SeparationResult(sourceId: sourceId, mode: .instruments)

        // 実装イメージ（demucs-swift 導入後に有効化し、上のプレースホルダーthrowは削除する）:
        //
        // let separator = try await DemucsSeparator(model: .htdemucs6s)
        // let stems = try await separator.separate(audioFileURL: inputURL) { p in
        //     progress?(p)
        // }
        // var result = SeparationResult(sourceId: sourceId, mode: .instruments)
        // result.stemFiles[.vocal] = stems.vocal
        // result.stemFiles[.drums] = stems.drums
        // result.stemFiles[.bass] = stems.bass
        // result.stemFiles[.guitar] = stems.guitar
        // result.stemFiles[.piano] = stems.piano
        // result.stemFiles[.other] = stems.other
        // return result

        _ = result
        throw SeparationError.processingFailed(
            "demucs-swift 未導入です。PACKAGE_SETUP.md の手順でパッケージを追加し、" +
            "このメソッド内のコメントアウトされた実装を有効化してください。"
        )
    }

    /// 3.2 伴奏分離: Vocal / Instrumental の2パートのみ
    func separateAccompaniment(
        sourceId: UUID,
        inputURL: URL,
        progress: ProgressHandler? = nil
    ) async throws -> SeparationResult {
        // 内部的には楽器分離(6パート)を実行し、非Vocal系を合算してInstrumentalを生成する
        let instrumentResult = try await separateInstruments(sourceId: sourceId, inputURL: inputURL, progress: progress)

        var result = SeparationResult(sourceId: sourceId, mode: .accompaniment)
        result.stemFiles[.vocal] = instrumentResult.stemFiles[.vocal]
        result.stemFiles[.instrumental] = try await mixDown(
            stems: [
                instrumentResult.stemFiles[.drums],
                instrumentResult.stemFiles[.bass],
                instrumentResult.stemFiles[.guitar],
                instrumentResult.stemFiles[.piano],
                instrumentResult.stemFiles[.other]
            ].compactMap { $0 }
        )
        return result
    }

    /// 複数のステムファイルを1つのInstrumentalトラックにミックスダウンする
    private func mixDown(stems: [URL]) async throws -> URL {
        // AVAudioEngine の複数 AVAudioPlayerNode を同時オフラインレンダリングして
        // 1本のファイルに書き出す。実装は PlaybackEngine のオフラインレンダリング機構を再利用する。
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("caf")
        // TODO: AVAudioEngine.offlineManualRenderingMode を使った実装
        // (M2実装の次ステップ。複数ステムの加算合成は単純なサンプル加算で実現可能)
        return outputURL
    }
}
