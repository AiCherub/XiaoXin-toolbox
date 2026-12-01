import Foundation
import AVFoundation
import SoundAnalysis

// Adaptive Dynamic mode: listens to what is playing and says how much of it is speech vs music,
// using Apple's built-in on-device sound classifier (SoundAnalysis, no network). This plays the
// role of Dolby's "Media Intelligence", which on Windows steers the Dynamic profile's dialogue
// enhancer, volume leveler and Intelligent EQ. It is our own approximation, not Dolby's algorithm.

/// What Dynamic currently hears. `speech` is 0 (music) … 1 (speech), smoothed over a few seconds.
public struct DynamicContent: Equatable, Sendable {
    public var speech: Float
    public var kind: Kind
    public enum Kind: String, Sendable { case speech, music, mixed }

    static func kind(for s: Float) -> Kind { s > 0.65 ? .speech : s < 0.35 ? .music : .mixed }
}

/// Feeds mono audio to SNAudioStreamAnalyzer on its own queue and reports (speech, music)
/// confidences for each 3-second window.
@available(macOS 14.2, *)
final class ContentAnalyzer: NSObject, SNResultsObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.thinkbook.content-analysis", qos: .utility)
    private let format: AVAudioFormat
    private let analyzer: SNAudioStreamAnalyzer
    private var position: AVAudioFramePosition = 0
    private var recentRMS: Float = 0
    private let onScores: @Sendable (_ speech: Float, _ music: Float, _ audible: Bool) -> Void

    static let speechLabels = ["speech", "whispering", "shout"]
    static let musicLabels = ["music", "singing", "choir_singing", "rapping", "orchestra", "piano", "guitar",
                              "electric_guitar", "acoustic_guitar", "drum_kit", "drum", "bass_guitar",
                              "keyboard_musical", "brass_instrument", "bowed_string_instrument", "wind_instrument"]

    init?(sampleRate: Double, onScores: @escaping @Sendable (Float, Float, Bool) -> Void) {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return nil }
        format = f
        analyzer = SNAudioStreamAnalyzer(format: f)
        self.onScores = onScores
        super.init()
        do {
            let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
            req.overlapFactor = 0          // one 3 s window at a time: half the work of 50% overlap
            try analyzer.add(req, withObserver: self)
        } catch { return nil }
    }

    /// Copies `count` mono samples and analyses them off the caller's thread.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buf.frameLength = AVAudioFrameCount(samples.count)
            var sum: Float = 0
            samples.withUnsafeBufferPointer { src in
                buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
                for v in src { sum += v * v }
            }
            recentRMS = sqrt(sum / Float(samples.count))
            analyzer.analyze(buf, atAudioFramePosition: position)
            position += AVAudioFramePosition(samples.count)
        }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        func conf(_ ids: [String]) -> Float {
            Float(ids.compactMap { r.classification(forIdentifier: $0)?.confidence }.max() ?? 0)
        }
        onScores(conf(Self.speechLabels), conf(Self.musicLabels), recentRMS > 0.003)   // ~ -50 dBFS
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {}
}
