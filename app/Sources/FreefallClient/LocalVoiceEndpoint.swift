import Foundation

/// Segments the microphone's 40 ms PCM chunks into bounded utterances on the Mac.
/// Silence and partial recordings are discarded before a recognizer is called.
public struct LocalVoiceEndpoint {
    private var preRoll: [Data] = []
    private var recording = Data()
    private var voiced = 0
    private var quiet = 0
    private let chunkBytes = 1_920

    public init() {}

    public mutating func reset() { self = Self() }

    public mutating func append(_ chunk: Data) -> Data? {
        guard chunk.count == chunkBytes else { return nil }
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
            return nil
        }
        recording.append(chunk)
        if speech { voiced += 1; quiet = 0 } else { quiet += 1 }
        guard quiet >= 18 || recording.count >= 15 * 48_000 else { return nil }
        let result = voiced >= 5 ? recording : nil
        reset()
        return result
    }
}
