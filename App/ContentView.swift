import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var studio: Studio

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft = ""
    @State private var copiedID: UUID?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var showKeyboard = false
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showPhoto: Bool
    @State private var fullscreenLine: Line?
    @State private var editingLine: Line?
    @State private var pendingFullscreenLine: Line?
    @State private var pendingEditingLine: Line?
    @State private var following = true
    @State private var jump = 0
    @State private var holding = false
    @State private var isCancelingHold = false
    @State private var swapRotation: Double = 0
    @FocusState private var inputFocused: Bool

    init(studio: Studio) {
        _studio = ObservedObject(wrappedValue: studio)
        _showPhoto = State(initialValue: studio.photo != nil)
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor private var canTranslate: Bool {
        studio.ready && !studio.loading && !trimmedDraft.isEmpty
    }

    @MainActor private var isContinuousListening: Bool { studio.listening && !holding }

    @MainActor private var showLiveStream: Bool {
        studio.listening || !studio.partial.isEmpty
    }

    @MainActor private var transcriptShareText: String {
        studio.rows.compactMap { line in
            let header = "[\(line.from.code) → \(line.to.code)]"
            let parts = [line.source, line.target].filter { !$0.isEmpty }
            guard !parts.isEmpty else { return nil }
            return ([header] + parts).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    @MainActor private var composerPlaceholder: String {
        if studio.automatic {
            return "\(studio.source.title) / \(studio.target.title)"
        }
        return studio.source.title
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)

            if !studio.status.isEmpty || studio.denied {
                statusBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if !studio.ready {
                ScrollView {
                    VStack(spacing:28) {
                        RestMark()
                            .frame(height:190)
                        ModelSetupCard(studio: studio, compact:false)
                    }.padding(.horizontal,20).padding(.top,42)
                }
            } else {
                languageBar
                    .padding(.horizontal,16)
                    .padding(.bottom,8)
                workspaceStage
                if showKeyboard {
                    keyboardPanel.padding(.horizontal,18).padding(.bottom,10)
                } else {
                    touchSurface
                }
            }
        }
        .background(Theme.cream.ignoresSafeArea())
        .tint(Theme.navy)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showLiveStream)
        .onDisappear {
            copyResetTask?.cancel()
        }
        .sheet(isPresented: $showHistory, onDismiss: {
            if let line = pendingFullscreenLine {
                pendingFullscreenLine = nil
                fullscreenLine = line
            } else if let line = pendingEditingLine {
                pendingEditingLine = nil
                editingLine = line
            }
        }) {
            HistorySheet(
                studio: studio,
                copiedID: copiedID,
                shareText: transcriptShareText,
                onCopy: { copyText(from: $0) },
                onFullscreen: { line in
                    pendingFullscreenLine = line
                    showHistory = false
                },
                onEdit: { line in
                    pendingEditingLine = line
                    showHistory = false
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(studio: studio, onOpenSystemSettings: openSystemSettings)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingLine) { line in
            EditLineSheet(line: line, canSubmit: studio.ready && !studio.loading) { updatedText in
                studio.retranslate(updatedText, line: line)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showPhoto) { PhotoScreen(studio: studio) }
        .fullScreenCover(item: $fullscreenLine) { selected in
            FullscreenLineView(
                studio: studio,
                initialLine: selected,
                isCopied: copiedID == selected.id,
                onCopy: { copyText(from: $0) }
            )
        }
    }

    // MARK: - Header

    @MainActor private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            if studio.ready {
                Button {
                    closeKeyboard()
                    studio.toggle()
                } label: {
                    Label(isContinuousListening ? "Durdur" : "Canlı", systemImage:isContinuousListening ? "stop.fill" : "waveform")
                        .font(.system(size:14,weight:.semibold))
                        .lineLimit(1).fixedSize(horizontal:true,vertical:false)
                        .padding(.horizontal,14).frame(height:38)
                        .foregroundStyle(isContinuousListening ? Theme.crimson : Theme.sageInk)
                        .background(isContinuousListening ? Theme.pastelRose : Theme.pastelSage, in:Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(holding)
            }

            if studio.busy || studio.queueCount > 0 {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Theme.navy)
                    if studio.queueCount > 1 {
                        Text("\(studio.queueCount)")
                            .font(Theme.body(11, relativeTo: .caption2))
                            .monospacedDigit()
                            .foregroundStyle(Theme.navyMuted)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
            }

            Spacer(minLength: 6)

            if studio.ready {
                Button { toggleKeyboardPanel() } label: {
                    headerIcon(showKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                }
                .buttonStyle(TapStyle())
                .disabled(studio.listening)
                .opacity(studio.listening ? 0.4 : 1)
                .accessibilityLabel("Klavye")

                Button {
                    closeKeyboard()
                    showPhoto = true
                } label: {
                    headerIcon("camera")
                }
                .buttonStyle(TapStyle())
                .disabled(studio.listening || studio.busy)
                .opacity(studio.listening || studio.busy ? 0.4 : 1)
                .accessibilityLabel("Kamerayla çevir")
            }

            if !studio.rows.isEmpty {
                Button {
                    closeKeyboard()
                    showHistory = true
                } label: {
                    headerIcon("clock.arrow.circlepath")
                }
                .buttonStyle(TapStyle())
                .disabled(holding)
                .accessibilityLabel("Geçmiş, \(studio.rows.count)")
            }

            Button {
                closeKeyboard()
                showSettings = true
            } label: {
                headerIcon("gearshape")
                    .overlay(alignment: .topTrailing) {
                        if studio.denied || (!studio.ready && !studio.loading) {
                            Circle()
                                .fill(studio.denied ? Theme.crimson : Theme.amberInk)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.cream, lineWidth: 1.5))
                                .offset(x: 1, y: -1)
                        }
                    }
            }
            .buttonStyle(TapStyle())
            .disabled(holding)
            .accessibilityLabel("Ayarlar")
        }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.navy)
            .frame(width: 38, height: 38)
            .background(Theme.surface, in: Circle())
            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
            .contentShape(Circle())
    }

    // MARK: - Transient Status / Permission Banner

    @MainActor private var statusBanner: some View {
        let message = !studio.status.isEmpty ? studio.status : "Mikrofon izni kapalı"

        return HStack(spacing: 8) {
            Circle()
                .fill(studio.denied ? Theme.crimson : Theme.amberInk)
                .frame(width: 7, height: 7)

            Text(message)
                .font(Theme.body(13, relativeTo: .footnote))
                .foregroundStyle(studio.denied ? Theme.crimson : Theme.navy)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if studio.denied {
                Button {
                    openSystemSettings()
                } label: {
                    Text("Ayarlar")
                        .font(Theme.body(12, relativeTo: .caption))
                        .foregroundStyle(Theme.crimson)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.crimson.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(TapStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            studio.denied ? Theme.pastelRose : Theme.pastelSand.opacity(0.85),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke((studio.denied ? Theme.crimson : Theme.amberInk).opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - Minimal Language Pair Bar

    @MainActor private var languageBar: some View {
        HStack(spacing: 8) {
            languageMenu(selected: studio.source, accessibilityPrefix: "Birinci dil") { lang in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    studio.source = lang
                }
            }

            Button {
                if reduceMotion {
                    studio.swap()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                        swapRotation += 180
                        studio.swap()
                    }
                }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(studio.automatic ? Theme.sageInk : Theme.navy)
                    .rotationEffect(.degrees(reduceMotion ? 0 : swapRotation))
                    .frame(width: 32, height: 32)
                    .background(
                        studio.automatic ? Theme.pastelSage : Theme.creamDeep,
                        in: Circle()
                    )
                    .overlay(
                        Circle()
                            .stroke(
                                studio.automatic ? Theme.sageInk.opacity(0.22) : Color.clear,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(TapStyle())
            .accessibilityLabel("Dilleri değiştir")

            languageMenu(selected: studio.target, accessibilityPrefix: "İkinci dil") { lang in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    studio.target = lang
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .disabled(studio.listening)
        .opacity(studio.listening ? 0.5 : 1)
    }

    private func languageMenu(
        selected: Lang,
        accessibilityPrefix: String,
        onSelect: @escaping (Lang) -> Void
    ) -> some View {
        return Menu {
            ForEach(Lang.allCases) { lang in
                Button {
                    Haptic.play(.light)
                    onSelect(lang)
                } label: {
                    if lang == selected {
                        Label("\(lang.title) (\(lang.code))", systemImage: "checkmark")
                    } else {
                        Text("\(lang.title) (\(lang.code))")
                    }
                }
            }
        } label: {
            HStack(spacing:7) { Text(dynamicTypeSize.isAccessibilitySize ? selected.code : selected.title); Image(systemName:"chevron.down").font(.system(size:10,weight:.medium)) }
                .font(Theme.body(18, relativeTo: .headline))
                .foregroundStyle(Theme.navy)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.clear)
        }
        .accessibilityLabel("\(accessibilityPrefix): \(selected.title)")
    }

    // MARK: - Single Elegant Interpreter Workspace (Latest Large)

    @MainActor private var workspaceStage: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(studio.rows) { latest in
                        HeroUtteranceView(
                            line: latest,
                            isSpeaking: studio.speakingID == latest.id,
                            isCopied: copiedID == latest.id,
                            isListening: studio.listening,
                            canRetranslate: studio.ready && !studio.loading && !studio.busy,
                            reduceMotion: reduceMotion,
                            onSpeak: { studio.speak(latest) },
                            onFullscreen: {
                                closeKeyboard()
                                fullscreenLine = latest
                            },
                            onCopy: { copyText(from: latest) },
                            onEdit: {
                                closeKeyboard()
                                editingLine = latest
                            },
                            onRetry: { studio.retranslate(latest.source, line: latest) },
                            onDelete: {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                    studio.remove(latest)
                                }
                            }
                        )
                        .id(latest.id)
                    }
                    if !studio.partial.isEmpty {
                        Text(studio.partial)
                            .font(.system(size:29, weight:.medium))
                            .foregroundStyle(isCancelingHold ? Theme.crimson : Theme.navy)
                            .lineSpacing(5)
                            .frame(maxWidth:.infinity, alignment:.leading)
                            .padding(.horizontal,10)
                    } else if studio.rows.isEmpty && !studio.listening && !showKeyboard {
                        RestMark().frame(height:max(0,geo.size.height - 32))
                    }
                }
                .padding(.horizontal,16)
                .padding(.vertical,8)
                .frame(minHeight:geo.size.height,alignment:.bottom)
                .background(ThreadScroll(height:geo.size.height, jump:jump,
                                         animated:!reduceMotion, following:$following))
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of:studio.listening) { _,on in
                if on { jump += 1 }
            }
            .overlay(alignment:.bottomTrailing) {
                if !following && !studio.rows.isEmpty {
                    Button { jump += 1 } label: {
                        Image(systemName:"arrow.down").font(.headline)
                            .frame(width:44,height:44)
                            .background(.regularMaterial,in:Circle())
                            .shadow(color:.black.opacity(0.12),radius:6,y:2)
                    }.buttonStyle(TapStyle()).foregroundStyle(Theme.navy).accessibilityLabel("En sona dön").padding(16)
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    // MARK: - Bottom Interpreter Deck

    @MainActor private var touchSurface: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                RecordingLight(active:studio.listening, cancel:isCancelingHold,
                               level:studio.level, reduceMotion:reduceMotion)
                    .ignoresSafeArea(.container, edges:.bottom)
                if isCancelingHold && studio.listening {
                    Label("İptal",systemImage:"xmark.circle.fill")
                        .font(.headline).foregroundStyle(Theme.crimson)
                }
                HoldSurface(begin: {
                    guard !holding, !studio.listening, studio.ready else { return }
                    holding = true
                    studio.hold(studio.source)
                }, move: { cancel in
                    if holding { isCancelingHold = cancel }
                }, finish: { cancel in finishGesture(cancel:cancel) })
            }
            .frame(width:geo.size.width,height:geo.size.height)
            .onDisappear { finishGesture(cancel:true) }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("Basılı tut ve konuş")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { studio.toggle() }
        }
        .frame(height:UIScreen.main.bounds.height * 0.29)
    }
    @MainActor private func finishGesture(cancel:Bool) {
        guard holding else { return }
        holding = false; isCancelingHold = false
        studio.release(cancel:cancel)
    }

    @MainActor private var keyboardPanel: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(composerPlaceholder, text: $draft, axis: .vertical)
                .font(Theme.body(16, relativeTo: .body))
                .foregroundStyle(Theme.navy)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.leading, 14)
                .padding(.vertical, 10)

            HStack(spacing: 6) {
                if !draft.isEmpty {
                    Button {
                        draft = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.navyMuted.opacity(0.6))
                            .frame(width: 28, height: 34)
                    }
                    .buttonStyle(TapStyle())
                    .accessibilityLabel("Metni temizle")
                }

                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canTranslate ? Theme.surface : Theme.navyMuted.opacity(0.45))
                        .frame(width: 34, height: 34)
                        .background(
                            canTranslate ? Theme.navy : Theme.creamDeep,
                            in: Circle()
                        )
                }
                .buttonStyle(TapStyle())
                .disabled(!canTranslate)
                .accessibilityLabel("Çevir")
            }
            .padding(.trailing, 6)
            .padding(.bottom, 5)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(inputFocused ? Theme.navy.opacity(0.32) : Theme.hairline, lineWidth: 1)
        )
    }

    @MainActor private func toggleKeyboardPanel() {
        if showKeyboard {
            closeKeyboard()
        } else {
            showKeyboard = true
            Task { @MainActor in
                await Task.yield()
                inputFocused = true
            }
        }
    }

    @MainActor private func closeKeyboard() {
        inputFocused = false
        showKeyboard = false
    }

    @MainActor private func submitDraft() {
        guard canTranslate else { return }
        let text = trimmedDraft
        draft = ""
        inputFocused = false
        showKeyboard = false
        studio.translate(text)
    }

    @MainActor private func copyText(from line: Line) {
        let value = line.target.isEmpty ? line.source : line.target
        guard !value.isEmpty else { return }
        UIPasteboard.general.string = value

        copyResetTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
            copiedID = line.id
        }
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            if copiedID == line.id {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                    copiedID = nil
                }
            }
        }
    }

    @MainActor private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

// MARK: - Hero Latest Utterance

private struct HeroUtteranceView: View {
    @AppStorage("pinyin") private var pinyin = true
    let line: Line
    let isSpeaking: Bool
    let isCopied: Bool
    let isListening: Bool
    let canRetranslate: Bool
    let reduceMotion: Bool
    let onSpeak: () -> Void
    let onFullscreen: () -> Void
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasText: Bool {
        !line.source.isEmpty || !line.target.isEmpty
    }

    private var isProcessing: Bool {
        line.target.isEmpty && !line.failed
    }

    private var shareText: String {
        [line.source, line.target].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(
                    dynamicTypeSize.isAccessibilitySize
                        ? "\(line.from.code) → \(line.to.code)"
                        : "\(line.from.title) → \(line.to.title)"
                )
                .font(Theme.body(12, relativeTo: .caption))
                .foregroundStyle(Theme.navyMuted)

                if isProcessing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Theme.navyMuted)
                }

                Spacer(minLength: 4)

                Button(action: onSpeak) {
                    Image(systemName: isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                        .font(.system(size: 13, weight: .medium))
                        .symbolEffect(.variableColor.iterative, isActive: isSpeaking && !reduceMotion)
                        .foregroundStyle(isSpeaking ? Theme.surface : Theme.navy)
                        .frame(width: 34, height: 34)
                        .background(isSpeaking ? Theme.navy : Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())
                .disabled(line.target.isEmpty || isListening)
                .opacity((line.target.isEmpty || isListening) ? 0.35 : 1)
                .accessibilityLabel(isSpeaking ? "Seslendiriliyor" : "Seslendir")

                Button(action: onFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.navy)
                        .frame(width: 34, height: 34)
                        .background(Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())
                .disabled(line.target.isEmpty)
                .opacity(line.target.isEmpty ? 0.35 : 1)
                .accessibilityLabel("Büyük ekranda göster")

                Button(action: onCopy) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isCopied ? Theme.sageInk : Theme.navyMuted)
                        .frame(width: 34, height: 34)
                        .background(isCopied ? Theme.pastelSage : Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())
                .disabled(!hasText)
                .opacity(hasText ? 1 : 0.35)
                .accessibilityLabel(isCopied ? "Kopyalandı" : "Kopyala")

                Menu {
                    Button(action: { Haptic.play(.light); onEdit() }) {
                        Label("Düzenle ve yeniden çevir", systemImage: "pencil")
                    }
                    .disabled(!canRetranslate)

                    Button(action: { Haptic.play(.light); onRetry() }) {
                        Label("Yeniden çevir", systemImage: "arrow.clockwise")
                    }
                    .disabled(!canRetranslate || line.source.isEmpty)

                    if !shareText.isEmpty {
                        ShareLink(item: shareText) {
                            Label("Paylaş", systemImage: "square.and.arrow.up")
                        }
                    }

                    Divider()

                    Button(role: .destructive, action: { Haptic.play(.light); onDelete() }) {
                        Label("Sil", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.navyMuted)
                        .frame(width: 34, height: 34)
                        .background(Theme.creamDeep, in: Circle())
                }
                .accessibilityLabel("Diğer işlemler")
            }

            if !line.source.isEmpty {
                Button(action:onEdit) {
                    HStack(alignment:.firstTextBaseline,spacing:10) {
                        Text(line.source).font(Theme.body(19,relativeTo:.body)).lineSpacing(3)
                            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                        Image(systemName:"pencil").font(.system(size:16,weight:.medium)).foregroundStyle(Theme.sageInk)
                    }.foregroundStyle(Theme.navyMuted).multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(TapStyle()).disabled(!canRetranslate).accessibilityHint("Düzenle ve tekrar çevir")

                Rectangle()
                    .fill(Theme.hairline)
                    .frame(height: 1)
            }

            if line.failed {
                HStack(spacing: 8) {
                    Text("Çevrilemedi")
                        .font(Theme.body(15, relativeTo: .body))
                        .foregroundStyle(Theme.crimson)

                    Spacer(minLength: 4)

                    Button(action: onEdit) {
                        Text("Düzenle")
                            .font(Theme.body(12, relativeTo: .caption))
                            .foregroundStyle(Theme.navy)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.creamDeep, in: Capsule())
                    }
                    .buttonStyle(TapStyle())
                    .disabled(!canRetranslate)

                    Button(action: onRetry) {
                        Text("Tekrar")
                            .font(Theme.body(12, relativeTo: .caption))
                            .foregroundStyle(Theme.crimson)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.pastelRose, in: Capsule())
                    }
                    .buttonStyle(TapStyle())
                    .disabled(!canRetranslate)
                }
            } else if line.target.isEmpty {
                HStack(spacing: 7) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(Theme.navyMuted.opacity(0.35))
                            .frame(width: 7, height: 7)
                            .opacity(index == 1 ? 0.72 : 0.45)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityLabel("Çevriliyor")
            } else {
                Text(line.target)
                    .font(Theme.body(30, relativeTo: .title))
                    .foregroundStyle(Theme.navy)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if pinyin, line.to == .zh, let reading = pinyinText(line.target), reading != line.target {
                    Text(reading)
                        .font(Theme.body(17,relativeTo:.body))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.navyMuted)
                        .fixedSize(horizontal:false,vertical:true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(borderColor, lineWidth: isSpeaking || line.failed ? 1.4 : 1)
        )
        .shadow(color: Theme.navy.opacity(0.05), radius: 12, y: 4)
        .contextMenu {
            if !line.target.isEmpty {
                Button(action: { Haptic.play(.light); onFullscreen() }) {
                    Label("Büyük ekranda göster", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Button(action: { Haptic.play(.light); onSpeak() }) {
                    Label("Seslendir", systemImage: "speaker.wave.2")
                }
                .disabled(isListening)
            }
            if hasText {
                Button(action: { Haptic.play(.light); onCopy() }) {
                    Label("Kopyala", systemImage: "doc.on.doc")
                }
            }
            Button(action: { Haptic.play(.light); onEdit() }) {
                Label("Düzenle ve yeniden çevir", systemImage: "pencil")
            }
            .disabled(!canRetranslate)

            Button(role: .destructive, action: { Haptic.play(.light); onDelete() }) {
                Label("Sil", systemImage: "trash")
            }
        }
    }

    private var borderColor: Color {
        if line.failed {
            return Theme.crimson.opacity(0.35)
        }
        if isSpeaking {
            return Theme.navy.opacity(0.38)
        }
        return Theme.hairline
    }
}

// MARK: - History Sheet

// Keeps the newest line in view until the reader drags away from the end.
private struct ThreadScroll: UIViewRepresentable {
    let height: CGFloat
    let jump: Int
    let animated: Bool
    @Binding var following: Bool

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.jump = jump
        probe.height = height
        return probe
    }
    func updateUIView(_ probe: Probe, context: Context) {
        probe.report = { following = $0 }
        if probe.height != height { probe.height = height; probe.pin() }
        if probe.jump != jump { probe.jump = jump; probe.toEnd(animated:animated) }
    }

    @MainActor final class Probe: UIView {
        var report: ((Bool) -> Void)?
        var height: CGFloat = 0
        var jump = 0
        private var following = true
        private weak var scroll: UIScrollView?
        private var watches = [NSKeyValueObservation]()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard let found = parent as? UIScrollView, found !== scroll else { return }
            scroll = found
            watches = [
                found.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.moved() } },
                found.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.pin() } }
            ]
            pin()
        }
        private func end(_ view: UIScrollView) -> CGFloat {
            max(-view.adjustedContentInset.top,
                view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
        }
        private func touched(_ view: UIScrollView) -> Bool { view.isTracking || view.isDragging || view.isDecelerating }
        private func moved() {
            guard let scroll else { return }
            if end(scroll) - scroll.contentOffset.y <= 44 { set(true) }
            else if touched(scroll) { set(false) }
        }
        private func set(_ value: Bool) {
            guard value != following else { return }
            following = value
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.report?(self.following)
            }
        }
        // Runs after layout so a tall new card is measured before the position is restored.
        func pin() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.following, let scroll = self.scroll, !self.touched(scroll) else { return }
                let y = self.end(scroll)
                if abs(scroll.contentOffset.y - y) > 0.5 { scroll.setContentOffset(CGPoint(x:0,y:y),animated:false) }
            }
        }
        func toEnd(animated: Bool) {
            set(true)
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.scroll else { return }
                scroll.setContentOffset(CGPoint(x:0,y:self.end(scroll)),animated:animated)
            }
        }
    }
}

private struct HistorySheet: View {
    @State private var query = ""
    private var matching: [Line] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return studio.rows.reversed().filter {
            term.isEmpty || $0.source.localizedStandardContains(term) || $0.target.localizedStandardContains(term)
        }
    }
    @ObservedObject var studio: Studio
    let copiedID: UUID?
    let shareText: String
    let onCopy: (Line) -> Void
    let onFullscreen: (Line) -> Void
    let onEdit: (Line) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Geçmiş")
                    .font(Theme.display(22, relativeTo: .title2))
                    .foregroundStyle(Theme.navy)

                Spacer()

                if !studio.rows.isEmpty {
                    ShareLink(item: shareText) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.navy)
                            .frame(width: 34, height: 34)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(TapStyle())
                    .accessibilityLabel("Paylaş")

                    Button {
                        confirmClear = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.navyMuted)
                            .frame(width: 34, height: 34)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(TapStyle())
                    .disabled(studio.listening)
                    .opacity(studio.listening ? 0.4 : 1)
                    .accessibilityLabel("Temizle")
                }

                Button {
                    dismiss()
                } label: {
                    Text("Bitti")
                        .font(Theme.body(14, relativeTo: .subheadline))
                        .foregroundStyle(Theme.navy)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(TapStyle())
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Geçmişte ara",text:$query).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(TapStyle()).foregroundStyle(Theme.navyMuted)
                        .accessibilityLabel("Aramayı temizle")
                }
            }.padding(12).background(Theme.surface,in:RoundedRectangle(cornerRadius:12))
                .padding(.horizontal,18).padding(.bottom,12)
            ScrollView {
                LazyVStack(spacing: 10) {
                    if matching.isEmpty { Text("Sonuç yok").foregroundStyle(.secondary) }
                    ForEach(matching) { line in
                        HistoryItemRow(
                            line: line,
                            isSpeaking: studio.speakingID == line.id,
                            isCopied: copiedID == line.id,
                            isListening: studio.listening,
                            canRetranslate: studio.ready && !studio.loading && !studio.busy,
                            onSpeak: { studio.speak(line) },
                            onFullscreen: { onFullscreen(line) },
                            onCopy: { onCopy(line) },
                            onEdit: { onEdit(line) },
                            onRetry: { studio.retranslate(line.source, line: line) },
                            onDelete: {
                                studio.remove(line)
                            }
                        )
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 22)
            }
        }
        .background(Theme.cream.ignoresSafeArea())
        .tint(Theme.navy)
        .confirmationDialog(
            "Konuşma geçmişi silinsin mi?",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("Temizle", role: .destructive) {
                Haptic.play(.medium)
                studio.clear()
                dismiss()
            }
            Button("Vazgeç", role: .cancel) {}
        }
    }
}

private struct HistoryItemRow: View {
    let line: Line
    let isSpeaking: Bool
    let isCopied: Bool
    let isListening: Bool
    let canRetranslate: Bool
    let onSpeak: () -> Void
    let onFullscreen: () -> Void
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    private var shareText: String {
        [line.source, line.target].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("\(line.from.code) → \(line.to.code)")
                    .font(Theme.body(11, relativeTo: .caption2))
                    .tracking(0.5)
                    .foregroundStyle(Theme.navyMuted)

                Spacer(minLength: 4)

                Button(action: onSpeak) {
                    Image(systemName: isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSpeaking ? Theme.surface : Theme.navy)
                        .frame(width: 30, height: 30)
                        .background(isSpeaking ? Theme.navy : Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())
                .disabled(line.target.isEmpty || isListening)
                .opacity((line.target.isEmpty || isListening) ? 0.35 : 1)

                Button(action: onFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.navy)
                        .frame(width: 30, height: 30)
                        .background(Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())
                .disabled(line.target.isEmpty)
                .opacity(line.target.isEmpty ? 0.35 : 1)

                Button(action: onCopy) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isCopied ? Theme.sageInk : Theme.navyMuted)
                        .frame(width: 30, height: 30)
                        .background(isCopied ? Theme.pastelSage : Theme.creamDeep, in: Circle())
                }
                .buttonStyle(TapStyle())

                Menu {
                    Button(action: { Haptic.play(.light); onEdit() }) {
                        Label("Düzenle ve yeniden çevir", systemImage: "pencil")
                    }
                    .disabled(!canRetranslate)

                    Button(action: { Haptic.play(.light); onRetry() }) {
                        Label("Yeniden çevir", systemImage: "arrow.clockwise")
                    }
                    .disabled(!canRetranslate || line.source.isEmpty)

                    if !shareText.isEmpty {
                        ShareLink(item: shareText) {
                            Label("Paylaş", systemImage: "square.and.arrow.up")
                        }
                    }

                    Divider()

                    Button(role: .destructive, action: { Haptic.play(.light); onDelete() }) {
                        Label("Sil", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.navyMuted)
                        .frame(width: 30, height: 30)
                        .background(Theme.creamDeep, in: Circle())
                }
            }

            if !line.source.isEmpty {
                Button(action:onEdit) {
                    HStack { Text(line.source).font(Theme.body(16,relativeTo:.body)); Image(systemName:"pencil") }
                        .multilineTextAlignment(.leading).foregroundStyle(Theme.navyMuted)
                }.buttonStyle(TapStyle()).disabled(!canRetranslate)
            }

            if line.failed {
                HStack(spacing: 8) {
                    Text("Çevrilemedi")
                        .font(Theme.body(13, relativeTo: .footnote))
                        .foregroundStyle(Theme.crimson)
                    Spacer()
                    Button(action: onRetry) {
                        Text("Tekrar")
                            .font(Theme.body(12, relativeTo: .caption))
                            .foregroundStyle(Theme.crimson)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Theme.pastelRose, in: Capsule())
                    }
                    .buttonStyle(TapStyle())
                    .disabled(!canRetranslate)
                }
            } else if !line.target.isEmpty {
                Text(line.target)
                    .font(Theme.body(17, relativeTo: .body))
                    .foregroundStyle(Theme.navy)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(line.failed ? Theme.crimson.opacity(0.3) : Theme.hairline, lineWidth: 1)
        )
    }
}

// MARK: - Model Setup Card

private struct ModelSetupCard: View {
    @ObservedObject var studio: Studio
    let compact: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor private var clampedFraction: Double {
        let value = studio.fraction
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    @MainActor private var percentageText: String {
        "\(Int((clampedFraction * 100).rounded()))%"
    }

    @MainActor private var titleText: String {
        if studio.loading {
            return studio.stage.isEmpty ? "Model kuruluyor" : studio.stage
        }
        if studio.paused {
            return studio.stage.isEmpty ? "Duraklatıldı" : "\(studio.stage) · Duraklatıldı"
        }
        if clampedFraction > 0 || !studio.status.isEmpty {
            return studio.stage.isEmpty ? "Model kurulumu" : studio.stage
        }
        return "Çevrimdışı Model"
    }

    @MainActor private var detailMetrics: String {
        [studio.rate, studio.eta]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    @MainActor private var showProgressBar: Bool {
        studio.loading || studio.paused || clampedFraction > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                if studio.loading && clampedFraction <= 0 {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.pastelBlueInk)
                } else {
                    Image(systemName: iconName)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(studio.paused ? Theme.amberInk : Theme.pastelBlueInk)
                }

                Text(titleText)
                    .font(Theme.body(14, relativeTo: .subheadline))
                    .foregroundStyle(Theme.navy)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 6)

                if studio.loading {
                    Text(percentageText)
                        .font(Theme.body(13, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(Theme.pastelBlueInk)

                    if studio.canPause {
                        Button {
                            studio.pause()
                        } label: {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.navy)
                                .frame(width: 30, height: 30)
                                .background(Theme.surface, in: Circle())
                                .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(TapStyle())
                        .accessibilityLabel("Duraklat")
                    }
                } else {
                    Button {
                        studio.prepare()
                    } label: {
                        Text(actionTitle)
                            .font(Theme.body(13, relativeTo: .footnote))
                            .foregroundStyle(Theme.surface)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Theme.navy, in: Capsule())
                    }
                    .buttonStyle(TapStyle())
                }
            }

            if showProgressBar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Theme.surface.opacity(0.85))
                            .frame(height: 6)

                        Capsule()
                            .fill(studio.paused ? Theme.amberInk : Theme.navy)
                            .frame(width: max(clampedFraction > 0 ? 6 : 0, geo.size.width * clampedFraction), height: 6)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: clampedFraction)
                    }
                }
                .frame(height: 6)
            }

            if !studio.amount.isEmpty || !detailMetrics.isEmpty {
                metricsRow
            } else if !studio.sizeLabel.isEmpty && !studio.loading {
                Text(studio.sizeLabel)
                    .font(Theme.body(12, relativeTo: .caption))
                    .monospacedDigit()
                    .foregroundStyle(Theme.navyMuted)
            }
        }
        .padding(.horizontal, compact ? 12 : 14)
        .padding(.vertical, compact ? 10 : 12)
        .background(
            (studio.paused ? Theme.pastelSand : Theme.pastelBlue).opacity(compact ? 0.55 : 0.85),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke((studio.paused ? Theme.amberInk : Theme.pastelBlueInk).opacity(0.18), lineWidth: 1)
        )
    }

    @MainActor private var metricsRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    if !studio.amount.isEmpty {
                        Text(studio.amount)
                            .font(Theme.body(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Theme.navyMuted)
                    }
                    if !detailMetrics.isEmpty {
                        Text(detailMetrics)
                            .font(Theme.body(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Theme.pastelBlueInk)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    if !studio.amount.isEmpty {
                        Text(studio.amount)
                            .font(Theme.body(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Theme.navyMuted)
                    }

                    Spacer(minLength: 4)

                    if !detailMetrics.isEmpty {
                        Text(detailMetrics)
                            .font(Theme.body(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Theme.pastelBlueInk)
                    }
                }
            }
        }
    }

    @MainActor private var iconName: String {
        if studio.paused {
            return "pause.circle.fill"
        }
        if clampedFraction > 0 || !studio.status.isEmpty {
            return "arrow.clockwise.circle.fill"
        }
        return "arrow.down.circle.fill"
    }

    @MainActor private var actionTitle: String {
        if studio.paused {
            return "Devam Et"
        }
        if clampedFraction > 0 || !studio.status.isEmpty {
            return "Tekrar Dene"
        }
        return "Kur"
    }
}

// MARK: - Face-to-Face Fullscreen View

private struct FullscreenLineView: View {
    @ObservedObject var studio: Studio
    let initialLine: Line
    let isCopied: Bool
    let onCopy: (Line) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flipped = false

    @MainActor private var line: Line {
        studio.rows.first(where: { $0.id == initialLine.id }) ?? initialLine
    }

    @MainActor private var isSpeaking: Bool {
        studio.speakingID == line.id
    }

    var body: some View {

        VStack(spacing: 0) {
            HStack {
                Text("\(line.from.title) → \(line.to.title)")
                    .font(Theme.body(13, relativeTo: .footnote))
                    .foregroundStyle(Theme.navyMuted)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.navy)
                        .frame(width: 38, height: 38)
                        .background(Theme.surface, in: Circle())
                        .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(TapStyle())
                .accessibilityLabel("Kapat")
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 8)

            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 22) {
                        Text(line.target)
                            .font(Theme.body(38, relativeTo: .largeTitle))
                            .foregroundStyle(Theme.navy)
                            .multilineTextAlignment(.center)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)

                        if !line.source.isEmpty {
                            Rectangle()
                                .fill(Theme.hairline)
                                .frame(width: 56, height: 1)

                            Text(line.source)
                                .font(Theme.body(17, relativeTo: .body))
                                .foregroundStyle(Theme.navyMuted)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
            }
            .rotationEffect(.degrees(flipped ? 180 : 0))
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82), value: flipped)

            HStack(spacing: 12) {
                Button {
                    studio.speak(line)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                            .font(.system(size: 15, weight: .semibold))
                            .symbolEffect(.variableColor.iterative, isActive: isSpeaking && !reduceMotion)
                        Text("Seslendir")
                            .font(Theme.body(15, relativeTo: .subheadline))
                    }
                    .foregroundStyle(Theme.surface)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(Theme.navy, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(TapStyle())
                .disabled(line.target.isEmpty || studio.listening)
                .opacity((line.target.isEmpty || studio.listening) ? 0.4 : 1)

                Button {
                    flipped.toggle()
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(flipped ? Theme.pastelBlueInk : Theme.navy)
                        .frame(width: 50, height: 48)
                        .background(
                            flipped ? Theme.pastelBlue : Theme.surface,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Theme.hairline, lineWidth: 1)
                        )
                }
                .buttonStyle(TapStyle())
                .accessibilityLabel(flipped ? "Düz çevir" : "Karşıya çevir")

                Button {
                    onCopy(line)
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isCopied ? Theme.sageInk : Theme.navy)
                        .frame(width: 50, height: 48)
                        .background(
                            isCopied ? Theme.pastelSage : Theme.surface,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Theme.hairline, lineWidth: 1)
                        )
                }
                .buttonStyle(TapStyle())
                .accessibilityLabel(isCopied ? "Kopyalandı" : "Kopyala")
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .background(Theme.dock)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(height: 1)
            }
        }
        .background(Theme.cream.ignoresSafeArea())
    }
}

// MARK: - Edit & Retranslate Sheet

private struct EditLineSheet: View {
    let line: Line
    let canSubmit: Bool
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(line: Line, canSubmit: Bool, onSave: @escaping (String) -> Void) {
        self.line = line
        self.canSubmit = canSubmit
        self.onSave = onSave
        _text = State(initialValue: line.source)
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {

        VStack(spacing: 14) {
            HStack {
                Button("Vazgeç") {
                    dismiss()
                }
                .buttonStyle(TapStyle())
                .font(Theme.body(15, relativeTo: .body))
                .foregroundStyle(Theme.navyMuted)

                Spacer()

                Text("\(line.from.code) → \(line.to.code)")
                    .font(Theme.body(12, relativeTo: .caption))
                    .foregroundStyle(Theme.navyMuted)

                Spacer()

                Button("Çevir") {
                    commit()
                }
                .buttonStyle(TapStyle())
                .font(Theme.body(15, relativeTo: .headline))
                .foregroundStyle(canSubmit && !trimmed.isEmpty ? Theme.navy : Theme.navyMuted.opacity(0.4))
                .disabled(!canSubmit || trimmed.isEmpty)
            }
            .padding(.top, 8)

            TextField(line.from.title, text: $text, axis: .vertical)
                .font(Theme.body(17, relativeTo: .body))
                .foregroundStyle(Theme.navy)
                .lineLimit(3...10)
                .focused($focused)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

            Spacer(minLength: 0)

            Button {
                commit()
            } label: {
                Text("Yeniden Çevir")
                    .font(Theme.body(16, relativeTo: .headline))
                    .foregroundStyle(Theme.surface)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(
                        canSubmit && !trimmed.isEmpty ? Theme.navy : Theme.navyMuted.opacity(0.35),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
            .buttonStyle(TapStyle())
            .disabled(!canSubmit || trimmed.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
        .background(Theme.cream.ignoresSafeArea())
        .onAppear {
            focused = true
        }
    }

    private func commit() {
        guard canSubmit, !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}

// MARK: - Settings Sheet

private struct SettingsSheet: View {
    @AppStorage("pinyin") private var pinyin = true
    @ObservedObject var studio: Studio
    let onOpenSystemSettings: () -> Void

    @Environment(\.dismiss) private var dismiss

    @MainActor private var speedDescriptor: String {
        if studio.speed < 0.43 {
            return "Yavaş"
        }
        if studio.speed > 0.53 {
            return "Hızlı"
        }
        return "Normal"
    }

    @MainActor private var speedFormatted: String {
        String(format: "%.2f", studio.speed)
    }

    @MainActor private var isDefaultSpeed: Bool {
        abs(studio.speed - 0.48) < 0.005
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Ayarlar")
                    .font(Theme.display(22, relativeTo: .title2))
                    .foregroundStyle(Theme.navy)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Text("Bitti")
                        .font(Theme.body(15, relativeTo: .headline))
                        .foregroundStyle(Theme.navy)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(TapStyle())
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 12) {
                    speechCard
                    preferencesCard
                    modelCard
                    permissionCard
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 22)
            }
        }
        .background(Theme.cream.ignoresSafeArea())
        .tint(Theme.navy)
    }

    @MainActor private var speechCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $studio.autoSpeak) {
                Text("Otomatik seslendir")
                    .font(Theme.body(15, relativeTo: .body))
                    .foregroundStyle(Theme.navy)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(CompactPastelToggleStyle())

            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Konuşma hızı")
                        .font(Theme.body(15, relativeTo: .body))
                        .foregroundStyle(Theme.navy)

                    Spacer()

                    if !isDefaultSpeed {
                        Button {
                            studio.speed = 0.48
                        } label: {
                            Text("Sıfırla")
                                .font(Theme.body(12, relativeTo: .caption))
                                .foregroundStyle(Theme.pastelBlueInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Theme.pastelBlue, in: Capsule())
                        }
                        .buttonStyle(TapStyle())
                    }

                    Text("\(speedDescriptor) · \(speedFormatted)")
                        .font(Theme.body(13, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(Theme.navyMuted)
                }

                Slider(value: $studio.speed, in: 0.35...0.60, step: 0.01)
                    .onChange(of: studio.speed) { _, _ in Haptic.play(.selection) }
                    .tint(Theme.navy)

                HStack {
                    Text("0,35")
                        .font(Theme.body(11, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(Theme.navyMuted)
                    Spacer()
                    Text("0,60")
                        .font(Theme.body(11, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(Theme.navyMuted)
                }
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    @MainActor private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $studio.remember) {
                Text("Geçmişi hatırla")
                    .font(Theme.body(15, relativeTo: .body))
                    .foregroundStyle(Theme.navy)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(CompactPastelToggleStyle())

            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)

            Toggle(isOn:$studio.automatic) {
                Text("Konuşma dilini algıla").font(Theme.body(15,relativeTo:.body)).foregroundStyle(Theme.navy)
            }.toggleStyle(CompactPastelToggleStyle()).disabled(studio.listening)
            Divider()
            Toggle(isOn: $pinyin) {
                Text("Çince okunuş · Pinyin").font(Theme.body(15,relativeTo:.body)).foregroundStyle(Theme.navy)
            }.toggleStyle(CompactPastelToggleStyle())
            Divider()
            Toggle(isOn: $studio.haptics) {
                Text("Dokunsal geri bildirim")
                    .font(Theme.body(15, relativeTo: .body))
                    .foregroundStyle(Theme.navy)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(CompactPastelToggleStyle())
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    @MainActor private var modelCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Çevrimdışı model")
                    .font(Theme.body(15, relativeTo: .body))
                    .foregroundStyle(Theme.navy)

                Spacer()

                Text(modelBadgeText)
                    .font(Theme.body(12, relativeTo: .caption))
                    .foregroundStyle(modelBadgeStyle.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(modelBadgeStyle.fill, in: Capsule())
            }

            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)

            modelRow("Whisper Large v3 Turbo", "0,63 GB")
            modelRow("Hy-MT3", "1,01 GB")

            if !studio.oldModel.isEmpty {
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(height: 1)
                HStack(spacing: 10) {
                    modelRow("Eski model", studio.oldModel)
                    Button {
                        studio.removeOldModel()
                    } label: {
                        Text("Sil")
                            .font(Theme.body(13, relativeTo: .footnote))
                            .foregroundStyle(Theme.crimson)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.pastelRose, in: Capsule())
                    }
                    .buttonStyle(TapStyle())
                    .accessibilityLabel("Eski modeli sil")
                }
            }

            if !studio.ready {
                ModelSetupCard(studio: studio, compact: true)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func modelRow(_ name: String, _ size: String) -> some View {
        HStack {
            Text(name)
                .font(Theme.body(14, relativeTo: .subheadline))
                .foregroundStyle(Theme.navy)
            Spacer(minLength: 6)
            Text(size)
                .font(Theme.body(13, relativeTo: .footnote))
                .monospacedDigit()
                .foregroundStyle(Theme.navyMuted)
        }
    }

    @MainActor private var modelBadgeText: String {
        if studio.ready {
            return "Hazır"
        }
        if studio.loading {
            return "Kuruluyor"
        }
        if studio.paused {
            return "Duraklatıldı"
        }
        return "Kurulu değil"
    }

    @MainActor private var modelBadgeStyle: (fill: Color, ink: Color) {
        if studio.ready {
            return (Theme.pastelSage, Theme.sageInk)
        }
        if studio.loading {
            return (Theme.pastelBlue, Theme.pastelBlueInk)
        }
        return (Theme.pastelSand, Theme.amberInk)
    }

    @MainActor private var permissionCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Mikrofon izni")
                    .font(Theme.body(15, relativeTo: .body))
                    .foregroundStyle(Theme.navy)

                Text(studio.denied ? "Kapalı" : "Etkin")
                    .font(Theme.body(12, relativeTo: .caption))
                    .foregroundStyle(studio.denied ? Theme.crimson : Theme.sageInk)
            }

            Spacer()

            Button {
                onOpenSystemSettings()
            } label: {
                HStack(spacing: 5) {
                    Text("iOS Ayarları")
                        .font(Theme.body(13, relativeTo: .footnote))
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(studio.denied ? Theme.surface : Theme.navy)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    studio.denied ? Theme.crimson : Theme.creamDeep,
                    in: Capsule()
                )
            }
            .buttonStyle(TapStyle())
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(studio.denied ? Theme.crimson.opacity(0.28) : Theme.hairline, lineWidth: 1)
        )
    }
}

// MARK: - Haptics

@MainActor enum Haptic {
    enum Kind { case selection, light, medium, rigid }
    static let played = Notification.Name("HapticPlayed")
    // Generators stay alive so the Taptic Engine is not released before it plays.
    private static let picker = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style:.light)
    private static let medium = UIImpactFeedbackGenerator(style:.medium)
    private static let rigid = UIImpactFeedbackGenerator(style:.rigid)
    static var enabled: Bool { UserDefaults.standard.object(forKey:"haptics") as? Bool ?? true }

    static func prepare() { if enabled { medium.prepare() } }
    static func play(_ kind: Kind) {
        guard enabled else { return }
        DispatchQueue.main.async {
            switch kind {
            case .selection: picker.selectionChanged()
            case .light: light.impactOccurred(intensity:1)
            case .medium: medium.impactOccurred(intensity:1)
            case .rigid: rigid.impactOccurred(intensity:1)
            }
            NotificationCenter.default.post(name:played,object:nil)
        }
    }
}

// The plain look with a tap felt on every completed press, never on a scroll.
struct TapStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role:configuration.role, action: {
            Haptic.play(.light)
            configuration.trigger()
        }) { configuration.label }
        .buttonStyle(.plain)
    }
}

// MARK: - Toggle Style

private struct CompactPastelToggleStyle: ToggleStyle {
    var activeTrack: Color = Theme.navy
    var activeThumb: Color = Theme.pastelBlue

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)

                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? activeTrack : Theme.creamDeep)
                        .frame(width: 38, height: 22)
                        .overlay(
                            Capsule()
                                .stroke(
                                    configuration.isOn ? activeTrack : Theme.hairline,
                                    lineWidth: 1
                                )
                        )

                    Circle()
                        .fill(configuration.isOn ? activeThumb : Theme.surface)
                        .frame(width: 16, height: 16)
                        .padding(3)
                }
            }
        }
        .buttonStyle(TapStyle())
        .accessibilityValue(configuration.isOn ? "Açık" : "Kapalı")
    }
}

// MARK: - Theme

enum Theme {
    static func tone(_ light:UInt32,_ dark:UInt32) -> Color {
        Color(uiColor:UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red:CGFloat((hex >> 16) & 255)/255, green:CGFloat((hex >> 8) & 255)/255,
                           blue:CGFloat(hex & 255)/255, alpha:1)
        })
    }
    static let cream = tone(0xF5F7F5,0x101718)
    static let tide = tone(0x14BAA5,0x16D6B3)
    static let sky = tone(0x508DEE,0x448AFF)
    static let dock = cream
    static let surface = tone(0xFFFFFF,0x192324)
    static let creamDeep = tone(0xEDF1EF,0x263435)
    static let navy = tone(0x142D30,0xEDF6F2)
    static let navyMuted = tone(0x526463,0xAFBFBD)
    static let hairline = navy.opacity(0.10)
    static let pastelBlue = tone(0xE0F1ED,0x203C39)
    static let pastelBlueInk = tone(0x12665D,0x7EE0CB)
    static let pastelSage = pastelBlue
    static let sageInk = pastelBlueInk
    static let pastelSand = tone(0xE9ECF4,0x293449)
    static let amberInk = tone(0x3F587F,0xAECAF9)
    static let pastelRose = tone(0xFCE3DE,0x492622)
    static let crimson = tone(0xBE4032,0xFF9789)

    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle = .title2) -> Font {
        .custom("PlayfairDisplay-SemiBold", size: size, relativeTo: style)
    }

    static func body(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("SourceSans3-Regular", size: size, relativeTo: style)
    }

}

private struct RestMark: View {
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().frame(width: 4, height: [8, 18, 28, 18, 8][i])
            }
        }
        .foregroundStyle(Theme.sageInk.opacity(0.42))
        .accessibilityHidden(true)
    }
}

private struct RecordingLight: View {
    let active: Bool
    let cancel: Bool
    let level: Float
    let reduceMotion: Bool
    var body: some View {
        let power = reduceMotion ? 0.0 : Double(min(1, max(0, (level - 0.12) / 0.7)))
        let left = cancel ? Theme.crimson : Theme.tide
        let right = cancel ? Theme.crimson : Theme.sky
        GeometryReader { geo in
            LinearGradient(colors:[left, right], startPoint:.leading, endPoint:.trailing)
                .mask(LinearGradient(stops:[
                    .init(color:.clear, location:0),
                    .init(color:.black.opacity(0.23), location:0.48),
                    .init(color:.black, location:1)
                ], startPoint:.top, endPoint:.bottom))
                .frame(height:geo.size.height * CGFloat(0.62 + 0.38 * power))
                .frame(maxHeight:.infinity,alignment:.bottom)
                .opacity(active ? 0.60 + 0.34 * power : 0)
                .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:power)
                .animation(reduceMotion ? nil : .easeOut(duration:active ? 0.12 : 0.18),value:active)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HoldSurface: UIViewRepresentable {
    let begin: () -> Void
    let move: (Bool) -> Void
    let finish: (Bool) -> Void

    func makeCoordinator() -> Handler { Handler(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target:context.coordinator, action:#selector(Handler.pressed(_:)))
        press.minimumPressDuration = 0.30
        press.allowableMovement = 22
        view.addGestureRecognizer(press)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.owner = self }

    @MainActor final class Handler: NSObject {
        var owner: HoldSurface
        var startY: CGFloat = 0
        init(_ owner: HoldSurface) { self.owner = owner }

        @objc func pressed(_ press: UILongPressGestureRecognizer) {
            let y = press.location(in:nil).y
            switch press.state {
            case .began:
                startY = y
                owner.begin()
            case .changed: owner.move(startY - y >= 86)
            case .ended: owner.finish(startY - y >= 86)
            case .cancelled, .failed: owner.finish(true)
            default: break
            }
        }
    }
}
