import Foundation
import AVFoundation

/// M1: 読み込んだ音声・動画を内部基準フォーマット (WAV 44.1kHz/16bit) へ統一変換する
final class AudioConversionService {

    enum ConversionError: Error, LocalizedError {
        case noAudioTrack
        case exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "音声トラックが見つかりません"
            case .exportFailed(let reason): return "変換に失敗しました: \(reason)"
            }
        }
    }

    /// 動画(MP4/MOV)から音声を抽出し、音声ファイル(MP3/WAV/M4A等)はそのまま
    /// 内部基準フォーマット(WAV 44.1kHz/16bit stereo)へ変換する。
    func normalize(_ source: AudioSource) async throws -> URL {
        guard case .localFile(let inputURL) = source.origin else {
            // cameraRoll / youtube は importService 側で既にローカルファイル化されている前提
            throw ConversionError.exportFailed("ローカルファイルではない音源です")
        }

        let asset = AVURLAsset(url: inputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw ConversionError.noAudioTrack
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("caf")

        // AVAssetReader/AVAssetWriter で PCM 44.1kHz/16bit stereo へ変換
        try await transcodeToInternalFormat(asset: asset, outputURL: outputURL)
        return outputURL
    }

    private func transcodeToInternalFormat(asset: AVAsset, outputURL: URL) async throws {
        let reader = try AVAssetReader(asset: asset)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ConversionError.noAudioTrack
        }

        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: InternalAudioSpec.sampleRate,
            AVNumberOfChannelsKey: InternalAudioSpec.channelCount,
            AVLinearPCMBitDepthKey: InternalAudioSpec.bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: readerOutputSettings)
        reader.add(trackOutput)

        guard let formatDescription = AudioStreamBasicDescription.pcmFormat(
            sampleRate: InternalAudioSpec.sampleRate,
            channels: UInt32(InternalAudioSpec.channelCount),
            bitDepth: InternalAudioSpec.bitDepth
        ) else {
            throw ConversionError.exportFailed("フォーマット記述の生成に失敗")
        }

        var asbd = formatDescription
        var audioFormat: AudioFileTypeID = kAudioFileCAFType

        var audioFile: ExtAudioFileRef?
        let status = ExtAudioFileCreateWithURL(
            outputURL as CFURL,
            audioFormat,
            &asbd,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &audioFile
        )
        guard status == noErr, let file = audioFile else {
            throw ConversionError.exportFailed("出力ファイルの作成に失敗 (status: \(status))")
        }
        defer { ExtAudioFileDispose(file) }

        reader.startReading()
        while reader.status == .reading {
            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else { break }
            try write(sampleBuffer: sampleBuffer, to: file)
        }

        if reader.status == .failed {
            throw ConversionError.exportFailed(reader.error?.localizedDescription ?? "不明なエラー")
        }
    }

    private func write(sampleBuffer: CMSampleBuffer, to audioFile: ExtAudioFileRef) throws {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        var data = [UInt8](repeating: 0, count: length)
        CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &data)

        let frameCount = UInt32(length) / (UInt32(InternalAudioSpec.bitDepth / 8) * UInt32(InternalAudioSpec.channelCount))

        try data.withUnsafeMutableBytes { rawBuffer in
            var bufferList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(InternalAudioSpec.channelCount),
                    mDataByteSize: UInt32(length),
                    mData: rawBuffer.baseAddress
                )
            )
            let status = ExtAudioFileWrite(audioFile, frameCount, &bufferList)
            if status != noErr {
                throw ConversionError.exportFailed("書き込みエラー (status: \(status))")
            }
        }
    }
}

private extension AudioStreamBasicDescription {
    static func pcmFormat(sampleRate: Double, channels: UInt32, bitDepth: Int) -> AudioStreamBasicDescription? {
        let bytesPerFrame = UInt32(bitDepth / 8) * channels
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: UInt32(bitDepth),
            mReserved: 0
        )
    }
}
