import AVFoundation
import Speech

/// Writes down what is said in a stretch of an audio file, on the device.
enum Transcriber {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Makes sure the language can be used, downloading it first if needed. Returns the locale to use.
    static func prepare(_ language: String, onDownload: @escaping @Sendable () async -> Void) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else {
            throw Failure(message: "This device can't transcribe audio.")
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw Failure(message: "This language can't be transcribed on this device.")
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        return locale
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// The words between `start` and `start + duration` seconds of the file at `url`. Their times are
    /// counted from `offset` at `start`. `onWords` gets the words so far while it works.
    static func words(
        url: URL, start: TimeInterval, duration: TimeInterval, offset: TimeInterval, locale: Locale,
        onWords: @escaping @Sendable ([TimedWord]) async -> Void
    ) async throws -> [TimedWord] {
        let module = transcriber(locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Failure(message: "Transcription isn't ready yet. Try again in a moment.")
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure(message: "The downloaded file has no audio.")
        }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 1000),
            duration: CMTime(seconds: duration, preferredTimescale: 1000)
        )
        let isFloat = format.commonFormat == .pcmFormatFloat32
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: isFloat ? 32 : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? Failure(message: "The downloaded file couldn't be read.")
        }

        let analyzer = SpeechAnalyzer(modules: [module])
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let collector = Task { () -> [TimedWord] in
            var words: [TimedWord] = []
            for try await result in module.results {
                append(result.text, offset: offset, to: &words)
                await onWords(words)
            }
            return words
        }

        do {
            try await analyzer.start(inputSequence: input)
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { continue }
                buffer.frameLength = AVAudioFrameCount(count)
                let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                    sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList
                )
                if status == noErr { feed.yield(AnalyzerInput(buffer: buffer)) }
            }
            feed.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await withTaskCancellationHandler {
                try await collector.value
            } onCancel: {
                collector.cancel()
            }
        } catch {
            feed.finish()
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }
    }

    private static func append(_ text: AttributedString, offset: TimeInterval, to words: inout [TimedWord]) {
        for run in text.runs {
            let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if let range = run.audioTimeRange {
                let start = offset + range.start.seconds
                words.append(TimedWord(text: piece, start: start, end: start + range.duration.seconds))
            } else if !words.isEmpty {
                // Punctuation comes on its own, without a time.
                words[words.count - 1].text += piece
            }
        }
    }
}
