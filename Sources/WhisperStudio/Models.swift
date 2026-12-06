import Foundation
import SwiftUI

enum AppMode: String, CaseIterable, Identifiable {
    case stt = "Speech to Text"
    case tts = "Text to Speech"
    var id: String { rawValue }
}

enum OutputFormat: String, CaseIterable, Identifiable, Hashable {
    case srt, vtt, lrc, txt
    var id: String { rawValue }

    var label: String {
        switch self {
        case .srt: "SRT (.srt)"
        case .vtt: "WebVTT (.vtt)"
        case .lrc: "Synced lyrics (.lrc)"
        case .txt: "Plain text (.txt)"
        }
    }

    var detail: String {
        switch self {
        case .srt: "Subtitles for almost any video player or editor"
        case .vtt: "Subtitles for web and HTML5 video players"
        case .lrc: "Lyrics that music players show in time with the song"
        case .txt: "Just the words, no timing"
        }
    }

    static func available(forSong isSong: Bool) -> [OutputFormat] {
        isSong ? [.srt, .lrc, .txt] : [.srt, .vtt, .txt]
    }
}

enum STTBackend: String, Codable, Hashable {
    case whisper
    case phonon
}

/// Descriptions for models we know about, keyed by model name.
struct ModelMeta {
    let memory: String
    /// 1–5 ratings shown as dots in the UI.
    let speed: Int
    let accuracy: Int
    let tag: String
    let note: String

    static let known: [String: ModelMeta] = [
        "tiny": .init(memory: "~0.3 GB", speed: 5, accuracy: 1, tag: "Quick preview",
                      note: "The fastest Whisper model, but it often mishears words. Fine for a quick rough draft; not recommended for songs."),
        "base": .init(memory: "~0.4 GB", speed: 5, accuracy: 2, tag: "Fast",
                      note: "Very fast with fair accuracy. OK for clear speech with little background noise, like a talk or tutorial."),
        "small": .init(memory: "~1 GB", speed: 4, accuracy: 3, tag: "Recommended",
                       note: "A good balance of speed and accuracy. The best starting point for most videos."),
        "medium": .init(memory: "~2 GB", speed: 3, accuracy: 4, tag: "Accurate",
                        note: "Handles accents, noise and music much better than small. A good choice for songs and for translating to English."),
        "large-v3": .init(memory: "~4 GB", speed: 2, accuracy: 5, tag: "Most accurate",
                          note: "The most accurate Whisper model, best for difficult audio, songs with loud music and translation. Slowest, and needs the most memory."),
        "large-v3-turbo": .init(memory: "~2 GB", speed: 4, accuracy: 4, tag: "Fast & accurate",
                                note: "Nearly as accurate as large-v3 but many times faster. Great for long videos and songs. Cannot translate to English."),
        "tiny.en": .init(memory: "~0.3 GB", speed: 5, accuracy: 1, tag: "English only",
                         note: "A version of tiny trained only on English, slightly more accurate for English. Can't handle other languages."),
        "base.en": .init(memory: "~0.4 GB", speed: 5, accuracy: 2, tag: "English only",
                         note: "A version of base trained only on English, slightly more accurate for English. Can't handle other languages."),
        "small.en": .init(memory: "~1 GB", speed: 4, accuracy: 3, tag: "English only",
                          note: "A version of small trained only on English, slightly more accurate for English. Can't handle other languages."),
        "medium.en": .init(memory: "~2 GB", speed: 3, accuracy: 4, tag: "English only",
                           note: "A version of medium trained only on English. Very good for English videos and songs. Can't handle other languages."),
        "large-v2": .init(memory: "~4 GB", speed: 2, accuracy: 4, tag: "Older version",
                          note: "The previous large model. Replaced by large-v3, which is more accurate; only useful for comparing results."),
        "large-v1": .init(memory: "~4 GB", speed: 2, accuracy: 4, tag: "Older version",
                          note: "The first large model. Replaced by large-v2 and large-v3; there's little reason to use it today."),
        "phonon-2": .init(memory: "~0.3 GB", speed: 5, accuracy: 4, tag: "Phonon · Ultra-fast",
                          note: "Fermion Research's compressed Parakeet ASR model (~164 MB). Up to 174x real-time for English speech with word timestamps."),
        "phonon-2.5": .init(memory: "~0.4 GB", speed: 5, accuracy: 4, tag: "Phonon · Multilingual",
                            note: "Multilingual Phonon model supporting 25 languages with high speed and word-level timestamps."),
        "phonon-2.5-en": .init(memory: "~0.4 GB", speed: 5, accuracy: 5, tag: "Phonon · English",
                               note: "English-specialized Phonon-2.5 model with improved accuracy and word-level timestamps."),
    ]

    static let order = [
        "tiny", "base", "small", "medium", "large-v3-turbo", "large-v3",
        "phonon-2", "phonon-2.5-en", "phonon-2.5",
        "tiny.en", "base.en", "small.en", "medium.en", "large-v2", "large-v1",
    ]

    /// Used until the online model library has been reached once (file name → bytes).
    static let builtInCatalog: [String: Int64] = [
        "ggml-tiny.bin": 77_691_713, "ggml-base.bin": 147_951_465, "ggml-small.bin": 487_601_967,
        "ggml-medium.bin": 1_533_763_059, "ggml-large-v3-turbo.bin": 1_624_555_275, "ggml-large-v3.bin": 3_095_033_483,
        "ggml-tiny.en.bin": 77_704_715, "ggml-base.en.bin": 147_964_211, "ggml-small.en.bin": 487_614_201,
        "ggml-medium.en.bin": 1_533_774_781, "ggml-large-v2.bin": 3_094_623_691, "ggml-large-v1.bin": 3_094_623_691,
    ]
}

struct PhononRemoteEntry: Codable, Hashable {
    struct FileEntry: Codable, Hashable {
        let path: String
        let size: Int64
    }

    let id: String          // e.g. "phonon-2"
    let repoID: String      // e.g. "FermionResearch/Phonon-2"
    let sha: String
    let lastModified: String?
    let files: [FileEntry]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    var shortSha: String { String(sha.prefix(7)) }
}

struct PhononLocalManifest: Codable, Hashable {
    let id: String          // folder name under phonon-models/
    let baseID: String      // e.g. "phonon-2"
    let repoID: String
    let sha: String
    let lastModified: String?
    let totalBytes: Int64
    let downloadedAt: Date
}

struct WhisperModel: Identifiable, Hashable {
    /// Unique identifier in UI, e.g. "small", "phonon-2", or "phonon-2@a1b2c3d".
    let id: String
    /// Base model name for metadata lookup, e.g. "phonon-2".
    let baseID: String
    let backend: STTBackend
    /// False when the model library no longer lists it (or a newer version exists) but the local copy is still on disk.
    let isOffered: Bool
    var remoteBytes: Int64?
    var localBytes: Int64?
    var phononRemote: PhononRemoteEntry?
    var phononLocal: PhononLocalManifest?
    var versionLabel: String?

    var fileName: String {
        switch backend {
        case .whisper: Self.fileName(for: baseID)
        case .phonon: phononLocal?.id ?? id
        }
    }

    var meta: ModelMeta? {
        ModelMeta.known[baseID] ?? (backend == .phonon
            ? ModelMeta(memory: "~0.4 GB", speed: 5, accuracy: 4, tag: "Phonon · New",
                        note: "A Phonon speech-to-text model from Fermion Research.")
            : nil)
    }

    var tag: String {
        if let versionLabel {
            return "\(meta?.tag ?? "Phonon") · \(versionLabel)"
        }
        return meta?.tag ?? (isOffered ? "New" : "Not offered anymore")
    }

    var note: String {
        if let meta {
            if !isOffered && isDownloaded {
                return meta.note + " (Older downloaded version — kept on your Mac.)"
            }
            return meta.note
        }
        return isOffered
            ? "A model recently added to the model library. No description yet."
            : "This model is no longer offered for download, but your downloaded copy still works."
    }

    var memory: String { meta?.memory ?? "Unknown" }

    /// Downloads land in a temporary location and are moved in only once complete.
    var isDownloaded: Bool { localBytes != nil }

    var supportsTranslation: Bool {
        backend == .whisper && !baseID.hasSuffix(".en") && !baseID.contains("turbo")
    }
    var goodForSongs: Bool { backend == .whisper && (meta?.accuracy ?? 0) >= 4 }

    var sizeText: String {
        if let bytes = isDownloaded ? localBytes : remoteBytes {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "Unknown size"
    }

    static func fileName(for id: String) -> String { "ggml-\(id).bin" }

    static func id(forFile name: String) -> String? {
        guard name.hasPrefix("ggml-"), name.hasSuffix(".bin") else { return nil }
        return String(name.dropFirst(5).dropLast(4))
    }

    private var rank: Int { ModelMeta.order.firstIndex(of: baseID) ?? ModelMeta.order.count }

    /// Merges Whisper and Phonon online catalogs with what's on disk.
    /// Older downloaded models are always preserved even when newer versions are published.
    static func build(
        offered: [String: Int64],
        local: [String: Int64],
        phononOffered: [PhononRemoteEntry] = [],
        phononLocal: [PhononLocalManifest] = []
    ) -> [WhisperModel] {
        var models = offered.compactMap { file, size in
            id(forFile: file).map {
                WhisperModel(id: $0, baseID: $0, backend: .whisper, isOffered: true, remoteBytes: size, localBytes: local[file])
            }
        }
        for (file, bytes) in local where offered[file] == nil {
            if let id = id(forFile: file) {
                models.append(WhisperModel(id: id, baseID: id, backend: .whisper, isOffered: false, remoteBytes: nil, localBytes: bytes))
            }
        }

        // Phonon models: match local versions by sha so old downloaded versions stay usable alongside newer updates.
        var matchedRemoteIDs = Set<String>()
        for manifest in phononLocal {
            let matchingRemote = phononOffered.first { $0.id == manifest.baseID && $0.sha == manifest.sha }
            if let matchingRemote {
                matchedRemoteIDs.insert(matchingRemote.id)
            }
            let hasNewerRemote = phononOffered.contains { $0.id == manifest.baseID && $0.sha != manifest.sha }
            let shortSha = String(manifest.sha.prefix(7))
            let verLabel = hasNewerRemote ? "v\(shortSha) (older)" : "v\(shortSha)"
            models.append(WhisperModel(
                id: manifest.id,
                baseID: manifest.baseID,
                backend: .phonon,
                isOffered: matchingRemote != nil,
                remoteBytes: matchingRemote?.totalBytes,
                localBytes: manifest.totalBytes,
                phononRemote: matchingRemote,
                phononLocal: manifest,
                versionLabel: verLabel
            ))
        }

        for remote in phononOffered where !matchedRemoteIDs.contains(remote.id) {
            let hasOlderLocal = phononLocal.contains { $0.baseID == remote.id }
            let uiID = hasOlderLocal ? "\(remote.id)@\(remote.shortSha)" : remote.id
            let verLabel = hasOlderLocal ? "v\(remote.shortSha) (latest)" : "v\(remote.shortSha)"
            models.append(WhisperModel(
                id: uiID,
                baseID: remote.id,
                backend: .phonon,
                isOffered: true,
                remoteBytes: remote.totalBytes,
                localBytes: nil,
                phononRemote: remote,
                phononLocal: nil,
                versionLabel: verLabel
            ))
        }

        return models.sorted { ($0.rank, $0.baseID, $0.isDownloaded ? 0 : 1, $0.id) < ($1.rank, $1.baseID, $1.isDownloaded ? 0 : 1, $1.id) }
    }
}

// MARK: - Piper TTS Voices

struct PiperVoice: Identifiable, Hashable, Codable {
    let id: String              // e.g. "en_US-lessac-medium"
    let name: String            // e.g. "lessac"
    let languageCode: String    // e.g. "en_US"
    let languageName: String    // e.g. "English (United States)"
    let quality: String         // "x_low", "low", "medium", "high"
    let onnxPath: String        // relative path in rhasspy/piper-voices
    let jsonPath: String        // relative path in rhasspy/piper-voices
    let remoteBytes: Int64?
    var localBytes: Int64?
    var isOffered: Bool
    var speakers: [String: Int] // speaker name -> speaker id
    var numSpeakers: Int        // total number of speakers in the model
    var sampleRate: Int         // audio output sample rate (16000 or 22050 Hz)

    var isDownloaded: Bool { localBytes != nil }

    var onnxFileName: String { "\(id).onnx" }
    var jsonFileName: String { "\(id).onnx.json" }

    // Quality as a 1-4 stars number (x_low=1 … high=4)
    var qualityStars: Int {
        switch quality {
        case "x_low": return 1
        case "low":   return 2
        case "medium":return 3
        case "high":  return 4
        default:      return 2
        }
    }

    var qualityLabel: String {
        switch quality {
        case "x_low": "Very fast · smallest"
        case "low":   "Fast · compact"
        case "medium":"Balanced"
        case "high":  "High quality · largest"
        default: quality.capitalized
        }
    }

    // Short quality badge string shown in compact views
    var qualityBadge: String {
        switch quality {
        case "x_low": "x-low"
        case "low":   "low"
        case "medium":"medium"
        case "high":  "high"
        default: quality
        }
    }

    var qualityColor: Color {
        switch quality {
        case "x_low": return .orange
        case "low":   return .yellow
        case "medium":return .green
        case "high":  return .blue
        default:      return .secondary
        }
    }

    var sampleRateLabel: String { "\(sampleRate / 1000) kHz" }

    var speakerSummary: String {
        numSpeakers <= 1 ? "Single speaker" : "\(numSpeakers) speakers"
    }

    var sizeText: String {
        if let bytes = isDownloaded ? localBytes : remoteBytes {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return "Unknown size"
    }

    var displayTitle: String {
        "\(name) · \(qualityLabel)"
    }

    static let builtInCatalog: [PiperVoice] = [
        PiperVoice(
            id: "en_US-lessac-medium", name: "lessac", languageCode: "en_US",
            languageName: "English (United States)", quality: "medium",
            onnxPath: "en/en_US/lessac/medium/en_US-lessac-medium.onnx",
            jsonPath: "en/en_US/lessac/medium/en_US-lessac-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "en_US-amy-medium", name: "amy", languageCode: "en_US",
            languageName: "English (United States)", quality: "medium",
            onnxPath: "en/en_US/amy/medium/en_US-amy-medium.onnx",
            jsonPath: "en/en_US/amy/medium/en_US-amy-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "en_US-ryan-high", name: "ryan", languageCode: "en_US",
            languageName: "English (United States)", quality: "high",
            onnxPath: "en/en_US/ryan/high/en_US-ryan-high.onnx",
            jsonPath: "en/en_US/ryan/high/en_US-ryan-high.onnx.json",
            remoteBytes: 121_000_000, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "en_GB-alan-medium", name: "alan", languageCode: "en_GB",
            languageName: "English (United Kingdom)", quality: "medium",
            onnxPath: "en/en_GB/alan/medium/en_GB-alan-medium.onnx",
            jsonPath: "en/en_GB/alan/medium/en_GB-alan-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "es_ES-davefx-medium", name: "davefx", languageCode: "es_ES",
            languageName: "Spanish (Spain)", quality: "medium",
            onnxPath: "es/es_ES/davefx/medium/es_ES-davefx-medium.onnx",
            jsonPath: "es/es_ES/davefx/medium/es_ES-davefx-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "fr_FR-siwis-medium", name: "siwis", languageCode: "fr_FR",
            languageName: "French (France)", quality: "medium",
            onnxPath: "fr/fr_FR/siwis/medium/fr_FR-siwis-medium.onnx",
            jsonPath: "fr/fr_FR/siwis/medium/fr_FR-siwis-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "de_DE-thorsten-medium", name: "thorsten", languageCode: "de_DE",
            languageName: "German (Germany)", quality: "medium",
            onnxPath: "de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx",
            jsonPath: "de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
        PiperVoice(
            id: "fa_IR-amir-medium", name: "amir", languageCode: "fa_IR",
            languageName: "Persian (Iran)", quality: "medium",
            onnxPath: "fa/fa_IR/amir/medium/fa_IR-amir-medium.onnx",
            jsonPath: "fa/fa_IR/amir/medium/fa_IR-amir-medium.onnx.json",
            remoteBytes: 63_201_294, localBytes: nil, isOffered: true, speakers: [:],
            numSpeakers: 1, sampleRate: 22050
        ),
    ]

    static func build(offered: [PiperVoice], local: [String: Int64]) -> [PiperVoice] {
        var result: [PiperVoice] = offered.map { v in
            var copy = v
            copy.localBytes = local[v.id]
            return copy
        }
        let offeredIDs = Set(offered.map(\.id))
        for (id, bytes) in local where !offeredIDs.contains(id) {
            let parts = id.split(separator: "-", maxSplits: 2).map(String.init)
            let lang = parts.first ?? "unknown"
            let name = parts.count > 1 ? parts[1] : id
            let quality = parts.count > 2 ? parts[2] : "custom"
            result.append(PiperVoice(
                id: id,
                name: name,
                languageCode: lang,
                languageName: lang,
                quality: quality,
                onnxPath: "",
                jsonPath: "",
                remoteBytes: nil,
                localBytes: bytes,
                isOffered: false,
                speakers: [:],
                numSpeakers: 1,
                sampleRate: 22050
            ))
        }
        return result.sorted {
            if $0.isDownloaded != $1.isDownloaded { return $0.isDownloaded }
            if $0.languageCode != $1.languageCode { return $0.languageCode < $1.languageCode }
            return $0.id < $1.id
        }
    }
}

struct Language: Identifiable, Hashable {
    let id: String
    let name: String

    static let all: [Language] = [
        .init(id: "auto", name: "Detect automatically"),
        .init(id: "en", name: "English"),
        .init(id: "es", name: "Spanish"),
        .init(id: "fr", name: "French"),
        .init(id: "de", name: "German"),
        .init(id: "it", name: "Italian"),
        .init(id: "pt", name: "Portuguese"),
        .init(id: "ru", name: "Russian"),
        .init(id: "fa", name: "Persian"),
        .init(id: "ar", name: "Arabic"),
        .init(id: "tr", name: "Turkish"),
        .init(id: "hi", name: "Hindi"),
        .init(id: "ja", name: "Japanese"),
        .init(id: "ko", name: "Korean"),
        .init(id: "zh", name: "Chinese"),
        .init(id: "nl", name: "Dutch"),
        .init(id: "pl", name: "Polish"),
        .init(id: "uk", name: "Ukrainian"),
    ]

    static func name(for code: String?) -> String {
        guard let code else { return "Unknown" }
        return all.first { $0.id == code }?.name ?? code.uppercased()
    }
}

struct Segment: Identifiable, Hashable {
    let id = UUID()
    let start: Double
    let end: Double
    let text: String
}

func timestamp(_ t: Double) -> String {
    let total = Int(t)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}
