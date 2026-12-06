import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    var body: some View {
        HSplitView {
            SettingsPanel()
                .frame(minWidth: 320, idealWidth: 340, maxWidth: 400)
            ResultsPanel()
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SettingsPanel: View {
    @Environment(AppState.self) private var state
    private let fitBox = State(initialValue: WindowFit())
    private var fit: WindowFit { fitBox.wrappedValue }

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            Picker("Mode", selection: $state.mode) {
                ForEach(AppMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .disabled(state.isRunning)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if state.mode == .stt {
                        sttSettings
                    } else {
                        ttsSettings
                    }

                    section("Save to") {
                        let shownURL = state.mode == .tts ? state.ttsSaveDir : state.outputDir
                        HStack {
                            Image(systemName: "folder")
                            Text(shownURL?.path(percentEncoded: false) ?? "Same folder as the media file")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(shownURL == nil ? .secondary : .primary)
                            Spacer()
                            Button("Change…") { state.chooseOutputDir() }
                        }
                        if state.customOutputDir != nil {
                            Button(state.mode == .tts ? "Use default TTS folder" : "Use media folder") {
                                state.customOutputDir = nil
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
                .padding(16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit.contentHeight = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit.viewportHeight = $0 }
            .disabled(state.isRunning)

            Divider()
            ActionBar().padding(16)
        }
        .background(.background.secondary)
        .background(WindowAccessor { fit.window = $0 })
        .task {
            guard !state.didFitWindow else { return }
            try? await Task.sleep(for: .milliseconds(400))
            state.didFitWindow = true
            fit.apply()
        }
    }

    @ViewBuilder
    private var sttSettings: some View {
        @Bindable var state = state
        DropZone()

        section("Audio type") {
            Toggle(isOn: $state.isSong) {
                Label("This is a song", systemImage: "music.note")
            }
            .toggleStyle(.switch)
            Text(state.isSong
                 ? "Tuned for music: avoids repeated lines and skips instrumental parts. Lines break at lyric phrases."
                 : "Turn on for music to get cleaner lyrics.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if state.isSong {
                Toggle("Show end times", isOn: $state.lyricEndTimes)
                Text(state.lyricEndTimes
                     ? "Each lyric line gets a start and end time."
                     : "Each lyric line shows only when it starts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        section("Model") {
            ModelChooser()
            ModelInfo(model: state.model)
            if state.model.backend == .phonon && !state.phononRuntimeInstalled {
                RuntimeInstallBanner(
                    title: "Phonon runtime required",
                    detail: "Install fermion-research in an isolated environment to run Phonon-2 models.",
                    buttonTitle: "Install Phonon Runtime",
                    isInstalling: state.isInstallingPhonon,
                    error: state.runtimeError
                ) {
                    state.installRuntime(.phonon)
                }
            }
            if state.isSong && !state.model.goodForSongs {
                Label("For songs, “medium”, “large-v3-turbo” or “large-v3” give much better lyrics.",
                      systemImage: "lightbulb")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if state.model.backend == .whisper {
            section(state.isSong ? "Sung language" : "Spoken language") {
                Picker("Language", selection: $state.languageID) {
                    ForEach(Language.all) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()

                if state.languageID != "en" {
                    Toggle("Translate to English", isOn: $state.translateToEnglish)
                    if let warn = state.translationWarning {
                        Label(warn, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if state.isSong {
                        Text(state.translateToEnglish
                             ? "Lyrics will be translated to English."
                             : "Lyrics stay in the original language.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }

        section("Output formats") {
            ForEach(OutputFormat.available(forSong: state.isSong)) { fmt in
                Toggle(isOn: Binding(
                    get: { state.formats.contains(fmt) },
                    set: { on in
                        if on { state.formats.insert(fmt) } else { state.formats.remove(fmt) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fmt.label)
                        Text(fmt.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var ttsSettings: some View {
        @Bindable var state = state

        section("Piper Voice") {
            VoiceChooser()
            VoiceInfo(voice: state.piperVoice)
            if !state.piperRuntimeInstalled {
                RuntimeInstallBanner(
                    title: "Piper TTS runtime required",
                    detail: "Install piper-tts in an isolated environment to synthesize speech.",
                    buttonTitle: "Install Piper Runtime",
                    isInstalling: state.isInstallingPiper,
                    error: state.runtimeError
                ) {
                    state.installRuntime(.piper)
                }
            }
        }

        section("Speech settings") {
            if !state.piperVoice.speakers.isEmpty {
                let sortedSpeakers = state.piperVoice.speakers.sorted { $0.value < $1.value }
                Picker("Speaker", selection: $state.ttsSpeakerID) {
                    ForEach(sortedSpeakers, id: \.value) { name, id in
                        Text(name).tag(Optional(id))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Speed")
                    Spacer()
                    Text(String(format: "%.2g×", state.ttsSpeed))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $state.ttsSpeed, in: 0.5...2.0, step: 0.05)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }
}

struct RuntimeInstallBanner: View {
    let title: String
    let detail: String
    let buttonTitle: String
    let isInstalling: Bool
    let error: String?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "wrench.and.screwdriver")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isInstalling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Installing runtime… check log for details.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }
}

/// Resizes the window once at launch so the settings fit without scrolling.
@MainActor
final class WindowFit {
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
    weak var window: NSWindow?

    func apply() {
        guard let window, contentHeight > 0, viewportHeight > 0,
              let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = window.frame
        let minHeight = window.contentMinSize.height + (frame.height - window.contentLayoutRect.height)
        let wanted = frame.height + (contentHeight - viewportHeight).rounded(.up) + 2
        let height = min(max(wanted, minHeight), visible.height)
        let top = min(frame.maxY, visible.maxY)
        frame.size.height = height
        frame.origin.y = max(top - height, visible.minY)
        window.setFrame(frame, display: true, animate: false)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let w = view.window { onWindow(w) } }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let w = nsView.window { onWindow(w) }
    }
}

// MARK: - STT Model Chooser

struct ModelChooser: View {
    @Environment(AppState.self) private var state
    private let shownBox = State(initialValue: false)

    var body: some View {
        let model = state.model
        Button { shownBox.wrappedValue = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        // Show engine badge for Phonon so it's always clear
                        if model.backend == .phonon {
                            Text("Phonon")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.purple))
                        } else {
                            Text("Whisper")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.blue))
                        }
                        Text(model.baseID).fontWeight(.semibold)
                    }
                    Text(model.tag).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                DownloadBadge(isDownloaded: model.isDownloaded, fraction: state.downloads[model.id])
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .popover(isPresented: shownBox.projectedValue, arrowEdge: .trailing) {
            ModelList { shownBox.wrappedValue = false }
        }
    }
}

struct DownloadBadge: View {
    let isDownloaded: Bool
    let fraction: Double?

    var body: some View {
        let (text, color): (String, Color) =
            isDownloaded ? ("Downloaded", .green)
            : fraction.map { ("Downloading \(Int($0 * 100))%", .blue) }
            ?? ("Not downloaded", .secondary)
        Text(text)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .fixedSize()
    }
}

/// Download / progress + cancel control for one STT model.
struct DownloadControl: View {
    @Environment(AppState.self) private var state
    let model: WhisperModel

    var body: some View {
        if let fraction = state.downloads[model.id] {
            HStack(spacing: 6) {
                ProgressView(value: fraction).frame(width: 60)
                Button { state.cancelDownload(model) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Cancel download")
            }
        } else if model.isDownloaded {
            DownloadBadge(isDownloaded: true, fraction: nil)
        } else if model.isOffered {
            Button { state.download(model) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .controlSize(.small)
                .help("Download \(model.sizeText)")
        }
    }
}

struct ModelList: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void

    var body: some View {
        @Bindable var state = state
        let downloaded = state.models.filter(\.isDownloaded)
        let others = state.models.filter { !$0.isDownloaded }
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !downloaded.isEmpty {
                        header("On this Mac")
                        ForEach(downloaded) { row($0) }
                    }
                    if !others.isEmpty {
                        header("Available to download")
                        ForEach(others) { row($0) }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer.padding(10)
        }
        .frame(width: 420)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func row(_ m: WhisperModel) -> some View {
        let selected = m.id == state.model.id
        return HStack(spacing: 8) {
            Button {
                state.modelID = m.id
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .opacity(selected ? 1 : 0)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            // Backend badge
                            Group {
                                if m.backend == .phonon {
                                    Text("PHONON")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.purple))
                                } else {
                                    Text("WHISPER")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.blue))
                                }
                            }
                            Text(m.baseID).fontWeight(.semibold)
                            if let ver = m.versionLabel {
                                Text(ver).font(.caption2).opacity(0.7)
                            } else {
                                Text(m.tag).font(.caption).opacity(0.8)
                            }
                        }
                        Text("\(m.sizeText) · \(m.memory) memory" + (m.isOffered ? "" : " · older/archived"))
                            .font(.caption2)
                            .opacity(0.8)
                        if let err = state.downloadErrors[m.id] {
                            Text(err).font(.caption2).foregroundStyle(.red).lineLimit(2)
                        }
                    }
                    .foregroundStyle(m.isDownloaded ? Color.green : Color.secondary)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            DownloadControl(model: m)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.12) : .clear))
        .contextMenu {
            if m.isDownloaded {
                Button("Move to Trash") { state.delete(m) }
                    .disabled(state.isRunning && selected)
            }
        }
    }

    private var footer: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Model library").font(.caption.weight(.medium))
                Spacer()
                Toggle("Auto-check updates", isOn: $state.autoUpdateCatalogs)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption2)
                if state.isRefreshingModels { ProgressView().controlSize(.mini) }
                Button { Task { await state.refreshModels() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Check for new Whisper & Phonon models")
                    .disabled(state.isRefreshingModels)
                Button { state.showModelsFolder() } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless)
                    .help("Show the models folder in Finder")
            }
            Text("New Whisper and Phonon models appear automatically. Older downloaded versions are always kept so you can use both.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ModelInfo: View {
    @Environment(AppState.self) private var state
    let model: WhisperModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let meta = model.meta {
                HStack(spacing: 16) {
                    rating("Speed", meta.speed)
                    rating("Accuracy", meta.accuracy)
                }
            }
            Text(model.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text((model.isDownloaded ? "Size \(model.sizeText)" : "Download \(model.sizeText)")
                 + " · Uses \(model.memory) memory")
                .font(.caption2)
                .foregroundStyle(.yellow)
            if !model.isDownloaded {
                if let fraction = state.downloads[model.id] {
                    HStack(spacing: 8) {
                        ProgressView(value: fraction)
                        Text("\(Int(fraction * 100))%").font(.caption.monospacedDigit())
                        Button("Cancel") { state.cancelDownload(model) }.controlSize(.small)
                    }
                } else if model.isOffered {
                    Button { state.download(model) } label: {
                        Label("Download \(model.id)", systemImage: "arrow.down.circle")
                    }
                    .controlSize(.small)
                }
                if let err = state.downloadErrors[model.id] {
                    Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func rating(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption.weight(.medium))
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { i in
                    Circle()
                        .fill(i <= value ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value) out of 5")
    }
}

// MARK: - Piper Voice Chooser

struct VoiceChooser: View {
    @Environment(AppState.self) private var state
    private let shownBox = State(initialValue: false)

    var body: some View {
        let voice = state.piperVoice
        Button { shownBox.wrappedValue = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        // Engine badge matching STT ModelChooser
                        Text("Piper")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.teal))
                        // Voice name (not full ID)
                        Text(voice.name).fontWeight(.semibold)
                        // Multi-speaker hint
                        if voice.numSpeakers > 1 {
                            Image(systemName: "person.2.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\(voice.languageName) · \(voice.qualityBadge)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                DownloadBadge(isDownloaded: voice.isDownloaded, fraction: state.voiceDownloads[voice.id])
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .popover(isPresented: shownBox.projectedValue, arrowEdge: .trailing) {
            VoiceList { shownBox.wrappedValue = false }
        }
    }
}

struct VoiceDownloadControl: View {
    @Environment(AppState.self) private var state
    let voice: PiperVoice

    var body: some View {
        if let fraction = state.voiceDownloads[voice.id] {
            HStack(spacing: 6) {
                ProgressView(value: fraction).frame(width: 60)
                Button { state.cancelVoiceDownload(voice) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Cancel download")
            }
        } else if voice.isDownloaded {
            DownloadBadge(isDownloaded: true, fraction: nil)
        } else if voice.isOffered {
            Button { state.downloadVoice(voice) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .controlSize(.small)
                .help("Download \(voice.sizeText)")
        }
    }
}

struct VoiceList: View {
    @Environment(AppState.self) private var state
    let dismiss: () -> Void
    private let queryBox = State(initialValue: "")

    var body: some View {
        let query = queryBox.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? state.piperVoices : state.piperVoices.filter {
            $0.id.lowercased().contains(query) ||
            $0.languageName.lowercased().contains(query) ||
            $0.name.lowercased().contains(query)
        }
        let downloaded = filtered.filter(\.isDownloaded)
        let others = filtered.filter { !$0.isDownloaded }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search voices or languages…", text: queryBox.projectedValue)
                    .textFieldStyle(.plain)
                if !queryBox.wrappedValue.isEmpty {
                    Button { queryBox.wrappedValue = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(Color.primary.opacity(0.05))

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !downloaded.isEmpty {
                        header("On this Mac")
                        ForEach(downloaded) { row($0) }
                    }
                    if !others.isEmpty {
                        header("Available to download")
                        ForEach(others) { row($0) }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer.padding(10)
        }
        .frame(width: 420)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func row(_ v: PiperVoice) -> some View {
        let selected = v.id == state.piperVoice.id
        return HStack(spacing: 8) {
            Button {
                state.piperVoiceID = v.id
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .opacity(selected ? 1 : 0)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        // Row 1: engine badge + voice name + quality + multi-speaker icon
                        HStack(spacing: 6) {
                            Text("PIPER")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.teal))
                            Text(v.name).fontWeight(.semibold)
                            Text(v.qualityBadge)
                                .font(.caption)
                                .opacity(0.8)
                            if v.numSpeakers > 1 {
                                Label("\(v.numSpeakers) speakers", systemImage: "person.2.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        // Row 2: language + sample rate + size
                        Text("\(v.languageName) · \(v.sampleRateLabel) · \(v.sizeText)" + (v.isOffered ? "" : " · older/archived"))
                            .font(.caption2)
                            .opacity(0.8)
                        if let err = state.voiceDownloadErrors[v.id] {
                            Text(err).font(.caption2).foregroundStyle(.red).lineLimit(2)
                        }
                    }
                    .foregroundStyle(v.isDownloaded ? Color.green : Color.secondary)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VoiceDownloadControl(voice: v)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.12) : .clear))
        .contextMenu {
            if v.isDownloaded {
                Button("Move to Trash") { state.deleteVoice(v) }
                    .disabled(state.isRunning && selected)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Piper voice library").font(.caption.weight(.medium))
                Spacer()
                if state.isRefreshingVoices { ProgressView().controlSize(.mini) }
                Button { Task { await state.refreshVoices() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Check for new Piper voices")
                    .disabled(state.isRefreshingVoices)
                Button { state.showVoicesFolder() } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless)
                    .help("Show the Piper voices folder in Finder")
            }
            Text("Voices download only when you click Download. Right-click a downloaded voice to remove it.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct VoiceInfo: View {
    @Environment(AppState.self) private var state
    let voice: PiperVoice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            rating("Quality", voice.qualityStars, outOf: 4)
            Text("\(voice.languageName) · \(voice.sampleRateLabel) · \(voice.speakerSummary) · \(voice.qualityLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(voice.isDownloaded ? "Size \(voice.sizeText)" : "Download \(voice.sizeText)")
                .font(.caption2)
                .foregroundStyle(.yellow)
            if !voice.isDownloaded {
                if let fraction = state.voiceDownloads[voice.id] {
                    HStack(spacing: 8) {
                        ProgressView(value: fraction)
                        Text("\(Int(fraction * 100))%").font(.caption.monospacedDigit())
                        Button("Cancel") { state.cancelVoiceDownload(voice) }.controlSize(.small)
                    }
                } else if voice.isOffered {
                    Button { state.downloadVoice(voice) } label: {
                        Label("Download \(voice.name)", systemImage: "arrow.down.circle")
                    }
                    .controlSize(.small)
                }
                if let err = state.voiceDownloadErrors[voice.id] {
                    Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func rating(_ title: String, _ value: Int, outOf max: Int) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption.weight(.medium))
            HStack(spacing: 2) {
                ForEach(1...max, id: \.self) { i in
                    Circle()
                        .fill(i <= value ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value) out of \(max)")
    }
}

// MARK: - DropZone & ActionBar

struct DropZone: View {
    @Environment(AppState.self) private var state
    private let targetedBox = State(initialValue: false)
    private var targeted: Bool { targetedBox.wrappedValue }

    var body: some View {
        Button { state.chooseInput() } label: {
            VStack(spacing: 8) {
                if let url = state.inputURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 48, height: 48)
                    Text(url.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(state.inputIsVideo ? "Video" : "Audio")
                        if let d = state.inputDuration { Text("·"); Text(timestamp(d)) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 34))
                        .foregroundStyle(.tint)
                    Text("Drop a video or song here")
                        .font(.callout.weight(.medium))
                    Text("or click to browse").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 140)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(targeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            state.setInput(url)
            return true
        } isTargeted: { targetedBox.wrappedValue = $0 }
    }
}

struct ActionBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.isRunning {
                ProgressView(value: state.progress)
                HStack {
                    Text(state.statusMessage).font(.caption).lineLimit(1)
                    Spacer()
                    Text(timestamp(state.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button(role: .cancel) { state.cancel() } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            } else {
                if case .failed(let msg) = state.phase {
                    Label(msg, systemImage: "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(4)
                        .textSelection(.enabled)
                } else if !state.statusMessage.isEmpty && state.phase != .idle {
                    Label(state.statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if state.mode == .stt && !state.model.isDownloaded {
                    Label("Download the “\(state.model.id)” model first, or pick one you already have.",
                          systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state.mode == .tts && !state.piperVoice.isDownloaded {
                    Label("Download the “\(state.piperVoice.id)” voice first, or pick one you already have.",
                          systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button { state.start() } label: {
                        if state.mode == .stt {
                            Label(state.isSong ? "Extract Lyrics" : "Create Subtitles",
                                  systemImage: state.isSong ? "music.note.list" : "captions.bubble")
                                .frame(maxWidth: .infinity)
                        } else {
                            Label("Generate Speech", systemImage: "waveform")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!state.canStart)
                }
            }
        }
    }
}

// MARK: - Results & Shared Text Box

struct ResultsPanel: View {
    @Environment(AppState.self) private var state
    private let showLogBox = State(initialValue: false)
    private var showLog: Bool { showLogBox.wrappedValue }

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            header
            Divider()
            if state.mode == .tts || (!state.segments.isEmpty && state.resultsTab == .text) {
                SharedTextEditor()
            } else if state.segments.isEmpty {
                placeholder
            } else {
                SubtitleList(segments: state.segments,
                             showEnd: !state.resultsAreSong || state.lyricEndTimes)
            }
            if let ttsURL = state.ttsOutputURL {
                Divider()
                TTSPlayerBar(url: ttsURL)
            }
            if showLog {
                Divider()
                LogView(lines: state.log).frame(height: 140)
            }
        }
    }

    private var header: some View {
        @Bindable var state = state
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.mode == .tts
                     ? "Text to Speech"
                     : (state.segments.isEmpty ? "Results" : (state.resultsAreSong ? "Lyrics" : "Subtitles")))
                    .font(.title3.bold())
                if state.mode == .stt, let lang = state.detectedLanguage {
                    Text("Detected: \(Language.name(for: lang))" + (state.willTranslate && lang != "en" ? " → English" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if state.mode == .tts {
                    Text("Edit or type text below, or use output from Speech to Text")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if state.mode == .stt && !state.segments.isEmpty {
                Picker("View", selection: $state.resultsTab) {
                    ForEach(AppState.ResultsTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }
            if !state.segments.isEmpty || !state.ttsText.isEmpty {
                Group {
                    Button { state.copyText() } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .help("Copy the text to the clipboard")
                    if state.mode == .stt && !state.outputs.isEmpty {
                        Menu {
                            ForEach(state.outputs, id: \.self) { url in
                                Button(url.lastPathComponent) { state.open(url) }
                            }
                        } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                        Button { state.revealOutputs() } label: { Label("Reveal", systemImage: "folder") }
                            .help("Show the saved files in Finder")
                    }
                }
                .fixedSize()
            }
            Toggle(isOn: showLogBox.projectedValue) { Image(systemName: "terminal") }
                .toggleStyle(.button)
                .help("Show engine log")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            if state.isRunning {
                ProgressView()
                Text(state.statusMessage).foregroundStyle(.secondary)
            } else {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 44))
                    .foregroundStyle(.tertiary)
                Text("Choose a video or song, then click \(state.isSong ? "Extract Lyrics" : "Create Subtitles").")
                    .foregroundStyle(.secondary)
                Button("Or type text for Text to Speech") {
                    state.mode = .tts
                }
                .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SharedTextEditor: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $state.ttsText)
                    .font(.body)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                if state.ttsText.isEmpty {
                    Text("Type or paste text here, or run Speech to Text to fill this box automatically…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }
            Divider()
            HStack(spacing: 12) {
                let words = state.ttsText.split(whereSeparator: \.isWhitespace).count
                Text("\(words) words · \(state.ttsText.count) characters")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.ttsText.isEmpty {
                    Button("Clear") { state.ttsText = "" }
                        .controlSize(.small)
                }
                if state.mode == .stt && !state.ttsText.isEmpty {
                    Button {
                        state.mode = .tts
                    } label: {
                        Label("Use for TTS", systemImage: "waveform")
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.02))
        }
    }
}

struct TTSPlayerBar: View {
    @Environment(AppState.self) private var state
    let url: URL

    var body: some View {
        HStack(spacing: 10) {
            Button { state.togglePlayPauseTTS() } label: {
                Image(systemName: state.isPlayingTTS ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)

            if state.isPlayingTTS {
                Button { state.stopTTSPlayback() } label: {
                    Image(systemName: "stop.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(timestamp(state.ttsPlaybackTime)) / \(timestamp(state.ttsPlaybackDuration))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button { state.open(url) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                .controlSize(.small)
            Button { state.revealTTSOutput() } label: { Label("Reveal", systemImage: "folder") }
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
    }
}

struct SubtitleList: View {
    let segments: [Segment]
    let showEnd: Bool

    var body: some View {
        List(Array(segments.enumerated()), id: \.element.id) { idx, seg in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(idx + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(width: 30, alignment: .trailing)
                Text(showEnd ? "\(timestamp(seg.start)) → \(timestamp(seg.end))" : timestamp(seg.start))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: showEnd ? 110 : 50, alignment: .leading)
                Text(seg.text).textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line).id(i)
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.black.opacity(0.06))
            .onChange(of: lines.count) { _, n in
                if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
            }
        }
    }
}
