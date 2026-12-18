import Foundation

/// Segments the microphone's 40 ms PCM chunks into bounded utterances on the Mac.
/// Keep enough pre-roll to include soft consonants before the first voiced vowel.
public struct LocalVoiceEndpoint {
    public enum Update {
        case waiting
        case audio(Data)
        case finished(recording: Data, tail: Data)
        case discarded
    }

    private var preRoll: [Data] = []
    private var recording = Data()
    public var isRecording: Bool { !recording.isEmpty }
    private var onset: [Bool] = []
    private var noiseDB = -56.0
    private var shortcut = false
    private var voiced = 0
    private var quiet = 0
    private var streamed = false
    private let chunkBytes = 1_920
    private let silenceChunks: Int

    public init(silenceChunks: Int = 18) {
        self.silenceChunks = max(10, silenceChunks)
    }

    public mutating func reset() { self = Self(silenceChunks: silenceChunks) }

    /// A completed short command was recognized during this pause. Resumed
    /// speech withdraws the hint before the recording can be submitted.
    public mutating func preferShortPause() {
        if streamed && quiet >= 4 { shortcut = true }
    }

    public mutating func append(_ chunk: Data) -> Data? {
        if case .finished(let recording, _) = ingest(chunk) { return recording }
        return nil
    }

    /// Deliver PCM as speech arrives, so an authenticated local recognizer can
    /// begin transcribing during the final pause. The full recording is also
    /// available for recognizers that only accept completed utterances.
    public mutating func ingest(_ chunk: Data) -> Update {
        guard chunk.count == chunkBytes else { return .waiting }
        let power = chunk.withUnsafeBytes { raw in
            (0..<(raw.count / 2)).reduce(0.0) { sum, i in
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
                return sum + sample * sample
            } / Double(raw.count / 2)
        }
        let db = 10 * log10(max(power, 1e-9))
        if recording.isEmpty {
            let speech = db >= max(-47, noiseDB + 10)
            if !speech {
                noiseDB += 0.12 * (max(-70, db) - noiseDB)
            }
            preRoll.append(chunk)
            if preRoll.count > 8 { preRoll.removeFirst() }
            // Brief gaps between consonants and vowels still count as one onset.
            onset.append(speech)
            if onset.count > 5 { onset.removeFirst() }
            voiced = onset.filter { $0 }.count
            if voiced >= 3 {
                recording = preRoll.reduce(into: Data()) { $0.append($1) }
                preRoll.removeAll()
            }
            return .waiting
        }
        recording.append(chunk)
        // Softer word endings may fall below the threshold used to start.
        if db >= max(-51, noiseDB + 6) {
            voiced += 1
            quiet = 0
            shortcut = false
        } else {
            quiet += 1
        }
        let pause = shortcut ? 9 : silenceChunks
        let tooLong = recording.count >= 30 * 48_000
        if quiet >= pause || tooLong {
            let result = voiced >= 4 && !tooLong ? Update.finished(recording: recording, tail: chunk) : .discarded
            let floor = noiseDB
            reset()
            noiseDB = floor
            return result
        }
        if streamed { return .audio(chunk) }
        if voiced >= 4 {
            streamed = true
            return .audio(recording)
        }
        return .waiting
    }
}
