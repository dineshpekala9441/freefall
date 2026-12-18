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
}
