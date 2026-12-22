import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Delimit one utterance at a time. Only its audio and a short pre-roll go to ASR.
public struct InstaBoxSpeech {
    private var pause = SpeechPause()
    private var onset: TimeInterval?
    private var voicedDuration: TimeInterval = 0
    private var previous: TimeInterval?

    public init() {}

    public mutating func sample(rms: Float, at time: TimeInterval) -> TimeInterval? {
        pause.sample(rms: rms, at: time)
        let delta = time - (previous ?? time)
        previous = time
        if pause.voicedNow, rms > 0.009 {
            if onset == nil { onset = time }
            voicedDuration += min(0.05, max(0, delta))
        }
        guard let onset, pause.isQuiet(at: time) else { return nil }
        defer {
            self.onset = nil
            voicedDuration = 0
        }
        guard voicedDuration >= 0.09 else { return nil }
        return time - onset + 0.25
    }

    static func request(wav: Data, port: Int, bearer: String) throws -> URLRequest {
        guard (1...65535).contains(port), !wav.isEmpty,
              let url = URL(string: "http://127.0.0.1:\(port)/v1/audio/transcriptions") else {
            throw URLError(.badURL)
        }
        let boundary = "BlinkDive-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\n".utf8)
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !bearer.isEmpty { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        return request
    }

    public static func transcribe(wav: Data, port: Int, bearer: String) async throws -> String {
        struct Transcript: Decodable { let text: String }
        let request = try request(wav: wav, port: port, bearer: bearer)
        let session = URLSession(configuration: .ephemeral, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Transcript.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
