import SwiftUI
import AVFoundation
import WhisperKit
import MLXLMCommon
import NaturalLanguage
import MLX
import os

@main struct SesKopruApp: App {
    @StateObject private var studio = Studio()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            ContentView(studio:studio)
                .task { studio.activate() }
                .onChange(of:phase) { _, p in
                    if p == .active { studio.activate() }
                    if p == .background { studio.suspend() }
                }
                .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
                    if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                        studio.stop()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    studio.relieve()
                }
        }
    }
}

@MainActor final class Studio: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var ready = false
    @Published var loading = false
    @Published var paused = false
    @Published var canPause = false
    @Published var listening = false
    @Published var busy = false
    @Published var denied = false
    @Published var status = ""
    @Published var stage = ""
    @Published var amount = ""
    @Published var rate = ""
    @Published var eta = ""
    @Published var fraction = 0.0
    @Published var level: Float = 0
    @Published var waveform = [Float](repeating:0,count:44)
    @Published var queueCount = 0
    @Published var speakingID: UUID?
    @Published var activeLanguage: Lang?
    @Published var partial = ""
    @Published var rows = [Line]()
    @Published var photo: Photo?
    @Published var live = true { didSet { saveSettings() } }
    @Published var automatic = false { didSet { saveSettings() } }
    @Published var autoSpeak = false { didSet { saveSettings() } }
    @Published var haptics = true {
        didSet {
            saveSettings()
            if initialized, haptics, !oldValue { Haptic.play(.medium) }
        }
    }
    @Published var remember = false { didSet { saveSettings(); persist() } }
    @Published var speed = 0.48 { didSet { saveSettings() } }
    // Size of the Whisper files left by earlier releases, empty when there are none.
    @Published var oldModel = ""
    @Published var source: Lang = .tr {
        didSet { if source == target && source != oldValue { target = oldValue }; saveSettings() }
    }
    @Published var target: Lang = .zh {
        didSet { if source == target && target != oldValue { source = oldValue }; saveSettings() }
    }
    let sizeLabel = "1,64 GB"
    private var pair: Pair { Pair(from:source,to:target) }
    private var installed: Bool { UserDefaults.standard.bool(forKey:"turboInstalled") }
    private var kit: WhisperKit?
    private var model: ModelContainer?
    private var opening: Task<ModelContainer,Error>?
    private var tight = false
    private var setup: Task<Void,Never>?
    private var setupID = UUID()
    private var meter = Meter()
    private var resumed = false
    private var started = false
    private var active = true
    private var recording = UUID()
    private var held = false
    private var asking = false
    private var splitter = Segmenter()
    private var raw = [Float]()
    private var previewID = UUID()
    private var previewCount = 0
    private var previewTask: Task<Void,Never>?
    private var inputPair = Pair(from:.tr,to:.zh)
    private var detect = false
    private var speaker = AVSpeechSynthesizer()
    private var spoken: AVSpeechUtterance?
    private var muteUntil = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var lastBar = 0.0
    private struct Job {
        var audio: [Float]?
        var text: String
        var pair: Pair
        var auto = false
        var replacing: UUID?
    }
    private var pending = [Job]()
    private var processing: Task<Void,Never>?
    private var runningID: UUID?
    private let history = URL.applicationSupportDirectory.appendingPathComponent("History.json")
    private var initialized = false

    override init() {
        super.init()
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["live":true,"automatic":true,"haptics":true,"speechRate":0.48])
        let a = Lang(rawValue:defaults.string(forKey:"source") ?? "") ?? .tr
        let b = Lang(rawValue:defaults.string(forKey:"target") ?? "") ?? .zh
        source = a
        target = b != a ? b : (a == .tr ? .zh : .tr)
        live = true
        automatic = defaults.bool(forKey:"automatic")
        haptics = defaults.bool(forKey:"haptics")
        autoSpeak = defaults.bool(forKey:"autoSpeak")
        speed = defaults.double(forKey:"speechRate")
        remember = defaults.bool(forKey:"remember")
        if remember, let data = try? Data(contentsOf:history), let saved = try? JSONDecoder().decode([Line].self,from:data) {
            rows = Array(saved.suffix(150))
        }
        speaker.delegate = self
        initialized = true
    }
    private func saveSettings() {
        guard initialized else { return }
        let d = UserDefaults.standard
        d.set(source.rawValue, forKey:"source"); d.set(target.rawValue, forKey:"target")
        d.set(live,forKey:"live"); d.set(automatic,forKey:"automatic")
        d.set(autoSpeak,forKey:"autoSpeak"); d.set(remember,forKey:"remember")
        d.set(haptics,forKey:"haptics"); d.set(speed,forKey:"speechRate")
    }
    private func persist() {
        guard initialized else { return }
        guard remember else { try? FileManager.default.removeItem(at:history); return }
        do {
            let saved = rows.filter { !$0.failed && !$0.target.isEmpty && $0.id != runningID }
            try JSONEncoder().encode(saved.suffix(150)).write(to:history,options:[.atomic,.completeFileProtection])
            var url = history
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try url.setResourceValues(v)
        } catch { status = "Geçmiş kaydedilemedi." }
    }
    func swap() { source = target }
    private let modelRoot = URL.applicationSupportDirectory.appendingPathComponent("Models", isDirectory:true)
    private var oldFolders: [URL] {
        ["models/argmaxinc/whisperkit-coreml/openai_whisper-base","models/openai/whisper-base",
         "models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3"].map { modelRoot.appendingPathComponent($0) }
    }
    private func measureOldModel() {
        var bytes = 0
        for folder in oldFolders {
            let files = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.fileSizeKey])
            while let file = files?.nextObject() as? URL {
                bytes += (try? file.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0
            }
        }
        oldModel = bytes == 0 ? "" : bytes < 1_000_000_000 ? "\(max(1,bytes / 1_000_000)) MB"
            : String(format:"%.2f GB",Double(bytes) / 1e9).replacingOccurrences(of:".",with:",")
    }
    func removeOldModel() {
        for folder in oldFolders where FileManager.default.fileExists(atPath:folder.path) {
            do { try FileManager.default.removeItem(at:folder) }
            catch { status = "Eski model silinemedi. \(error.localizedDescription)" }
        }
        measureOldModel()
    }
    func activate() {
        active = true
        measureOldModel()
        denied = AVAudioApplication.shared.recordPermission == .denied
        if !denied && status == "Mikrofon izni kapalı" { status = "" }
        if !started || resumed {
            let retry = resumed
            started = true
            resumed = false
            if retry || installed { prepare() }
        }
        warm()
    }

    // MARK: Memory
    // Whisper and Hy-MT3 stay loaded together. Only when memory is short is Whisper dropped; it reloads on its next use.
    private var roomy: Bool { os_proc_available_memory() > 1_500_000_000 }
    private func translator() async throws -> ModelContainer {
        if let model { return model }
        if let opening { return try await opening.value }
        let root = modelRoot
        let task = Task { try await Models.translation(at:root) }
        opening = task
        defer { opening = nil }
        let loaded = try await task.value
        model = loaded
        return loaded
    }
    private func warm() {
        guard ready, active, model == nil, opening == nil, processing == nil, roomy else { return }
        Task { _ = try? await translator() }
    }
    func relieve() {
        if processing == nil { model = nil } else { tight = true }
        MLX.Memory.clearCache()
    }
    func suspend() {
        active = false
        if loading { resumed = true; pause() }
        endRecording(cancel:true)
        silence()
        pending.removeAll()
        queueCount = 0
        processing?.cancel()
        if let id = runningID { fail(id) }
        UIApplication.shared.isIdleTimerDisabled = false
    }
    private func progress(_ name:String, _ count:Int64, _ total:Int64, _ token:UUID) {
        guard token == setupID, canPause else { return }
        meter.update(bytes:count,total:total,now:now)
        stage = name
        fraction = meter.fraction; amount = meter.amount
        rate = meter.rate; eta = meter.eta
        if count == total { stage = "Dosyalar doğrulanıyor" }
    }
    func pause() {
        guard loading else { return }
        canPause = false
        paused = true
        setup?.cancel()
    }
    func prepare() {
        guard active, !loading, !ready else { return }
        loading = true; paused = false; canPause = true
        status = ""; stage = "Dosyalar kontrol ediliyor"
        rate = ""; eta = ""; meter = Meter()
        UIApplication.shared.isIdleTimerDisabled = true
        let token = UUID()
        setupID = token
        setup = Task {
            defer {
                loading = false; canPause = false
                UIApplication.shared.isIdleTimerDisabled = listening
                setup = nil
                if resumed && active { resumed = false; prepare() }
            }
            do {
                var root = URL.applicationSupportDirectory.appendingPathComponent("Models", isDirectory:true)
                try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
                var v = URLResourceValues()
                v.isExcludedFromBackup = true
                try root.setResourceValues(v)
                guard let index = Bundle.main.url(forResource:"Models",withExtension:"json") else { throw InterpreterError.model }
                let files = try Models.files(at:root,manifest:Data(contentsOf:index))
                try await Transfer.fetch(files) { [weak self] name, bytes, total in
                    Task { @MainActor [weak self] in self?.progress(name,bytes,total,token) }
                }
                try Task.checkCancellation()
                canPause = false; fraction = 1; eta = ""; rate = ""
                stage = "Whisper hazırlanıyor"
                if kit == nil { kit = try await Models.whisper(at:root,first:!installed) }
                try Task.checkCancellation()
                ready = true; stage = ""; status = ""
                warm()
                UserDefaults.standard.set(true,forKey:"turboInstalled")
            } catch {
                if Task.isCancelled { stage = "Duraklatıldı"; rate = ""; eta = "" }
                else { status = error.localizedDescription; stage = "Kurulum tamamlanamadı"; rate = ""; eta = "" }
            }
        }
    }


    func hold(_ language:Lang) {
        guard !asking, !listening, ready else { return }
        held = true
        begin(language == source ? pair : pair.reversed, handsFree:false)
    }
    func release(cancel:Bool) {
        guard held else { return }
        endRecording(cancel:cancel)
    }
    func toggle() {
        if listening || asking { stop() }
        else if ready { held = false; begin(pair, handsFree:true) }
    }
    func stop() { endRecording(cancel:false) }

    private func begin(_ direction:Pair, handsFree:Bool) {
        guard let processor = kit?.audioProcessor, active else { return }
        silence()
        muteUntil = 0
        Haptic.prepare()
        asking = true
        let token = UUID()
        recording = token
        status = ""
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard recording == token else { return }
            asking = false
            denied = !allowed
            guard allowed else { held = false; status = "Mikrofon izni kapalı"; return }
            guard active, handsFree || held else { return }
            raw.removeAll(keepingCapacity:true)
            splitter = Segmenter()
            inputPair = direction
            detect = automatic
            previewCount = 0
            previewID = UUID()
            partial = ""
            waveform = Array(repeating:0,count:44)
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode:.default, options:[.defaultToSpeaker,.allowBluetooth])
                // iOS mutes haptics while the microphone is open unless this is set first.
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                let audible = session.allowHapticsAndSystemSoundsDuringRecording
                if !audible { Haptic.play(.medium) }
                try session.setActive(true)
                try processor.startRecordingLive(inputDeviceID:nil) { [weak self, weak engine = self.kit] samples in
                    guard let processor = engine?.audioProcessor else { return }
                    if processor.audioSamples.count > 48000 { processor.purgeAudioSamples(keepingLast:1600) }
                    Task { @MainActor [weak self] in
                        guard let self, self.listening, self.recording == token else { return }
                        self.consume(samples)
                    }
                }
                // WhisperKit configures the session again while starting.
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                listening = true
                activeLanguage = automatic ? nil : direction.from
                UIApplication.shared.isIdleTimerDisabled = true
                if audible { Haptic.play(.medium) }
            } catch {
                held = false
                processor.stopRecording()
                status = "Mikrofon açılamadı. \(error.localizedDescription)"
            }
        }
    }

    private func consume(_ samples:[Float]) {
        guard !samples.isEmpty, spoken == nil, now >= muteUntil else { return }
        if now - lastBar > 0.035 {
            let rms = sqrt(samples.reduce(Float(0)) { $0 + $1*$1 } / Float(samples.count))
            level = min(1,max(0,(20 * log10(max(rms,0.00001)) + 56) / 46))
            waveform = Array(waveform.dropFirst()) + [level]
            lastBar = now
        }
        if held || !live {
            raw += samples
            if raw.count >= 400000 { stop(); return }
            showPreview(raw)
        } else {
            if let chunk = splitter.push(samples,live:true) {
                finishSegment(chunk)
            } else { showPreview(splitter.currentSpeech) }
        }
    }

    private func showPreview(_ samples:[Float]) {
        guard samples.count >= 11200, samples.count - previewCount >= 9600,
              previewTask == nil, !recognizing, let kit else { return }
        let token = previewID
        let direction = inputPair
        let auto = detect
        previewCount = samples.count
        previewTask = Task {
            defer { previewTask = nil }
            do {
                let (value, actual) = try await Models.recognize(samples,kit:kit,pair:direction,auto:auto)
                guard token == previewID, listening, !Task.isCancelled else { return }
                partial = value
                activeLanguage = actual.from
            } catch { /* A later, longer segment is authoritative. */ }
        }
    }
    private func finishSegment(_ samples:[Float]) {
        previewID = UUID()
        previewCount = 0
        previewTask?.cancel()
        guard samples.count >= 3200, samples.contains(where:{ abs($0) > 0.004 }) else {
            partial = ""; status = "Ses algılanmadı."; return
        }
        enqueue(Job(audio:samples,text:"",pair:inputPair,auto:detect))
    }
    private func endRecording(cancel:Bool) {
        recording = UUID()
        asking = false
        let manual = held || !live
        held = false
        guard listening else { return }
        listening = false
        kit?.audioProcessor.stopRecording()
        previewID = UUID()
        previewTask?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        level = 0
        activeLanguage = nil
        if cancel { partial = "" }
        else if manual { finishSegment(raw) }
        else if let audio = splitter.finish() { finishSegment(audio) }
        else if !busy { partial = "" }
        raw.removeAll()
        splitter = Segmenter()
        if spoken == nil { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
        Haptic.play(cancel ? .rigid : .light)
    }

    func translate(_ text:String) {
        var direction = pair
        if automatic {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if let match = recognizer.languageHypotheses(withMaximum:1).first, match.value > 0.55 {
                direction = direction.oriented(match.key.rawValue)
            }
        }
        enqueue(Job(text:text,pair:direction))
    }
    func retranslate(_ text:String,line:Line) {
        enqueue(Job(text:text,pair:Pair(from:line.from,to:line.to),replacing:line.id))
    }
    private var recognizing = false
    private func enqueue(_ job:Job) {
        guard ready, active else { return }
        guard job.text.count <= 600 else { status = "En fazla 600 karakter."; return }
        guard job.audio != nil || !job.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        status = ""
        pending.append(job)
        queueCount = pending.count
        if queueCount >= 6 && listening { endRecording(cancel:true); status = "Sıra doldu. Dinleme durdu." }
        guard processing == nil else { return }
        busy = true
        processing = Task {
            defer { finishProcessing() }
            while active, !pending.isEmpty, !Task.isCancelled {
                let item = pending.removeFirst()
                queueCount = pending.count
                await run(item)
            }
        }
    }
    private func finishProcessing() {
        processing = nil; busy = false; recognizing = false; runningID = nil
        if !listening { partial = "" }
        if tight { tight = false; model = nil; MLX.Memory.clearCache() }
        if !pending.isEmpty && active {
            let deferred = pending
            pending.removeAll()
            deferred.forEach { enqueue($0) }
        }
    }

    // MARK: Photo
    func read(_ image:UIImage) {
        let next = Photo(image)
        photo = next
        Task {
            // Only an earlier photo can still be running here; the camera is closed to speech jobs.
            if let running = processing { running.cancel(); await running.value }
            guard photo?.id == next.id else { return }
            guard ready, active, !listening, processing == nil else { photo?.stage = .failed; return }
            busy = true
            processing = Task {
                defer { finishProcessing() }
                await translate(next)
            }
        }
    }
    func closePhoto() {
        guard let open = photo else { return }
        photo = nil
        if open.stage == .reading || open.stage == .translating { processing?.cancel() }
    }
    private func translate(_ job:Photo) async {
        recognizing = true
        defer {
            MLX.Memory.clearCache()
            recognizing = false
        }
        do {
            guard let kit, let picture = job.image.cgImage else { throw InterpreterError.model }
            var blocks = try await Task.detached(priority:.userInitiated) { try Reader.read(picture) }.value
            try Task.checkCancellation()
            guard photo?.id == job.id else { return }
            guard let from = Reader.language(blocks.map(\.source).joined(separator:"\n")) else {
                photo?.stage = .empty
                return
            }
            let direction = Reader.direction(from,pair)
            for i in blocks.indices { blocks[i].fixed = !Reader.translatable(blocks[i].source,from) }
            photo?.blocks = blocks
            photo?.stage = .translating
            if model == nil && opening == nil && !roomy { await kit.unloadModels() }
            try Task.checkCancellation()
            let engine = try await translator()
            for i in blocks.indices where !blocks[i].fixed {
                try Task.checkCancellation()
                let id = blocks[i].id
                do {
                    let value = try await Models.convert(blocks[i].source,pair:direction,model:engine) { [weak self] text in
                        await self?.show(text,block:id)
                    }
                    show(value,block:id)
                } catch {
                    try Task.checkCancellation()
                    if let n = photo?.blocks.firstIndex(where:{ $0.id == id }) {
                        photo?.blocks[n].target = ""
                        photo?.blocks[n].failed = true
                    }
                }
            }
            if photo?.id == job.id { photo?.stage = .done }
        } catch {
            if photo?.id == job.id { photo?.stage = .failed }
        }
    }
    private func show(_ text:String,block id:UUID) {
        if let n = photo?.blocks.firstIndex(where:{ $0.id == id }) { photo?.blocks[n].target = text }
    }
    private func run(_ item:Job) async {
        guard let kit else { return }
        defer {
            MLX.Memory.clearCache()
            recognizing = false
        }
        var text = item.text
        var direction = item.pair
        do {
            recognizing = true
            previewTask?.cancel()
            await previewTask?.value
            try Task.checkCancellation()
            if let audio = item.audio {
                (text,direction) = try await Models.recognize(audio,kit:kit,pair:item.pair,auto:item.auto)
                if previewCount == 0 { partial = "" }
            }
            try Task.checkCancellation()
            let line = Line(id:item.replacing ?? UUID(),source:text,target:"",from:direction.from,to:direction.to)
            if let id = item.replacing {
                guard let i = rows.firstIndex(where:{$0.id == id}) else { return }
                rows[i] = line
            } else {
                rows.append(line)
                if rows.count > 150 { rows.removeFirst() }
            }
            runningID = line.id
            if model == nil && opening == nil && !roomy { await kit.unloadModels() }
            try Task.checkCancellation()
            let engine = try await translator()
            try Task.checkCancellation()
            // The next sentence can be previewed while this one is translated.
            recognizing = false
            let value = try await Models.convert(text,pair:direction,model:engine) { [weak self] output in
                await self?.stream(line.id,output)
            }
            try Task.checkCancellation()
            guard let i = rows.firstIndex(where:{$0.id == line.id}) else { runningID = nil; return }
            rows[i].target = value
            runningID = nil
            persist()
            if autoSpeak, pending.isEmpty, !held, !listening || (splitter.currentSpeech.isEmpty && level < 0.32) {
                speak(rows[i])
            }
        } catch {
            recognizing = false
            if let id = runningID { fail(id) }
            if !Task.isCancelled {
                if !listening { partial = "" }
                status = error.localizedDescription
            }
        }
    }
    private func stream(_ id:UUID,_ value:String) {
        guard active, runningID == id, let i = rows.firstIndex(where:{$0.id == id}) else { return }
        rows[i].target = value
    }
    private func fail(_ id:UUID) {
        runningID = nil
        if let i = rows.firstIndex(where:{$0.id == id}) {
            rows[i].target = ""
            rows[i].failed = true
        }
    }
    func clear() {
        pending.removeAll()
        queueCount = 0
        processing?.cancel()
        rows.removeAll()
        partial = ""
        status = ""
        silence()
        persist()
    }
    func remove(_ line:Line) {
        if speakingID == line.id { silence() }
        rows.removeAll { $0.id == line.id }
        pending.removeAll { $0.replacing == line.id }
        queueCount = pending.count
        persist()
    }
    private func silence() {
        speaker.stopSpeaking(at:.immediate)
        spoken = nil; speakingID = nil
        muteUntil = now + 0.32
    }
    func speak(_ line:Line) {
        guard !line.target.isEmpty, line.id != runningID, !held else { return }
        let stopping = speakingID == line.id
        silence()
        if stopping { return }
        if listening {
            splitter = Segmenter()
            previewID = UUID()
            previewTask?.cancel()
            previewCount = 0; partial = ""; level = 0
        } else {
            try? AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio)
        }
        let u = AVSpeechUtterance(string:line.target)
        u.voice = AVSpeechSynthesisVoice(language:line.to.voice)
        u.rate = Float(speed)
        spoken = u; speakingID = line.id
        speaker.speak(u)
    }
    private func ended(_ key:ObjectIdentifier) {
        guard let u = spoken, ObjectIdentifier(u) == key else { return }
        spoken = nil; speakingID = nil
        muteUntil = now + 0.4
        if !listening { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.ended(key) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.ended(key) }
    }
}
