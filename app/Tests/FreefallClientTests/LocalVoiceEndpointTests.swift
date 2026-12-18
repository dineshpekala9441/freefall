import Foundation
import FreefallClient
import Testing

@Suite struct LocalVoiceEndpointTests {
    private let silence = PCMChunker.littleEndian(Array(repeating: 0, count: 960))
    private let voice = PCMChunker.littleEndian(Array(repeating: 2_000, count: 960))

    @Test func segmentsOnlyAfterSpeechAndSilence() {
        var endpoint = LocalVoiceEndpoint()
        for _ in 0..<50 { #expect(endpoint.append(silence) == nil) }
        for _ in 0..<8 { #expect(endpoint.append(voice) == nil) }
        for _ in 0..<17 { #expect(endpoint.append(silence) == nil) }
        let recording = endpoint.append(silence)
        #expect(recording != nil)
        #expect(recording?.count == 31 * silence.count)
        for _ in 0..<20 { #expect(endpoint.append(silence) == nil) }
    }

    @Test func ignoresBriefNoiseAndDiscardsIncompleteRecordingOnStop() {
        var endpoint = LocalVoiceEndpoint()
        for _ in 0..<3 { #expect(endpoint.append(voice) == nil) }
        for _ in 0..<18 { #expect(endpoint.append(silence) == nil) }
        for _ in 0..<8 { #expect(endpoint.append(voice) == nil) }
        endpoint.reset()
        for _ in 0..<30 { #expect(endpoint.append(silence) == nil) }
    }

    @Test func streamsSpeechWhileRecordingAndCompletesAtTheFastEndpoint() {
        var endpoint = LocalVoiceEndpoint(silenceChunks: 12)
        var streamed = Data()
        var recording: Data?
        for chunk in Array(repeating: silence, count: 8) + Array(repeating: voice, count: 8) + Array(repeating: silence, count: 12) {
            switch endpoint.ingest(chunk) {
            case .audio(let data): streamed.append(data)
            case .finished(let full, let tail):
                #expect(!streamed.isEmpty)
                streamed.append(tail)
                recording = full
            case .waiting, .discarded: break
            }
        }
        #expect(recording == streamed)
        #expect(streamed.count == 25 * voice.count)
    }

    @Test func hearsQuietWordsAndWithdrawsShortPauseOnContinuation() {
        var endpoint = LocalVoiceEndpoint(silenceChunks: 17)
        let quietWord = PCMChunker.littleEndian(Array(repeating: 210, count: 960))
        for _ in 0..<12 { #expect(endpoint.append(silence) == nil) }
        for chunk in [quietWord, silence, quietWord, silence, quietWord, quietWord] {
            #expect(endpoint.append(chunk) == nil)
        }
        for _ in 0..<6 { #expect(endpoint.append(silence) == nil) }
        endpoint.preferShortPause()
        #expect(endpoint.append(quietWord) == nil)
        for _ in 0..<16 { #expect(endpoint.append(silence) == nil) }
        #expect(endpoint.append(silence) != nil)
    }

    @Test func recognizedShortcutCanFinishIn360Milliseconds() {
        var endpoint = LocalVoiceEndpoint(silenceChunks: 17)
        for _ in 0..<8 { #expect(endpoint.append(voice) == nil) }
        for _ in 0..<8 { #expect(endpoint.append(silence) == nil) }
        endpoint.preferShortPause()
        #expect(endpoint.append(silence) != nil)
    }
}
