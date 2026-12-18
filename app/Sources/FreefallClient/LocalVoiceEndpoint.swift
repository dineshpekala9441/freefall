import Foundation

/// Segments the microphone's 40 ms PCM chunks into bounded utterances on the Mac.
/// Silence and partial recordings are discarded before a recognizer is called.
public struct LocalVoiceEndpoint {
    public enum Update {
        case waiting
        case audio(Data)
        case finished(recording: Data, tail: Data)
        case discarded
    }

    private var preRoll: [Data] = []
    private var recording = Data()
    private var voiced = 0
    private var quiet = 0
    private var streamed = false
    private let chunkBytes = 1_920
    private let silenceChunks: Int

    public init(silenceChunks: Int = 18) {
        self.silenceChunks = max(10, silenceChunks)
    }

    public mutating func reset() { self = Self(silenceChunks: silenceChunks) }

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
        let speech = power >= 0.000144 // RMS 0.012, approximately -38 dBFS
        if recording.isEmpty {
            preRoll.append(chunk)
            if preRoll.count > 8 { preRoll.removeFirst() }
            voiced = speech ? voiced + 1 : 0
            if voiced >= 3 {
                recording = preRoll.reduce(into: Data()) { $0.append($1) }
                preRoll.removeAll()
            }
            return .waiting
        }
        recording.append(chunk)
        if speech { voiced += 1; quiet = 0 } else { quiet += 1 }
        if quiet >= silenceChunks || recording.count >= 15 * 48_000 {
            let result = voiced >= 5 ? Update.finished(recording: recording, tail: chunk) : .discarded
            reset()
            return result
        }
        if streamed { return .audio(chunk) }
        if voiced >= 5 {
            streamed = true
            return .audio(recording)
        }
        return .waiting
    }
}
