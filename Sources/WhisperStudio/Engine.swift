@preconcurrency import AVFoundation
import Foundation
import whisper

enum EngineEvent {
    case status(String)
    case progress(Int)
    case log(String)
    case done(language: String?, segments: [Segment], outputs: [URL])
    case error(String)
    case cancelled
}

enum TTSEvent {
    case status(String)
    case log(String)
    case done(URL)
    case error(String)
    case cancelled
}

struct EngineError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum RuntimeKind: String {
    case piper
    case phonon

    var displayName: String {
        switch self {
        case .piper: "Piper TTS"
        case .phonon: "Phonon ASR"
        }
    }

    var executableName: String {
        switch self {
        case .piper: "piper"
        case .phonon: "fermion"
        }
    }
}

enum Engine {
    static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhisperStudio", isDirectory: true)
    }
    static var modelsDir: URL { supportDir.appendingPathComponent("models", isDirectory: true) }
    static var phononModelsDir: URL { supportDir.appendingPathComponent("phonon-models", isDirectory: true) }
    static var piperVoicesDir: URL { supportDir.appendingPathComponent("piper-voices", isDirectory: true) }
    static var runtimesDir: URL { supportDir.appendingPathComponent("runtimes", isDirectory: true) }
    static var defaultTTSOutputDir: URL { supportDir.appendingPathComponent("tts-output", isDirectory: true) }

    // MARK: - Runtime Discovery & Installation

    static func findExecutable(for kind: RuntimeKind) -> URL? {
        let fm = FileManager.default
        let managed = runtimesDir
            .appendingPathComponent(kind.rawValue, isDirectory: true)
            .appendingPathComponent(".venv/bin/\(kind.executableName)")
        if fm.isExecutableFile(atPath: managed.path) { return managed }

        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/\(kind.executableName)",
            "/usr/local/bin/\(kind.executableName)",
            "\(home)/.local/bin/\(kind.executableName)",
            "\(home)/.pyenv/shims/\(kind.executableName)",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func findTool(_ names: [String]) -> String? {
        let fm = FileManager.default
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        for name in names {
            for dir in dirs {
                let p = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    static func installRuntime(_ kind: RuntimeKind, onLog: @escaping @Sendable (String) -> Void) async throws {
        let venvDir = runtimesDir.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(".venv")
        try FileManager.default.createDirectory(at: venvDir.deletingLastPathComponent(), withIntermediateDirectories: true)

        let packages: [String]
        switch kind {
        case .piper:
            packages = ["piper-tts"]
        case .phonon:
            #if arch(arm64)
            packages = ["fermion-research[mlx]"]
            #else
            packages = ["fermion-research"]
            #endif
        }

        if let uv = findTool(["uv"]) {
            onLog("Setting up \(kind.displayName) using uv…")
            try await runProcess(executable: uv, args: ["venv", venvDir.path, "--python", "3.12", "--clear"], onLog: onLog)
            let pipArgs = ["pip", "install", "--python", venvDir.appendingPathComponent("bin/python").path] + packages
            try await runProcess(executable: uv, args: pipArgs, onLog: onLog)
        } else if let python = findTool(["python3"]) {
            onLog("Setting up \(kind.displayName) using python3…")
            try await runProcess(executable: python, args: ["-m", "venv", venvDir.path], onLog: onLog)
            let venvPip = venvDir.appendingPathComponent("bin/pip").path
            try await runProcess(executable: venvPip, args: ["install", "--upgrade", "pip"] + packages, onLog: onLog)
        } else {
            throw EngineError("Neither uv nor python3 was found on this Mac. Install Python 3 or uv first.")
        }

        guard findExecutable(for: kind) != nil else {
            throw EngineError("\(kind.displayName) installation finished, but the \(kind.executableName) executable was not found.")
        }
        onLog("\(kind.displayName) runtime ready.")
    }

    private static func runProcess(executable: String, args: [String], onLog: @escaping @Sendable (String) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            proc.environment = env

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
                for line in str.split(whereSeparator: \.isNewline) {
                    onLog(String(line))
                }
            }
            proc.terminationHandler = { p in
                pipe.fileHandleForReading.readabilityHandler = nil
                if p.terminationStatus == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: EngineError("Command failed with exit code \(p.terminationStatus)."))
                }
            }
            do {
                try proc.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(throwing: error)
            }
        }
    }

    // MARK: - Whisper Model Library

    private static let repo = "ggerganov/whisper.cpp"
    private static let catalogKey = "modelCatalog"

    static func downloadURL(for fileName: String) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main/\(fileName)")!
    }

    /// Full-precision models only; quantized and special builds are skipped.
    static func isModelFile(_ name: String) -> Bool {
        guard let id = WhisperModel.id(forFile: name) else { return false }
        return !id.contains("/") && !id.contains("tdrz")
            && id.range(of: #"-q\d"#, options: .regularExpression) == nil
    }

    static var cachedCatalog: [String: Int64]? {
        UserDefaults.standard.dictionary(forKey: catalogKey) as? [String: Int64]
    }

    /// Asks the model library which models are offered right now (file name → bytes).
    static func loadCatalog() async -> [String: Int64]? {
        struct Entry: Decodable {
            struct LFS: Decodable { let size: Int64 }
            let path: String
            let size: Int64
            let lfs: LFS?
        }
        let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main")!
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return nil }
        var catalog: [String: Int64] = [:]
        for e in entries where isModelFile(e.path) { catalog[e.path] = e.lfs?.size ?? e.size }
        guard !catalog.isEmpty else { return nil }
        UserDefaults.standard.set(catalog, forKey: catalogKey)
        return catalog
    }

    static func localModelFiles() -> [String: Int64] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: modelsDir.path)) ?? []
        var out: [String: Int64] = [:]
        for name in names where WhisperModel.id(forFile: name) != nil {
            let attrs = try? fm.attributesOfItem(atPath: modelsDir.appendingPathComponent(name).path)
            out[name] = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return out
    }

    // MARK: - Phonon Model Library

    private static var phononCatalogCacheURL: URL {
        supportDir.appendingPathComponent("phonon-catalog.json")
    }

    static var cachedPhononCatalog: [PhononRemoteEntry] {
        guard let data = try? Data(contentsOf: phononCatalogCacheURL),
              let decoded = try? JSONDecoder().decode([PhononRemoteEntry].self, from: data)
        else { return [] }
        return decoded
    }

    static func loadPhononCatalog() async -> [PhononRemoteEntry]? {
        struct HFModelSummary: Decodable {
            let id: String
            let sha: String?
            let lastModified: String?
        }
        struct HFTreeEntry: Decodable {
            struct LFS: Decodable { let size: Int64 }
            let type: String
            let path: String
            let size: Int64?
            let lfs: LFS?
        }

        let listURL = URL(string: "https://huggingface.co/api/models?author=FermionResearch&search=Phonon")!
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: listURL, timeoutInterval: 15)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let repos = try? JSONDecoder().decode([HFModelSummary].self, from: data)
        else { return nil }

        let targetRepos = repos.filter {
            let lower = $0.id.lowercased()
            return lower.contains("phonon-2") && !lower.contains("coreml")
        }

        var entries: [PhononRemoteEntry] = []
        for repo in targetRepos {
            let modelID = repo.id.split(separator: "/").last.map(String.init)?.lowercased() ?? repo.id.lowercased()
            guard let treeURL = URL(string: "https://huggingface.co/api/models/\(repo.id)/tree/main"),
                  let (treeData, treeResp) = try? await URLSession.shared.data(for: URLRequest(url: treeURL, timeoutInterval: 15)),
                  (treeResp as? HTTPURLResponse)?.statusCode == 200,
                  let tree = try? JSONDecoder().decode([HFTreeEntry].self, from: treeData)
            else { continue }

            let files = tree
                .filter { $0.type == "file" && !$0.path.hasPrefix(".") }
                .map { PhononRemoteEntry.FileEntry(path: $0.path, size: $0.lfs?.size ?? $0.size ?? 0) }
            guard !files.isEmpty else { continue }

            entries.append(PhononRemoteEntry(
                id: modelID,
                repoID: repo.id,
                sha: repo.sha ?? "latest",
                lastModified: repo.lastModified,
                files: files
            ))
        }

        guard !entries.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(entries) {
            try? encoded.write(to: phononCatalogCacheURL, options: .atomic)
        }
        return entries
    }

    static func localPhononModels() -> [PhononLocalManifest] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: phononModelsDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var out: [PhononLocalManifest] = []
        for dir in dirs {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(PhononLocalManifest.self, from: data)
            else { continue }
            out.append(manifest)
        }
        return out
    }

    // MARK: - Piper Voice Library

    private static var piperCatalogCacheURL: URL {
        supportDir.appendingPathComponent("piper-catalog.json")
    }

    static var cachedPiperCatalog: [PiperVoice]? {
        guard let data = try? Data(contentsOf: piperCatalogCacheURL),
              let decoded = try? JSONDecoder().decode([PiperVoice].self, from: data)
        else { return nil }
        return decoded
    }

    static func piperDownloadURL(for relativePath: String) -> URL {
        URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/main/\(relativePath)")!
    }

    static func loadPiperCatalog() async -> [PiperVoice]? {
        struct RawVoice: Decodable {
            struct Lang: Decodable {
                let code: String
                let name_english: String?
                let country_english: String?
            }
            struct FileInfo: Decodable {
                let size_bytes: Int64?
            }
            let key: String?
            let name: String
            let language: Lang
            let quality: String
            let num_speakers: Int?
            let files: [String: FileInfo]
            let speaker_id_map: [String: Int]?
        }

        let url = URL(string: "https://huggingface.co/rhasspy/piper-voices/raw/main/voices.json")!
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let raw = try? JSONDecoder().decode([String: RawVoice].self, from: data)
        else { return nil }

        var voices: [PiperVoice] = []
        for (key, item) in raw {
            guard let onnxEntry = item.files.first(where: { $0.key.hasSuffix(".onnx") }),
                  let jsonEntry = item.files.first(where: { $0.key.hasSuffix(".onnx.json") })
            else { continue }
            let langLabel: String
            if let lang = item.language.name_english, let country = item.language.country_english, !country.isEmpty {
                langLabel = "\(lang) (\(country))"
            } else {
                langLabel = item.language.name_english ?? item.language.code
            }
            let totalBytes = (onnxEntry.value.size_bytes ?? 0) + (jsonEntry.value.size_bytes ?? 0)
            // Infer sample rate from quality tier (x_low/low = 16 kHz, medium/high = 22050 Hz)
            let sampleRate = (item.quality == "x_low" || item.quality == "low") ? 16000 : 22050
            let speakerMap = item.speaker_id_map ?? [:]
            let nSpeakers = item.num_speakers ?? (speakerMap.isEmpty ? 1 : speakerMap.count)
            voices.append(PiperVoice(
                id: key,
                name: item.name,
                languageCode: item.language.code,
                languageName: langLabel,
                quality: item.quality,
                onnxPath: onnxEntry.key,
                jsonPath: jsonEntry.key,
                remoteBytes: totalBytes > 0 ? totalBytes : nil,
                localBytes: nil,
                isOffered: true,
                speakers: speakerMap,
                numSpeakers: nSpeakers,
                sampleRate: sampleRate
            ))
        }
        guard !voices.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(voices) {
            try? encoded.write(to: piperCatalogCacheURL, options: .atomic)
        }
        return voices
    }

    static func localPiperVoices() -> [String: Int64] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: piperVoicesDir.path)) ?? []
        var out: [String: Int64] = [:]
        for name in names where name.hasSuffix(".onnx") {
            let id = String(name.dropLast(5))
            let onnxURL = piperVoicesDir.appendingPathComponent(name)
            let jsonURL = piperVoicesDir.appendingPathComponent("\(id).onnx.json")
            guard fm.fileExists(atPath: jsonURL.path) else { continue }
            let s1 = (try? fm.attributesOfItem(atPath: onnxURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let s2 = (try? fm.attributesOfItem(atPath: jsonURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            out[id] = s1 + s2
        }
        return out
    }

    // MARK: - Audio

    /// Decodes any audio/video file macOS can play into 16 kHz mono float samples.
    static func readAudio(_ asset: AVAsset, tracks: [AVAssetTrack], isCancelled: () -> Bool) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(WHISPER_SAMPLE_RATE),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else {
            throw EngineError("Couldn't read the audio: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        var samples: [Float] = []
        while !isCancelled(), let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: length / MemoryLayout<Float>.size))
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                               destination: raw.baseAddress! + start * MemoryLayout<Float>.size)
            }
        }
        if reader.status == .failed {
            throw EngineError("Couldn't read the audio: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        return samples
    }

    /// Writes 16 kHz mono float samples to a 16-bit PCM WAV file.
    static func writeWAV(_ samples: [Float], sampleRate: Int = 16000, to url: URL) throws {
        var pcm = Data(capacity: 44 + samples.count * 2)
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = UInt32(36 + dataSize)
        let sr = UInt32(sampleRate)
        let byteRate = sr * 2

        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            pcm.append(Data(bytes: &le, count: 4))
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            pcm.append(Data(bytes: &le, count: 2))
        }

        pcm.append(contentsOf: "RIFF".utf8)
        appendU32(chunkSize)
        pcm.append(contentsOf: "WAVE".utf8)
        pcm.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1) // PCM
        appendU16(1) // mono
        appendU32(sr)
        appendU32(byteRate)
        appendU16(2) // block align
        appendU16(16) // bits per sample
        pcm.append(contentsOf: "data".utf8)
        appendU32(dataSize)

        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var i16 = Int16(clamped * 32767.0).littleEndian
            pcm.append(Data(bytes: &i16, count: 2))
        }
        try pcm.write(to: url, options: .atomic)
    }

    // MARK: - Results

    struct Word { let start: Double; let end: Double; let text: String }
    struct RawSegment { let start: Double; let end: Double; let text: String; let words: [Word] }

    static func readSegments(_ ctx: OpaquePointer) -> [RawSegment] {
        let eot = whisper_token_eot(ctx)
        var out: [RawSegment] = []
        for i in 0..<whisper_full_n_segments(ctx) {
            var words: [Word] = []
            var bytes: [UInt8] = []
            var wordStart: Double?
            var wordEnd = 0.0
            func flush() {
                if let wordStart, !bytes.isEmpty {
                    words.append(Word(start: wordStart, end: wordEnd, text: String(decoding: bytes, as: UTF8.self)))
                }
                bytes = []
                wordStart = nil
            }
            for j in 0..<whisper_full_n_tokens(ctx, i) {
                guard whisper_full_get_token_id(ctx, i, j) < eot,
                      let cText = whisper_full_get_token_text(ctx, i, j) else { continue }
                let tokenBytes = Array(UnsafeRawBufferPointer(start: cText, count: strlen(cText)))
                if tokenBytes.first == 0x20 { flush() }
                if wordStart == nil { wordStart = Double(whisper_full_get_token_t0(ctx, i, j)) / 100 }
                wordEnd = Double(whisper_full_get_token_t1(ctx, i, j)) / 100
                bytes += tokenBytes
            }
            flush()
            out.append(RawSegment(
                start: Double(whisper_full_get_segment_t0(ctx, i)) / 100,
                end: Double(whisper_full_get_segment_t1(ctx, i)) / 100,
                text: whisper_full_get_segment_text(ctx, i).map { String(cString: $0) } ?? "",
                words: words
            ))
        }
        return out
    }

    /// Splits long segments on word boundaries so each line stays readable.
    static func splitLong(_ segments: [RawSegment], maxChars: Int, breaks: Set<Character>, minChars: Int? = nil) -> [Segment] {
        let minChars = minChars ?? maxChars / 2
        var out: [Segment] = []
        for seg in segments {
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count <= maxChars || seg.words.isEmpty {
                out.append(Segment(start: seg.start, end: seg.end, text: text))
                continue
            }
            var chunk: [Word] = []
            for w in seg.words {
                chunk.append(w)
                let joined = chunk.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                let atBreak = joined.last.map(breaks.contains) ?? false
                if joined.count >= maxChars || (atBreak && joined.count >= minChars) {
                    out.append(Segment(start: chunk[0].start, end: w.end, text: joined))
                    chunk = []
                }
            }
            if let first = chunk.first, let last = chunk.last {
                let joined = chunk.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(Segment(start: first.start, end: last.end, text: joined))
            }
        }
        return out.filter { !$0.text.isEmpty }
    }

    // MARK: - Writers

    private static func srtTime(_ t: Double) -> String {
        var ms = Int((max(0, t) * 1000).rounded())
        let h = ms / 3_600_000; ms %= 3_600_000
        let m = ms / 60_000; ms %= 60_000
        let s = ms / 1000; ms %= 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private static func lrcTime(_ t: Double) -> String {
        let cs = Int((max(0, t) * 100).rounded())
        return String(format: "[%02d:%02d.%02d]", cs / 6000, (cs % 6000) / 100, cs % 100)
    }

    static func wrapLines(_ text: String, width: Int = 42) -> String {
        let chars = Array(text)
        guard chars.count > width else { return text }
        let mid = chars.count / 2
        let candidates = [chars[..<mid].lastIndex(of: " "), chars[mid...].firstIndex(of: " ")]
            .compactMap { $0 }.filter { $0 > 0 }
        guard let cut = candidates.min(by: { abs($0 - mid) < abs($1 - mid) }) else { return text }
        return String(chars[..<cut]).trimmingCharacters(in: .whitespaces) + "\n"
            + String(chars[cut...]).trimmingCharacters(in: .whitespaces)
    }

    static func render(_ format: OutputFormat, segments: [Segment], title: String, lyrics: Bool, lrcEndTimes: Bool) -> String {
        var s = ""
        switch format {
        case .srt:
            for (i, seg) in segments.enumerated() {
                s += "\(i + 1)\n\(srtTime(seg.start)) --> \(srtTime(seg.end))\n\(wrapLines(seg.text))\n\n"
            }
        case .vtt:
            s = "WEBVTT\n\n"
            for seg in segments {
                let a = srtTime(seg.start).replacingOccurrences(of: ",", with: ".")
                let b = srtTime(seg.end).replacingOccurrences(of: ",", with: ".")
                s += "\(a) --> \(b)\n\(wrapLines(seg.text))\n\n"
            }
        case .lrc:
            s = "[ti:\(title)]\n[re:WhisperStudio]\n\n"
            for (i, seg) in segments.enumerated() {
                s += "\(lrcTime(seg.start))\(seg.text)\n"
                // LRC has no end times; an empty timed line is the standard way to clear a lyric.
                let next = i + 1 < segments.count ? segments[i + 1].start : nil
                if lrcEndTimes, next.map({ $0 - seg.end >= 0.5 }) ?? true {
                    s += "\(lrcTime(seg.end))\n"
                }
            }
        case .txt:
            var prevEnd: Double?
            for seg in segments {
                // A noticeable gap in a song usually marks a new verse.
                if lyrics, let prevEnd, seg.start - prevEnd > 4 { s += "\n" }
                s += seg.text + "\n"
                prevEnd = seg.end
            }
        }
        return s
    }
}

// MARK: - Downloads

protocol CancellableDownload: AnyObject {
    func cancel()
}

/// Downloads one Whisper model file into the models folder.
final class ModelDownload: CancellableDownload, @unchecked Sendable {
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?

    init(fileName: String, expectedBytes: Int64?,
         onProgress: @escaping @Sendable (Double) -> Void,
         onFinish: @escaping @Sendable (Error?) -> Void) {
        let destination = Engine.modelsDir.appendingPathComponent(fileName)
        let task = URLSession.shared.downloadTask(with: Engine.downloadURL(for: fileName)) { tmp, response, error in
            if let error { return onFinish(error) }
            do {
                guard let tmp, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw EngineError("The model server answered with an error. Try again later.")
                }
                let fm = FileManager.default
                let size = (try fm.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? 0
                if let expectedBytes, expectedBytes > 0, size != expectedBytes {
                    throw EngineError("The download was incomplete. Please try again.")
                }
                try fm.createDirectory(at: Engine.modelsDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.moveItem(at: tmp, to: destination)
                onFinish(nil)
            } catch {
                onFinish(error)
            }
        }
        var last = -1
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            let permille = Int(progress.fractionCompleted * 1000)
            guard permille != last else { return }
            last = permille
            onProgress(progress.fractionCompleted)
        }
        self.task = task
        task.resume()
    }

    func cancel() { task?.cancel() }
}

/// Downloads all files for a Phonon model into a versioned folder under phonon-models/.
final class PhononModelDownload: CancellableDownload, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeTask: URLSessionDownloadTask?
    private var activeObservation: NSKeyValueObservation?

    init(entry: PhononRemoteEntry,
         folderName: String,
         onProgress: @escaping @Sendable (Double) -> Void,
         onFinish: @escaping @Sendable (Error?) -> Void) {
        Task.detached { [self] in
            let fm = FileManager.default
            let stageDir = fm.temporaryDirectory.appendingPathComponent("phonon-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
                let totalBytes = max(1, entry.totalBytes)
                var completedBytes: Int64 = 0

                for file in entry.files {
                    if self.isCancelled { throw URLError(.cancelled) }
                    let encodedPath = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path
                    guard let url = URL(string: "https://huggingface.co/\(entry.repoID)/resolve/main/\(encodedPath)") else {
                        throw EngineError("Invalid download URL for \(file.path)")
                    }
                    let dest = stageDir.appendingPathComponent(file.path)
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let baseBytes = completedBytes
                    try await self.downloadFile(from: url, to: dest) { fileFraction in
                        let current = Double(baseBytes) + Double(file.size) * fileFraction
                        onProgress(min(1.0, current / Double(totalBytes)))
                    }
                    completedBytes += file.size
                }

                let manifest = PhononLocalManifest(
                    id: folderName,
                    baseID: entry.id,
                    repoID: entry.repoID,
                    sha: entry.sha,
                    lastModified: entry.lastModified,
                    totalBytes: entry.totalBytes,
                    downloadedAt: Date()
                )
                let manifestData = try JSONEncoder().encode(manifest)
                try manifestData.write(to: stageDir.appendingPathComponent("manifest.json"), options: .atomic)

                try fm.createDirectory(at: Engine.phononModelsDir, withIntermediateDirectories: true)
                let finalDir = Engine.phononModelsDir.appendingPathComponent(folderName, isDirectory: true)
                if fm.fileExists(atPath: finalDir.path) { try fm.removeItem(at: finalDir) }
                try fm.moveItem(at: stageDir, to: finalDir)
                onFinish(nil)
            } catch {
                try? fm.removeItem(at: stageDir)
                onFinish(error)
            }
        }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            activeTask?.cancel()
        }
    }

    private func downloadFile(from url: URL, to dest: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: url) { tmp, response, error in
                if let error { return cont.resume(throwing: error) }
                do {
                    guard let tmp, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        throw EngineError("The Phonon model server answered with an error.")
                    }
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
            let obs = task.progress.observe(\.fractionCompleted) { prog, _ in
                onProgress(prog.fractionCompleted)
            }
            lock.withLock {
                activeTask = task
                activeObservation = obs
            }
            task.resume()
        }
    }
}

/// Downloads a Piper voice (.onnx and .onnx.json) into piper-voices/.
final class PiperVoiceDownload: CancellableDownload, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeTask: URLSessionDownloadTask?
    private var activeObservation: NSKeyValueObservation?

    init(voice: PiperVoice,
         onProgress: @escaping @Sendable (Double) -> Void,
         onFinish: @escaping @Sendable (Error?) -> Void) {
        Task.detached { [self] in
            let fm = FileManager.default
            let tmpOnnx = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).onnx")
            let tmpJson = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).onnx.json")
            do {
                try await self.downloadFile(from: Engine.piperDownloadURL(for: voice.onnxPath), to: tmpOnnx) { f in
                    onProgress(f * 0.95)
                }
                if self.isCancelled { throw URLError(.cancelled) }
                try await self.downloadFile(from: Engine.piperDownloadURL(for: voice.jsonPath), to: tmpJson) { f in
                    onProgress(0.95 + f * 0.05)
                }
                try fm.createDirectory(at: Engine.piperVoicesDir, withIntermediateDirectories: true)
                let destOnnx = Engine.piperVoicesDir.appendingPathComponent(voice.onnxFileName)
                let destJson = Engine.piperVoicesDir.appendingPathComponent(voice.jsonFileName)
                if fm.fileExists(atPath: destOnnx.path) { try fm.removeItem(at: destOnnx) }
                if fm.fileExists(atPath: destJson.path) { try fm.removeItem(at: destJson) }
                try fm.moveItem(at: tmpOnnx, to: destOnnx)
                try fm.moveItem(at: tmpJson, to: destJson)
                onFinish(nil)
            } catch {
                try? fm.removeItem(at: tmpOnnx)
                try? fm.removeItem(at: tmpJson)
                onFinish(error)
            }
        }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            activeTask?.cancel()
        }
    }

    private func downloadFile(from url: URL, to dest: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: url) { tmp, response, error in
                if let error { return cont.resume(throwing: error) }
                do {
                    guard let tmp, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        throw EngineError("The Piper voice server answered with an error.")
                    }
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
            let obs = task.progress.observe(\.fractionCompleted) { prog, _ in
                onProgress(prog.fractionCompleted)
            }
            lock.withLock {
                activeTask = task
                activeObservation = obs
            }
            task.resume()
        }
    }
}

// MARK: - Transcription (Whisper & Phonon)

protocol CancellableJob: AnyObject {
    func cancel()
}

/// One Whisper transcription run. whisper.cpp runs on its own thread; events arrive on that thread.
final class Transcription: CancellableJob, @unchecked Sendable {
    struct Job {
        let input: URL
        let modelURL: URL
        let isSong: Bool
        let lyricEndTimes: Bool
        let language: String
        let translate: Bool
        let formats: [OutputFormat]
        let outputDir: URL
    }

    private let job: Job
    private let onEvent: @Sendable (EngineEvent) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var lastPercent = -1

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    init(_ job: Job, onEvent: @escaping @Sendable (EngineEvent) -> Void) {
        self.job = job
        self.onEvent = onEvent
    }

    func start() {
        onEvent(.status("Reading audio…"))
        let asset = AVURLAsset(url: job.input)
        Task.detached { [self] in
            do {
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard !tracks.isEmpty else { throw EngineError("This file has no audio track.") }
                let thread = Thread { self.run(asset: asset, tracks: tracks) }
                thread.stackSize = 16 << 20
                thread.qualityOfService = .userInitiated
                thread.start()
            } catch {
                self.onEvent(.error("Couldn't open this file: \(error.localizedDescription)"))
            }
        }
    }

    private func run(asset: AVAsset, tracks: [AVAssetTrack]) {
        do {
            onEvent(try transcribe(asset: asset, tracks: tracks) ?? .cancelled)
        } catch {
            onEvent(.error(error.localizedDescription))
        }
    }

    /// Returns nil when cancelled.
    private func transcribe(asset: AVAsset, tracks: [AVAssetTrack]) throws -> EngineEvent? {
        let samples = try Engine.readAudio(asset, tracks: tracks, isCancelled: { isCancelled })
        if isCancelled { return nil }
        guard samples.count >= Int(WHISPER_SAMPLE_RATE) / 2 else { throw EngineError("The audio is too short.") }

        let me = Unmanaged.passUnretained(self).toOpaque()
        whisper_log_set({ _, text, userData in
            guard let text, let userData else { return }
            let line = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { Unmanaged<Transcription>.fromOpaque(userData).takeUnretainedValue().onEvent(.log(line)) }
        }, me)
        defer { whisper_log_set({ _, _, _ in }, nil) }

        onEvent(.status("Loading model…"))
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params(job.modelURL.path, cparams) else {
            throw EngineError("Couldn't load the model. The file may be damaged — delete it from the models folder and download it again.")
        }
        defer { whisper_free(ctx) }
        if isCancelled { return nil }

        var p = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
        p.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        p.translate = job.translate
        p.no_context = job.isSong  // music confuses context carry-over and causes repetition loops
        p.token_timestamps = true
        p.suppress_nst = true
        p.print_progress = false
        p.print_realtime = false
        p.print_timestamps = false
        p.print_special = false
        p.beam_search.beam_size = 5
        p.greedy.best_of = 5
        if job.isSong { p.no_speech_thold = 0.4 }

        let language = strdup(job.language)
        let prompt = job.isSong ? strdup("Song lyrics:") : nil
        defer { free(language); free(prompt) }
        p.language = UnsafePointer(language)
        p.initial_prompt = UnsafePointer(prompt)

        p.progress_callback = { _, _, progress, userData in
            guard let userData else { return }
            Unmanaged<Transcription>.fromOpaque(userData).takeUnretainedValue().report(Int(progress))
        }
        p.progress_callback_user_data = me
        p.encoder_begin_callback = { _, _, userData in
            guard let userData else { return true }
            return !Unmanaged<Transcription>.fromOpaque(userData).takeUnretainedValue().isCancelled
        }
        p.encoder_begin_callback_user_data = me
        p.abort_callback = { userData in
            guard let userData else { return false }
            return Unmanaged<Transcription>.fromOpaque(userData).takeUnretainedValue().isCancelled
        }
        p.abort_callback_user_data = me

        onEvent(.status(job.translate ? "Transcribing & translating to English…" : "Transcribing…"))
        report(0)
        let rc = samples.withUnsafeBufferPointer { whisper_full(ctx, p, $0.baseAddress, Int32($0.count)) }
        if isCancelled { return nil }
        guard rc == 0 else { throw EngineError("Whisper failed (error \(rc)).") }

        let langID = whisper_full_lang_id(ctx)
        let detected = langID >= 0 ? whisper_lang_str(langID).map { String(cString: $0) } : nil
        let raw = Engine.readSegments(ctx)

        var segments: [Segment]
        if job.isSong {
            segments = Engine.splitLong(raw, maxChars: 56, breaks: [",", ".", "?", "!", ";"], minChars: 12).map {
                var text = $0.text
                while let last = text.last, last == "," || last == ";" { text.removeLast() }
                return Segment(start: $0.start, end: $0.end, text: text)
            }
        } else {
            segments = Engine.splitLong(raw, maxChars: 84, breaks: [".", "?", "!"])
        }

        let base = job.input.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: job.outputDir, withIntermediateDirectories: true)
        var outputs: [URL] = []
        for format in job.formats {
            let url = job.outputDir.appendingPathComponent("\(base).\(format.rawValue)")
            let text = Engine.render(format, segments: segments, title: base, lyrics: job.isSong, lrcEndTimes: job.lyricEndTimes)
            try text.write(to: url, atomically: true, encoding: .utf8)
            outputs.append(url)
        }
        return .done(language: detected, segments: segments, outputs: outputs)
    }

    private func report(_ percent: Int) {
        let pct = min(100, max(0, percent))
        guard pct != lastPercent else { return }
        lastPercent = pct
        onEvent(.progress(pct))
    }
}

/// One Phonon transcription run via `fermion transcribe <modelDir> <wav> --json`.
final class PhononTranscription: CancellableJob, @unchecked Sendable {
    struct Job {
        let input: URL
        let modelDir: URL
        let isSong: Bool
        let lyricEndTimes: Bool
        let formats: [OutputFormat]
        let outputDir: URL
    }

    private let job: Job
    private let onEvent: @Sendable (EngineEvent) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() {
        lock.withLock {
            cancelled = true
            process?.terminate()
        }
    }

    init(_ job: Job, onEvent: @escaping @Sendable (EngineEvent) -> Void) {
        self.job = job
        self.onEvent = onEvent
    }

    func start() {
        onEvent(.status("Reading audio…"))
        Task.detached { [self] in
            let fm = FileManager.default
            let wavURL = fm.temporaryDirectory.appendingPathComponent("phonon-\(UUID().uuidString).wav")
            defer { try? fm.removeItem(at: wavURL) }

            do {
                guard let executable = Engine.findExecutable(for: .phonon) else {
                    throw EngineError("Phonon runtime (fermion) is not installed. Click “Install Phonon Runtime” first.")
                }
                let asset = AVURLAsset(url: job.input)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard !tracks.isEmpty else { throw EngineError("This file has no audio track.") }
                let samples = try Engine.readAudio(asset, tracks: tracks, isCancelled: { isCancelled })
                if isCancelled { return onEvent(.cancelled) }
                guard samples.count >= 8000 else { throw EngineError("The audio is too short.") }

                try Engine.writeWAV(samples, sampleRate: 16000, to: wavURL)
                if isCancelled { return onEvent(.cancelled) }

                onEvent(.status("Transcribing with Phonon…"))
                onEvent(.progress(20))

                let outputData = try await runFermion(executable: executable, wavURL: wavURL)
                if isCancelled { return onEvent(.cancelled) }
                onEvent(.progress(90))

                let segments = try parseSegments(from: outputData)
                let base = job.input.deletingPathExtension().lastPathComponent
                try fm.createDirectory(at: job.outputDir, withIntermediateDirectories: true)
                var outputs: [URL] = []
                for format in job.formats {
                    let url = job.outputDir.appendingPathComponent("\(base).\(format.rawValue)")
                    let text = Engine.render(format, segments: segments, title: base, lyrics: job.isSong, lrcEndTimes: job.lyricEndTimes)
                    try text.write(to: url, atomically: true, encoding: .utf8)
                    outputs.append(url)
                }
                onEvent(.done(language: nil, segments: segments, outputs: outputs))
            } catch {
                if isCancelled {
                    onEvent(.cancelled)
                } else {
                    onEvent(.error(error.localizedDescription))
                }
            }
        }
    }

    private func runFermion(executable: URL, wavURL: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let proc = Process()
            proc.executableURL = executable
            proc.arguments = ["transcribe", job.modelDir.path, wavURL.path, "--json"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            proc.environment = env

            let stdout = Pipe()
            let stderr = Pipe()
            proc.standardOutput = stdout
            proc.standardError = stderr

            stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
                for line in str.split(whereSeparator: \.isNewline) {
                    self?.onEvent(.log(String(line)))
                }
            }

            proc.terminationHandler = { p in
                stderr.fileHandleForReading.readabilityHandler = nil
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                if p.terminationStatus == 0 {
                    cont.resume(returning: outData)
                } else {
                    cont.resume(throwing: EngineError("Phonon failed (exit code \(p.terminationStatus)). Check the log for details."))
                }
            }

            lock.withLock { process = proc }
            do {
                try proc.run()
            } catch {
                stderr.fileHandleForReading.readabilityHandler = nil
                cont.resume(throwing: error)
            }
        }
    }

    private func parseSegments(from data: Data) throws -> [Segment] {
        struct FermionOutput: Decodable {
            struct Seg: Decodable {
                let start: Double?
                let end: Double?
                let text: String?
            }
            struct Word: Decodable {
                let word: String?
                let text: String?
                let start: Double?
                let end: Double?
            }
            let text: String?
            let segments: [Seg]?
            let words: [Word]?
        }

        if let decoded = try? JSONDecoder().decode(FermionOutput.self, from: data) {
            if let segs = decoded.segments, !segs.isEmpty {
                let raw = segs.compactMap { s -> Engine.RawSegment? in
                    let t = (s.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return nil }
                    return Engine.RawSegment(start: s.start ?? 0, end: s.end ?? (s.start ?? 0), text: t, words: [])
                }
                if !raw.isEmpty {
                    return raw.map { Segment(start: $0.start, end: $0.end, text: $0.text) }
                }
            }
            if let words = decoded.words, !words.isEmpty {
                let rawWords = words.compactMap { w -> Engine.Word? in
                    let t = (w.word ?? w.text ?? "")
                    guard !t.isEmpty else { return nil }
                    return Engine.Word(start: w.start ?? 0, end: w.end ?? (w.start ?? 0), text: " " + t)
                }
                if let first = rawWords.first, let last = rawWords.last {
                    let fullText = decoded.text ?? rawWords.map(\.text).joined().trimmingCharacters(in: .whitespaces)
                    let seg = Engine.RawSegment(start: first.start, end: last.end, text: fullText, words: rawWords)
                    return Engine.splitLong([seg], maxChars: job.isSong ? 56 : 84, breaks: [".", "?", "!", ","])
                }
            }
            if let full = decoded.text?.trimmingCharacters(in: .whitespacesAndNewlines), !full.isEmpty {
                return [Segment(start: 0, end: 0, text: full)]
            }
        }

        let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !plain.isEmpty {
            return [Segment(start: 0, end: 0, text: plain)]
        }
        throw EngineError("Phonon produced no transcription output.")
    }
}

// MARK: - Piper TTS Synthesis

final class PiperSynthesis: CancellableJob, @unchecked Sendable {
    struct Job {
        let text: String
        let onnxURL: URL
        let jsonURL: URL
        let outputURL: URL
        let lengthScale: Double
        let speakerID: Int?
    }

    private let job: Job
    private let onEvent: @Sendable (TTSEvent) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() {
        lock.withLock {
            cancelled = true
            process?.terminate()
        }
    }

    init(_ job: Job, onEvent: @escaping @Sendable (TTSEvent) -> Void) {
        self.job = job
        self.onEvent = onEvent
    }

    func start() {
        onEvent(.status("Synthesizing speech…"))
        Task.detached { [self] in
            do {
                guard let executable = Engine.findExecutable(for: .piper) else {
                    throw EngineError("Piper runtime is not installed. Click “Install Piper Runtime” first.")
                }
                try FileManager.default.createDirectory(at: job.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await runPiper(executable: executable)
                if isCancelled {
                    onEvent(.cancelled)
                } else {
                    onEvent(.done(job.outputURL))
                }
            } catch {
                if isCancelled {
                    onEvent(.cancelled)
                } else {
                    onEvent(.error(error.localizedDescription))
                }
            }
        }
    }

    private func runPiper(executable: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = executable
            var args = [
                "--model", job.onnxURL.path,
                "--config", job.jsonURL.path,
                "--output_file", job.outputURL.path,
                "--length_scale", String(format: "%.2f", job.lengthScale),
            ]
            if let spk = job.speakerID {
                args += ["--speaker", String(spk)]
            }
            proc.arguments = args

            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            proc.environment = env

            let stdinPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stderrPipe
            proc.standardError = stderrPipe

            stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
                for line in str.split(whereSeparator: \.isNewline) {
                    self?.onEvent(.log(String(line)))
                }
            }

            proc.terminationHandler = { p in
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                if p.terminationStatus == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: EngineError("Piper failed (exit code \(p.terminationStatus)). Check the log for details."))
                }
            }

            lock.withLock { process = proc }
            do {
                try proc.run()
                if let inputData = (job.text + "\n").data(using: .utf8) {
                    stdinPipe.fileHandleForWriting.write(inputData)
                }
                try? stdinPipe.fileHandleForWriting.close()
            } catch {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(throwing: error)
            }
        }
    }
}
