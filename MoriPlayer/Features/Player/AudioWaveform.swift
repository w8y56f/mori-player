import Accelerate
import AVFoundation
import CryptoKit

enum WaveformError: Error { case noAudio, unreadable }

struct WaveformFrame: Sendable {
    let levels: [Float]
    let total: Int
}

enum AudioWaveform {
    private static let maximumBins = 16384

    private static func cacheFile(for url: URL) -> URL? {
        var file = url.standardizedFileURL
        file.removeAllCachedResourceValues()
        guard let attributes = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = attributes.fileSize, let date = attributes.contentModificationDate else { return nil }
        let identity = "v1|\(file.path)|\(size)|\(date.timeIntervalSinceReferenceDate.bitPattern)"
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "MoriWaveformTests")
            .appending(path: "Waveforms").appending(path: digest)
    }

    static func read(_ url: URL, progress: @MainActor @Sendable (WaveformFrame) async -> Void) async throws -> WaveformFrame {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let cache = cacheFile(for: url)
        if let cache, let data = try? Data(contentsOf: cache), data.count <= maximumBins * 20,
           let levels = try? JSONDecoder().decode([Float].self, from: data),
           (1...maximumBins).contains(levels.count), levels.allSatisfy({ (0...1).contains($0) }) {
            return WaveformFrame(levels: levels, total: levels.count)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw WaveformError.noAudio }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw WaveformError.unreadable }
        let count = Int(min(Double(maximumBins), ceil(duration * 10)))
        var bins = Envelope(count: count, duration: duration)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw WaveformError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw WaveformError.unreadable }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var lastUpdate = ContinuousClock.now
        var published = 0
        while true {
            try Task.checkCancellation()
            let received = try autoreleasepool {
                guard let buffer = output.copyNextSampleBuffer() else { return false }
                try bins.append(buffer)
                return true
            }
            if !received { break }
            if bins.index > published && (published == 0 || lastUpdate.duration(to: .now) >= .milliseconds(150)) {
                published = bins.index
                await progress(WaveformFrame(levels: Array(bins.levels.prefix(published)), total: count))
                lastUpdate = .now
            }
        }
        guard reader.status == .completed else { throw WaveformError.unreadable }
        bins.finishBin()
        try Task.checkCancellation()
        if let cache, let data = try? JSONEncoder().encode(bins.levels) {
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cache, options: .atomic)
        }
        return WaveformFrame(levels: bins.levels, total: count)
    }

    // Consume interleaved channels together so opposite-phase stereo still registers.
    private struct Envelope {
        var levels: [Float]
        let binDuration: Double
        var index = 0
        var squareSum: Float = 0
        var peak: Float = 0
        var samples = 0

        init(count: Int, duration: Double) {
            levels = Array(repeating: 0, count: count)
            binDuration = duration / Double(count)
        }

        mutating func finishBin() {
            guard samples > 0 else { return }
            let amplitude = 0.8 * sqrt(squareSum / Float(samples)) + 0.2 * peak
            let decibels = 20 * log10(max(amplitude, 0.00001))
            levels[index] = min(1, max(0, (decibels + 60) / 60))
            squareSum = 0
            peak = 0
            samples = 0
        }

        mutating func append(_ buffer: CMSampleBuffer) throws {
            let start = buffer.presentationTimeStamp.seconds
            guard start.isFinite, let format = buffer.formatDescription?.audioStreamBasicDescription,
                  format.mSampleRate > 0, format.mChannelsPerFrame > 0 else { throw WaveformError.unreadable }
            let channels = Int(format.mChannelsPerFrame)
            let rate = format.mSampleRate
            try buffer.withAudioBufferList { list, _ in
                guard list.count == 1, let raw = list[0].mData else { throw WaveformError.unreadable }
                let values = raw.assumingMemoryBound(to: Float.self)
                let frames = Int(list[0].mDataByteSize) / MemoryLayout<Float>.size / channels
                var offset = 0
                while offset < frames {
                    let time = start + Double(offset) / rate
                    let bin = min(levels.count - 1, max(0, Int(floor(time / binDuration))))
                    if bin != index {
                        finishBin()
                        index = bin
                    }
                    let boundary = ceil((Double(bin + 1) * binDuration - start) * rate)
                    let end = bin == levels.count - 1 ? frames : max(offset + 1, Int(min(Double(frames), boundary)))
                    let length = (end - offset) * channels
                    let pointer = values.advanced(by: offset * channels)
                    var sum: Float = 0
                    var highest: Float = 0
                    vDSP_svesq(pointer, 1, &sum, vDSP_Length(length))
                    vDSP_maxmgv(pointer, 1, &highest, vDSP_Length(length))
                    squareSum += sum
                    peak = max(peak, highest)
                    samples += length
                    offset = end
                }
            }
        }
    }
}
