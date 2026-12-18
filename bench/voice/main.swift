import Foundation

// Voice recognition benchmark: measures where in the audio stream the correct
// transcript first appears. Because the recognizer is causal, feeding faster
// than real time and indexing results by audio position is equivalent to a
// real-time run.
//
// Usage: benchvoice <wav-16k-mono-s16> <expected text>

func fold(_ s: String) -> String {
    s.lowercased().filter { $0.isLetter || $0.isNumber }
}

func loadWav(_ path: String) -> [Float]? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    guard data.count > 44 else { return nil }
    // Scan for the data chunk.
    var offset = 12
    while offset + 8 <= data.count {
        let chunkID = data[offset..<offset+4]
        let size = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) }
        if chunkID == Data("data".utf8) {
            let start = offset + 8
            let count = min(Int(size), data.count - start) / 2
            var floats = [Float]()
            floats.reserveCapacity(count)
            data.withUnsafeBytes { ptr in
                for i in 0..<count {
                    let sample = ptr.loadUnaligned(fromByteOffset: start + i * 2, as: Int16.self)
                    floats.append(Float(sample) / 32768.0)
                }
            }
            return floats
        }
        offset += 8 + Int(size) + (Int(size) % 2)
    }
    return nil
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: benchvoice <wav> <expected>")
    exit(2)
}
guard let pcm = loadWav(args[1]) else {
    print("cannot read wav")
    exit(2)
}
let expected = fold(args[2])
let modelDir = args.count > 3 ? args[3] : "Resources/Earlybird"

let benchStart = Date()
guard let model = try? EarlybirdModel(directory: URL(fileURLWithPath: modelDir)) else {
    print("model not found at \(modelDir)")
    exit(2)
}
let loadMs = Date().timeIntervalSince(benchStart) * 1000

let stream = model.makeStream()
let audioSec = Double(pcm.count) / 16000.0
let chunkSamples = 1600 // 100 ms
var firstCorrect: Double? = nil
var lastText = ""
var lastFullUpdate: EarlybirdUpdate? = nil
var inferStart = Date()
var offset = 0
while offset < pcm.count {
    let end = min(offset + chunkSamples, pcm.count)
    let chunk = Array(pcm[offset..<end])
    let updates = stream.feed(chunk, includeGuess: false)
    for update in updates {
        if !update.text.isEmpty { lastText = update.text; lastFullUpdate = update }
        if firstCorrect == nil, fold(update.text) == expected, !expected.isEmpty {
            firstCorrect = update.time
        }
    }
    offset = end
}
let wall = Date().timeIntervalSince(inferStart)

// Continue feeding silence so any trailing decode catches up — measures how
// much trailing audio the transcript still needed.
var tailNeeded: Double? = nil
if firstCorrect == nil {
    let silence = [Float](repeating: 0, count: 1600)
    for step in 0..<30 {
        for update in stream.feed(silence, includeGuess: false) {
            if !update.text.isEmpty { lastText = update.text }
            if firstCorrect == nil, fold(update.text) == expected, !expected.isEmpty {
                firstCorrect = update.time
                tailNeeded = update.time - audioSec
            }
        }
        if firstCorrect != nil { break }
        _ = step
    }
}

let leadMs = ((firstCorrect ?? -1) < 0 ? 0 : (audioSec - (firstCorrect ?? audioSec)) * 1000)
// Per-word confidence survey of the final update.
if let lastUpdate = lastFullUpdate {
    let words = lastUpdate.words.map { String(format: "%@:%.2f", $0.text, $0.confidence) }.joined(separator: " ")
    let minConf = lastUpdate.words.map(\.confidence).min() ?? 1
    print(String(format: "words=%s min_conf=%.2f", words, minConf))
}
print(String(format: "audio_sec=%.2f first_correct=%@ lead_ms=%.0f tail_ms=%@ rtf=%.2fx load_ms=%.0f final=%@",
             audioSec,
             firstCorrect.map { String(format: "%.2f", $0) } ?? "never",
             leadMs,
             tailNeeded.map { String(format: "%.0f", $0 * 1000) } ?? "-",
             audioSec / max(wall, 0.001),
             loadMs,
             lastText.replacingOccurrences(of: "\n", with: " ")))
