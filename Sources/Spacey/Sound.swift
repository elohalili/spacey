import AppKit

/// Space-themed sounds, synthesized at launch (no audio files to ship).
enum CosmicSound {
    private static let rate = 44_100.0
    private static var playing: [NSSound] = []   // NSSound must stay alive while it plays

    /// Bright, shimmering arpeggio that floats away in an echo — "all done".
    static let success: Data = render(seconds: 2.6) { buf in
        // E major add9, rising: soft bells with a little detuned shimmer.
        let notes: [(Double, Double, Double)] = [   // (Hz, start s, gain)
            (659.25, 0.00, 0.55), (987.77, 0.09, 0.50), (1318.51, 0.18, 0.45), (1661.22, 0.27, 0.40), (2489.02, 0.40, 0.18),
        ]
        for (f, t0, g) in notes { bell(&buf, f: f, at: t0, gain: g, decay: 0.7) }
        pad(&buf, f: 329.63, at: 0, gain: 0.16, length: 1.6)     // low E swell underneath
        sweep(&buf, from: 1800, to: 5200, at: 0.05, length: 0.9, gain: 0.05)   // faint "sparkle" glide
        echo(&buf, delay: 0.19, feedback: 0.38, taps: 5)
    }

    /// Low, soft two-note descent with a wobble — "something needs a look".
    static let failure: Data = render(seconds: 2.0) { buf in
        bell(&buf, f: 392.00, at: 0.00, gain: 0.5, decay: 0.45, bend: -0.02, wobble: 5.5)
        bell(&buf, f: 293.66, at: 0.20, gain: 0.55, decay: 0.7, bend: -0.04, wobble: 4.5)
        pad(&buf, f: 146.83, at: 0.05, gain: 0.14, length: 1.2)
        echo(&buf, delay: 0.23, feedback: 0.32, taps: 4)
    }

    static func play(_ data: Data) {
        guard let s = NSSound(data: data) else { return }
        s.volume = 0.8
        playing.append(s)
        s.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { playing.removeAll { $0 === s } }
    }

    // MARK: Synthesis

    private static func bell(_ b: inout [Double], f: Double, at t0: Double, gain: Double, decay: Double,
                             bend: Double = 0, wobble: Double = 0) {
        let start = Int(t0 * rate)
        let n = min(b.count - start, Int((decay * 6) * rate))
        guard n > 0 else { return }
        var ph1 = 0.0, ph2 = 0.0, ph3 = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            let fm = f * (1 + bend * min(1, t / 0.4)) * (1 + (wobble > 0 ? 0.006 * sin(2 * .pi * wobble * t) : 0))
            ph1 += 2 * .pi * fm / rate
            ph2 += 2 * .pi * fm * 2.0016 / rate      // slightly sharp octave: shimmer
            ph3 += 2 * .pi * fm * 3.011 / rate
            let attack = min(1, t / 0.006)
            let env = attack * attack * exp(-t / decay)
            let v = sin(ph1) + 0.28 * sin(ph2) * exp(-t / (decay * 0.6)) + 0.08 * sin(ph3) * exp(-t / (decay * 0.3))
            b[start + i] += gain * env * v
        }
    }

    private static func pad(_ b: inout [Double], f: Double, at t0: Double, gain: Double, length: Double) {
        let start = Int(t0 * rate), n = min(b.count - start, Int(length * rate))
        guard n > 0 else { return }
        for i in 0..<n {
            let t = Double(i) / rate, x = t / length
            let env = sin(.pi * min(1, x * 2.2)) * (1 - x)           // swell in, fade out, no clicks
            let v = sin(2 * .pi * f * t) + 0.5 * sin(2 * .pi * f * 1.5 * t + 0.3 * sin(2 * .pi * 0.7 * t))
            b[start + i] += gain * max(0, env) * v
        }
    }

    private static func sweep(_ b: inout [Double], from f0: Double, to f1: Double, at t0: Double, length: Double, gain: Double) {
        let start = Int(t0 * rate), n = min(b.count - start, Int(length * rate))
        guard n > 0 else { return }
        var ph = 0.0
        for i in 0..<n {
            let x = Double(i) / Double(n)
            ph += 2 * .pi * (f0 + (f1 - f0) * x * x) / rate
            b[start + i] += gain * sin(.pi * x) * sin(.pi * x) * sin(ph)
        }
    }

    private static func echo(_ b: inout [Double], delay: Double, feedback: Double, taps: Int) {
        let d = Int(delay * rate)
        let dry = b
        for k in 1...taps {
            let g = pow(feedback, Double(k)), off = d * k
            guard off < b.count else { break }
            for i in 0..<(b.count - off) { b[i + off] += g * dry[i] }
        }
    }

    private static func render(seconds: Double, _ build: (inout [Double]) -> Void) -> Data {
        var buf = [Double](repeating: 0, count: Int(seconds * rate))
        build(&buf)
        // Normalize, then fade the very end to silence.
        let peak = buf.map(abs).max() ?? 1
        let fade = Int(0.25 * rate)
        var pcm = Data(capacity: buf.count * 2)
        for (i, v) in buf.enumerated() {
            var x = v / max(peak, 1e-9) * 0.7
            if i > buf.count - fade { x *= Double(buf.count - i) / Double(fade) }
            var s = Int16(max(-1, min(1, x)) * 32767).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        return wav(pcm)
    }

    private static func wav(_ pcm: Data) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + pcm.count)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }
}
