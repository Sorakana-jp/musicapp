import AVFoundation
import CoreMedia
import SwiftUI

enum AudioLoaderError: LocalizedError {
    case noAudioTrack
    case unsupported
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: "音声トラックが見つかりませんでした"
        case .unsupported: "この形式には対応していません"
        case .readFailed(let message): "読み込みに失敗しました: \(message)"
        }
    }
}

/// あらゆる音声・動画を内部形式（44.1kHz / 2ch / Float32 CAF）に統一する
enum AudioLoader {
    static let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: 44_100, channels: 2, interleaved: false)!

    static func importFile(at url: URL) async throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(url.pathExtension)
        try FileManager.default.copyItem(at: url, to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        return try await convert(temp)
    }

    static func convert(_ url: URL) async throws -> URL {
        let output = FileStore.newSourceURL()
        do {
            if let file = try? AVAudioFile(forReading: url) {
                try convertAudioFile(file, to: output)
            } else {
                try await convertAsset(url, to: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        return output
    }

    static func duration(of url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func makeOutputFile(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting: url, settings: targetFormat.settings,
                        commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// 音声ファイル（WAV/MP3/M4A/AAC/FLAC/AIFF/CAF など）
    private static func convertAudioFile(_ input: AVAudioFile, to url: URL) throws {
        let inFormat = input.processingFormat
        guard let converter = AVAudioConverter(from: inFormat, to: targetFormat) else {
            throw AudioLoaderError.unsupported
        }
        if inFormat.channelCount == 1 {
            converter.channelMap = [0, 0]
        } else if inFormat.channelCount > 2 {
            converter.downmix = true
        }

        let output = try makeOutputFile(url)
        let inCapacity: AVAudioFrameCount = 16_384
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity) else {
            throw AudioLoaderError.unsupported
        }
        let ratio = targetFormat.sampleRate / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(inCapacity) * ratio) + 1024
        var reachedEnd = false

        while true {
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { break }
            var conversionError: NSError?
            let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                if reachedEnd {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try input.read(into: inBuffer, frameCount: inCapacity)
                } catch {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if inBuffer.frameLength == 0 {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if let conversionError { throw AudioLoaderError.readFailed(conversionError.localizedDescription) }
            if outBuffer.frameLength > 0 { try output.write(from: outBuffer) }
            if status == .endOfStream || status == .error { break }
        }
    }

    /// 動画（MP4/MOV）などから音声を抽出
    private static func convertAsset(_ url: URL, to outputURL: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioLoaderError.noAudioTrack
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetFormat.sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(trackOutput) else { throw AudioLoaderError.unsupported }
        reader.add(trackOutput)
        guard reader.startReading() else {
            throw AudioLoaderError.readFailed(reader.error?.localizedDescription ?? "")
        }

        let output = try makeOutputFile(outputURL)
        while let sample = trackOutput.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let frames = byteCount / (MemoryLayout<Float>.size * 2)
            guard frames > 0 else { continue }
            var interleaved = [Float](repeating: 0, count: frames * 2)
            interleaved.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * 8, destination: raw.baseAddress!)
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let channels = buffer.floatChannelData else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames {
                channels[0][i] = interleaved[2 * i]
                channels[1][i] = interleaved[2 * i + 1]
            }
            try output.write(from: buffer)
        }
        if reader.status == .failed {
            throw AudioLoaderError.readFailed(reader.error?.localizedDescription ?? "")
        }
    }
}

/// カメラロールの動画をファイルとして受け取る
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedMovie(url: destination)
        }
    }
}
