import AppKit
import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AppState: NSObject, AVAudioPlayerDelegate {
    enum Phase: Equatable { case idle, running, finished, failed(String) }
    enum ResultsTab: String, CaseIterable, Identifiable {
        case timed = "Timed"
        case text = "Text"
        var id: String { rawValue }
    }

    var mode: AppMode = .stt
    var resultsTab: ResultsTab = .timed

    var isSong = false {
        didSet {
            guard oldValue != isSong else { return }
            formats.formIntersection(OutputFormat.available(forSong: isSong))
            if isSong { formats.insert(.lrc) }
            if formats.isEmpty { formats = [.srt] }
            translateToEnglish = !isSong
        }
    }
    var lyricEndTimes = UserDefaults.standard.object(forKey: "lyricEndTimes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(lyricEndTimes, forKey: "lyricEndTimes") }
    }
    var autoUpdateCatalogs = UserDefaults.standard.object(forKey: "autoUpdateCatalogs") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoUpdateCatalogs, forKey: "autoUpdateCatalogs") }
    }
    var inputURL: URL?
    var inputDuration: Double?
    var inputIsVideo = false
    var modelID = UserDefaults.standard.string(forKey: "model") ?? "small" {
        didSet { UserDefaults.standard.set(modelID, forKey: "model") }
    }
    var languageID = "auto"
    var translateToEnglish = true
    var formats: Set<OutputFormat> = [.srt]
    var customOutputDir: URL?

    // TTS state
    var ttsText = ""
    var piperVoiceID = UserDefaults.standard.string(forKey: "piperVoice") ?? "en_US-lessac-medium" {
        didSet {
            UserDefaults.standard.set(piperVoiceID, forKey: "piperVoice")
            ttsSpeakerID = piperVoice.speakers.values.min()
        }
    }
    var ttsSpeed: Double = 1.0
    var ttsSpeakerID: Int?
    var ttsOutputURL: URL?
    var isPlayingTTS = false
    var ttsPlaybackTime: Double = 0
    var ttsPlaybackDuration: Double = 0
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?

    // Shared execution state
    var phase: Phase = .idle
    var statusMessage = ""
    var progress: Double = 0
    var log: [String] = []
    var segments: [Segment] = []
    /// Whether the shown results came from a song run (the toggle may change afterwards).
    var resultsAreSong = false
    var outputs: [URL] = []
    var detectedLanguage: String?
    var startedAt: Date?
    var elapsed: TimeInterval = 0

    // STT Models (Whisper + Phonon)
    var models: [WhisperModel] = WhisperModel.build(
        offered: Engine.cachedCatalog ?? ModelMeta.builtInCatalog,
        local: Engine.localModelFiles(),
        phononOffered: Engine.cachedPhononCatalog,
        phononLocal: Engine.localPhononModels()
    )
    var isRefreshingModels = false
    var downloads: [String: Double] = [:]
    var downloadErrors: [String: String] = [:]
    @ObservationIgnored private var downloadTasks: [String: any CancellableDownload] = [:]

    // Piper TTS Voices
    var piperVoices: [PiperVoice] = PiperVoice.build(
        offered: Engine.cachedPiperCatalog ?? PiperVoice.builtInCatalog,
        local: Engine.localPiperVoices()
    )
    var isRefreshingVoices = false
    var voiceDownloads: [String: Double] = [:]
    var voiceDownloadErrors: [String: String] = [:]
    @ObservationIgnored private var voiceDownloadTasks: [String: any CancellableDownload] = [:]

    // Runtimes (piper / fermion)
    var piperRuntimeInstalled = Engine.findExecutable(for: .piper) != nil
    var phononRuntimeInstalled = Engine.findExecutable(for: .phonon) != nil
    var isInstallingPiper = false
    var isInstallingPhonon = false
    var runtimeError: String?

    @ObservationIgnored var didFitWindow = false
    @ObservationIgnored private var activeJob: (any CancellableJob)?

    var model: WhisperModel {
        models.first { $0.id == modelID } ?? models.first { $0.id == "small" } ?? models[0]
    }
    var piperVoice: PiperVoice {
        piperVoices.first { $0.id == piperVoiceID } ?? piperVoices.first { $0.isDownloaded } ?? piperVoices[0]
    }
    var outputDir: URL? { customOutputDir ?? inputURL?.deletingLastPathComponent() }
    var ttsSaveDir: URL { customOutputDir ?? inputURL?.deletingLastPathComponent() ?? Engine.defaultTTSOutputDir }
    var isRunning: Bool { phase == .running }

    var canStart: Bool {
        switch mode {
        case .stt:
            let runtimeOK = model.backend == .whisper || phononRuntimeInstalled
            return model.isDownloaded && runtimeOK && inputURL != nil && !formats.isEmpty && !isRunning
        case .tts:
            return piperVoice.isDownloaded && piperRuntimeInstalled && !ttsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isRunning
        }
    }

    /// Translation only matters when the source isn't already English.
    var willTranslate: Bool {
        translateToEnglish && languageID != "en" && model.supportsTranslation
    }

    var translationWarning: String? {
        guard model.backend == .whisper, translateToEnglish, languageID != "en" else { return nil }
        if model.baseID.hasSuffix(".en") { return "English-only models can't translate. Pick a multilingual model." }
        if model.baseID.contains("turbo") { return "Turbo can't translate — use “medium” or “large-v3” for English output from other languages." }
        return nil
    }

    func startUp() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activeJob?.cancel()
                self?.downloadTasks.values.forEach { $0.cancel() }
                self?.voiceDownloadTasks.values.forEach { $0.cancel() }
            }
        }
        refreshRuntimes()
        if autoUpdateCatalogs {
            Task {
                await refreshModels()
                await refreshVoices()
            }
        }
    }

    func refreshRuntimes() {
        piperRuntimeInstalled = Engine.findExecutable(for: .piper) != nil
        phononRuntimeInstalled = Engine.findExecutable(for: .phonon) != nil
    }

    func installRuntime(_ kind: RuntimeKind) {
        switch kind {
        case .piper:
            guard !isInstallingPiper else { return }
            isInstallingPiper = true
        case .phonon:
            guard !isInstallingPhonon else { return }
            isInstallingPhonon = true
        }
        runtimeError = nil
        Task { [weak self] in
            do {
                try await Engine.installRuntime(kind) { [weak self] line in
                    Task { @MainActor in
                        self?.appendLog(line)
                    }
                }
            } catch {
                self?.runtimeError = error.localizedDescription
            }
            self?.refreshRuntimes()
            switch kind {
            case .piper: self?.isInstallingPiper = false
            case .phonon: self?.isInstallingPhonon = false
            }
        }
    }

    // MARK: - STT Models (Whisper + Phonon)

    /// Rebuilds the model list from the online model libraries and the local folders.
    func refreshModels() async {
        guard !isRefreshingModels else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        async let whisperTask = Engine.loadCatalog()
        async let phononTask = Engine.loadPhononCatalog()
        let offered = await whisperTask ?? Engine.cachedCatalog ?? ModelMeta.builtInCatalog
        let phononOffered = await phononTask ?? Engine.cachedPhononCatalog
        models = WhisperModel.build(
            offered: offered,
            local: Engine.localModelFiles(),
            phononOffered: phononOffered,
            phononLocal: Engine.localPhononModels()
        )
        ensureValidSelection()
    }

    private func refreshLocalModels() {
        let offered = models.reduce(into: [String: Int64]()) { dict, m in
            if m.backend == .whisper && m.isOffered { dict[m.fileName] = m.remoteBytes ?? 0 }
        }
        var phononDict: [String: PhononRemoteEntry] = [:]
        for m in models where m.backend == .phonon {
            if let r = m.phononRemote { phononDict[r.id] = r }
        }
        let phononOffered = phononDict.isEmpty ? Engine.cachedPhononCatalog : Array(phononDict.values)
        models = WhisperModel.build(
            offered: offered,
            local: Engine.localModelFiles(),
            phononOffered: phononOffered,
            phononLocal: Engine.localPhononModels()
        )
        ensureValidSelection()
    }

    private func ensureValidSelection() {
        guard !models.isEmpty, !models.contains(where: { $0.id == modelID }) else { return }
        modelID = (models.first { $0.id == "small" } ?? models[0]).id
    }

    func download(_ model: WhisperModel) {
        guard downloadTasks[model.id] == nil else { return }
        let id = model.id
        downloadErrors[id] = nil
        downloads[id] = 0

        let onProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                if self?.downloads[id] != nil { self?.downloads[id] = fraction }
            }
        }
        let onFinish: @Sendable (Error?) -> Void = { [weak self] error in
            let message: String? = switch error {
            case nil: nil
            case let e as URLError where e.code == .cancelled: nil
            case let e?: e.localizedDescription
            }
            Task { @MainActor in
                guard let self else { return }
                self.downloads[id] = nil
                self.downloadTasks[id] = nil
                self.downloadErrors[id] = message
                self.refreshLocalModels()
            }
        }

        switch model.backend {
        case .whisper:
            downloadTasks[id] = ModelDownload(
                fileName: model.fileName,
                expectedBytes: model.remoteBytes,
                onProgress: onProgress,
                onFinish: onFinish
            )
        case .phonon:
            guard let remote = model.phononRemote else {
                downloads[id] = nil
                downloadErrors[id] = "No remote manifest available for this Phonon model."
                return
            }
            let existing = Engine.localPhononModels()
            let folderName: String
            if existing.contains(where: { $0.id == remote.id }) {
                folderName = "\(remote.id)@\(remote.shortSha)"
            } else {
                folderName = remote.id
            }
            downloadTasks[id] = PhononModelDownload(
                entry: remote,
                folderName: folderName,
                onProgress: onProgress,
                onFinish: { [weak self] error in
                    onFinish(error)
                    if error == nil {
                        Task { @MainActor [weak self] in
                            self?.modelID = folderName
                        }
                    }
                }
            )
        }
    }

    func cancelDownload(_ model: WhisperModel) {
        downloadTasks[model.id]?.cancel()
    }

    func delete(_ model: WhisperModel) {
        switch model.backend {
        case .whisper:
            let url = Engine.modelsDir.appendingPathComponent(model.fileName)
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .phonon:
            let url = Engine.phononModelsDir.appendingPathComponent(model.fileName)
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        refreshLocalModels()
    }

    func showModelsFolder() {
        let dir = model.backend == .phonon ? Engine.phononModelsDir : Engine.modelsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Piper Voices

    func refreshVoices() async {
        guard !isRefreshingVoices else { return }
        isRefreshingVoices = true
        defer { isRefreshingVoices = false }
        let offered = await Engine.loadPiperCatalog() ?? Engine.cachedPiperCatalog ?? PiperVoice.builtInCatalog
        piperVoices = PiperVoice.build(offered: offered, local: Engine.localPiperVoices())
        ensureValidVoiceSelection()
    }

    private func refreshLocalVoices() {
        let offered = piperVoices.filter(\.isOffered)
        piperVoices = PiperVoice.build(offered: offered, local: Engine.localPiperVoices())
        ensureValidVoiceSelection()
    }

    private func ensureValidVoiceSelection() {
        guard !piperVoices.isEmpty, !piperVoices.contains(where: { $0.id == piperVoiceID }) else { return }
        piperVoiceID = (piperVoices.first { $0.isDownloaded } ?? piperVoices[0]).id
    }

    func downloadVoice(_ voice: PiperVoice) {
        guard voiceDownloadTasks[voice.id] == nil else { return }
        let id = voice.id
        voiceDownloadErrors[id] = nil
        voiceDownloads[id] = 0
        voiceDownloadTasks[id] = PiperVoiceDownload(
            voice: voice,
            onProgress: { [weak self] fraction in
                Task { @MainActor in
                    if self?.voiceDownloads[id] != nil { self?.voiceDownloads[id] = fraction }
                }
            },
            onFinish: { [weak self] error in
                let message: String? = switch error {
                case nil: nil
                case let e as URLError where e.code == .cancelled: nil
                case let e?: e.localizedDescription
                }
                Task { @MainActor in
                    guard let self else { return }
                    self.voiceDownloads[id] = nil
                    self.voiceDownloadTasks[id] = nil
                    self.voiceDownloadErrors[id] = message
                    self.refreshLocalVoices()
                }
            }
        )
    }

    func cancelVoiceDownload(_ voice: PiperVoice) {
        voiceDownloadTasks[voice.id]?.cancel()
    }

    func deleteVoice(_ voice: PiperVoice) {
        let onnx = Engine.piperVoicesDir.appendingPathComponent(voice.onnxFileName)
        let json = Engine.piperVoicesDir.appendingPathComponent(voice.jsonFileName)
        try? FileManager.default.trashItem(at: onnx, resultingItemURL: nil)
        try? FileManager.default.trashItem(at: json, resultingItemURL: nil)
        refreshLocalVoices()
    }

    func showVoicesFolder() {
        try? FileManager.default.createDirectory(at: Engine.piperVoicesDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Engine.piperVoicesDir)
    }

    // MARK: - Input

    func setInput(_ url: URL) {
        guard !isRunning else { return }
        inputURL = url
        inputDuration = nil
        segments = []
        outputs = []
        phase = .idle
        let asset = AVURLAsset(url: url)
        Task {
            let duration = try? await asset.load(.duration)
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            guard inputURL == url else { return }
            if let duration, duration.seconds.isFinite { inputDuration = duration.seconds }
            inputIsVideo = !videoTracks.isEmpty
        }
    }

    func chooseInput() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audio, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .audiovisualContent]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a video or song"
        if panel.runModal() == .OK, let url = panel.url { setInput(url) }
    }

    func chooseOutputDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK { customOutputDir = panel.url }
    }

    // MARK: - Execution (STT & TTS)

    func start() {
        switch mode {
        case .stt: startSTT()
        case .tts: startTTS()
        }
    }

    private func startSTT() {
        guard canStart, let input = inputURL, let outDir = outputDir else { return }
        phase = .running
        statusMessage = "Starting…"
        progress = 0
        log = []
        segments = []
        outputs = []
        detectedLanguage = nil
        startedAt = Date()
        elapsed = 0
        resultsAreSong = isSong

        switch model.backend {
        case .whisper:
            let job = Transcription.Job(
                input: input,
                modelURL: Engine.modelsDir.appendingPathComponent(model.fileName),
                isSong: isSong,
                lyricEndTimes: lyricEndTimes,
                language: languageID,
                translate: willTranslate,
                formats: OutputFormat.allCases.filter { formats.contains($0) },
                outputDir: outDir
            )
            let t = Transcription(job) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            activeJob = t
            t.start()
        case .phonon:
            let job = PhononTranscription.Job(
                input: input,
                modelDir: Engine.phononModelsDir.appendingPathComponent(model.fileName),
                isSong: isSong,
                lyricEndTimes: lyricEndTimes,
                formats: OutputFormat.allCases.filter { formats.contains($0) },
                outputDir: outDir
            )
            let t = PhononTranscription(job) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            activeJob = t
            t.start()
        }
        tick()
    }

    func startTTS() {
        guard canStart else { return }
        stopTTSPlayback()
        phase = .running
        statusMessage = "Synthesizing speech…"
        progress = 0.25
        log = []
        startedAt = Date()
        elapsed = 0

        let voice = piperVoice
        let baseName = inputURL?.deletingPathExtension().lastPathComponent ?? "speech"
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = ttsSaveDir.appendingPathComponent("\(baseName)-\(voice.id)-\(stamp).wav")

        let job = PiperSynthesis.Job(
            text: ttsText,
            onnxURL: Engine.piperVoicesDir.appendingPathComponent(voice.onnxFileName),
            jsonURL: Engine.piperVoicesDir.appendingPathComponent(voice.jsonFileName),
            outputURL: outURL,
            lengthScale: 1.0 / max(0.25, ttsSpeed),
            speakerID: ttsSpeakerID
        )
        let synth = PiperSynthesis(job) { [weak self] event in
            Task { @MainActor in self?.handleTTS(event) }
        }
        activeJob = synth
        synth.start()
        tick()
    }

    func cancel() {
        activeJob?.cancel()
        statusMessage = "Cancelling…"
    }

    private func tick() {
        Task {
            while phase == .running, let startedAt {
                elapsed = Date().timeIntervalSince(startedAt)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func appendLog(_ line: String) {
        log.append(line)
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .status(let msg):
            statusMessage = msg
        case .progress(let percent):
            guard phase == .running else { return }
            progress = Double(percent) / 100
            let prefix = model.backend == .phonon
                ? "Transcribing with Phonon… "
                : (willTranslate ? "Transcribing & translating to English… " : "Transcribing… ")
            statusMessage = prefix + "\(percent)%"
        case .log(let line):
            appendLog(line)
        case .done(let lang, let segs, let outs):
            guard phase == .running else { return }
            detectedLanguage = lang
            segments = segs
            outputs = outs
            ttsText = segs.map(\.text).joined(separator: "\n")
            progress = 1
            phase = .finished
            statusMessage = "Done — \(segs.count) \(resultsAreSong ? "lyric lines" : "subtitles") in \(timestamp(elapsed))"
            activeJob = nil
        case .error(let msg):
            if phase == .running { activeJob = nil }
            phase = .failed(msg)
        case .cancelled:
            if phase == .running {
                phase = .idle
                statusMessage = ""
                activeJob = nil
            }
        }
    }

    private func handleTTS(_ event: TTSEvent) {
        switch event {
        case .status(let msg):
            statusMessage = msg
        case .log(let line):
            appendLog(line)
        case .done(let url):
            guard phase == .running else { return }
            ttsOutputURL = url
            progress = 1
            phase = .finished
            statusMessage = "Speech generated in \(timestamp(elapsed))"
            activeJob = nil
            playTTS(url: url)
        case .error(let msg):
            if phase == .running { activeJob = nil }
            phase = .failed(msg)
        case .cancelled:
            if phase == .running {
                phase = .idle
                statusMessage = ""
                activeJob = nil
            }
        }
    }

    // MARK: - TTS Audio Playback

    func playTTS(url: URL) {
        stopTTSPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player
            ttsPlaybackDuration = player.duration
            ttsPlaybackTime = 0
            if player.play() {
                isPlayingTTS = true
                trackPlayback()
            }
        } catch {
            phase = .failed("Couldn't play generated audio: \(error.localizedDescription)")
        }
    }

    func togglePlayPauseTTS() {
        if let player = audioPlayer {
            if player.isPlaying {
                player.pause()
                isPlayingTTS = false
            } else if player.play() {
                isPlayingTTS = true
                trackPlayback()
            }
        } else if let url = ttsOutputURL {
            playTTS(url: url)
        }
    }

    func stopTTSPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        isPlayingTTS = false
        ttsPlaybackTime = 0
    }

    private func trackPlayback() {
        Task {
            while isPlayingTTS, let player = audioPlayer {
                ttsPlaybackTime = player.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlayingTTS = false
            self.ttsPlaybackTime = 0
        }
    }

    // MARK: - Results

    var plainText: String {
        let edited = ttsText.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited.isEmpty ? segments.map(\.text).joined(separator: "\n") : ttsText
    }

    func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plainText, forType: .string)
    }

    func revealOutputs() {
        guard !outputs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
    }

    func revealTTSOutput() {
        guard let url = ttsOutputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
