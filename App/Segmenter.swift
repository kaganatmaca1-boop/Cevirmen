import Accelerate

/// Streaming speech segmenter for 16 kHz mono Float audio (WhisperKit input).
/// - Adaptive noise floor via minimum statistics (robust in constant factory noise).
/// - Onset debounce rejects impacts/clangs; preroll keeps word starts.
/// - Live mode flushes on pauses; manual mode flushes only on `finish()` or the hard limit.
/// - Segments with too little speech are dropped so Whisper never sees pure noise/silence.
struct Segmenter {
    private let frame = 320                    // 20 ms
    private let preroll = 6400                 // 400 ms
    private let keepTail = 4800                // 300 ms trailing silence kept
    private let onsetFrames = 5                // 100 ms of voiced audio to start
    private let hangFrames = 35                // 700 ms pause ends a live segment
    private let minVoiced = 12                 // 240 ms of speech minimum
    private let manualGap = 16000              // manual: cap kept silence inside a segment (1 s)
    private let startMargin: Float = 10        // dB above floor to start
    private let keepMargin: Float = 6          // dB above floor to continue
    private let absMin: Float = -48            // dBFS absolute gate
    private let floorMax: Float = -30

    private var rem: [Float] = []
    private var buf: [Float] = []
    private var speaking = false
    private var floorDb: Float = -50
    private var warm = 0
    private var winMin: Float = 0
    private var winCount = 0
    private var onsetRun = 0
    private var silentRun = 0
    private var silentTail = 0
    private var voiced = 0
    private var frames = 0
    private var lastLive = true

    var currentSpeech: [Float] { speaking && voiced >= minVoiced ? buf : [] }

    init() {
        buf.reserveCapacity(400_000)
    }

    mutating func push(_ samples: [Float], live: Bool) -> [Float]? {
        lastLive = live
        let data: [Float]
        if rem.isEmpty {
            data = samples
        } else {
            data = rem + samples
            rem.removeAll(keepingCapacity: true)
        }
        var i = 0
        while i + frame <= data.count {
            let at = i
            i += frame
            if let out = step(data, at: at, live: live) {
                if i < data.count { rem = Array(data[i...]) }
                return out
            }
        }
        if i < data.count { rem = Array(data[i...]) }
        return nil
    }

    mutating func finish() -> [Float]? {
        var result: [Float]?
        if rem.count >= frame {
            let data = rem
            rem.removeAll(keepingCapacity: true)
            var i = 0
            while i + frame <= data.count {
                let at = i
                i += frame
                if let out = step(data, at: at, live: lastLive) { result = out; break }
            }
        }
        rem.removeAll(keepingCapacity: true)
        if result == nil, speaking { result = emit() }
        buf.removeAll(keepingCapacity: true)
        speaking = false
        onsetRun = 0; silentRun = 0; silentTail = 0; voiced = 0; frames = 0
        return result
    }

    // MARK: - Internals

    private mutating func step(_ data: [Float], at: Int, live: Bool) -> [Float]? {
        var ms: Float = 0
        data.withUnsafeBufferPointer { p in
            vDSP_measqv(p.baseAddress! + at, 1, &ms, vDSP_Length(frame))
        }
        let db = 10 * log10(ms + 1e-10)
        updateFloor(db)

        let margin = speaking ? keepMargin : startMargin
        let isVoiced = warm >= 10 && db > max(floorDb + margin, absMin)

        if !speaking {
            buf.append(contentsOf: data[at..<(at + frame)])
            onsetRun = isVoiced ? onsetRun + 1 : 0
            if onsetRun >= onsetFrames {
                speaking = true
                voiced = onsetRun
                frames = onsetRun
                silentRun = 0
                silentTail = 0
            } else if buf.count > preroll * 2 {
                buf.removeFirst(buf.count - preroll)
            }
            return nil
        }

        frames += 1
        if isVoiced {
            voiced += 1
            silentRun = 0
            silentTail = 0
            buf.append(contentsOf: data[at..<(at + frame)])
        } else {
            silentRun += 1
            if !live && silentRun * frame > manualGap {
                // manual mode: don't keep long silences inside the segment
            } else {
                silentTail += frame
                buf.append(contentsOf: data[at..<(at + frame)])
            }
        }

        let maxLen = live ? 160_000 : 400_000
        let softLen = maxLen * 7 / 10
        let pauseEnd = live && silentRun >= hangFrames
        let softCut = live && buf.count >= softLen && silentRun >= 8
        let hardCut = buf.count >= maxLen
        if pauseEnd || softCut || hardCut {
            let out = emit()
            if hardCut && !pauseEnd && !softCut {
                // continuous speech: keep going in a fresh segment
                speaking = true
                onsetRun = 0
                voiced = 0
                frames = 0
                silentRun = 0
                silentTail = 0
                buf.removeAll(keepingCapacity: true)
            } else {
                speaking = false
                onsetRun = 0
                let keep = min(preroll, buf.count)
                buf = Array(buf.suffix(keep))
                voiced = 0; frames = 0; silentRun = 0; silentTail = 0
            }
            return out
        }
        return nil
    }

    /// Builds the output segment from the buffer; nil when it lacks enough speech.
    private func emit() -> [Float]? {
        guard voiced >= minVoiced, voiced * 8 >= frames else { return nil }
        var out = buf
        if silentTail > keepTail { out.removeLast(silentTail - keepTail) }
        return out.isEmpty ? nil : out
    }

    /// Minimum-statistics noise floor: tracks the quietest frame per second,
    /// drops fast, rises slowly. Works with constant loud background noise.
    private mutating func updateFloor(_ db: Float) {
        if warm < 10 {
            winMin = warm == 0 ? db : min(winMin, db)
            floorDb = min(max(winMin, -90), floorMax)
            warm += 1
            if warm == 10 { winMin = db; winCount = 0 }
            return
        }
        winMin = winCount == 0 ? db : min(winMin, db)
        winCount += 1
        if db < floorDb {
            floorDb += (db - floorDb) * 0.1
        }
        if winCount >= 50 {
            if winMin > floorDb { floorDb += (winMin - floorDb) * 0.3 }
            floorDb = min(floorDb, floorMax)
            winCount = 0
        }
    }
}
