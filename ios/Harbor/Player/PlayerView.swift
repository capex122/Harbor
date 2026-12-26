import AetherEngine
import AVKit
import SwiftUI

struct PlayerView: View {
    @State private var player = PlayerController.shared
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var flash: String?

    var body: some View {
        ZStack {
            Color.black
            if let engine = player.engine {
                AetherPlayerSurface(engine: engine)
                    .opacity(player.hasPicture ? 1 : 0)
                SubtitleOverlay(engine: engine, raised: showControls)
            }
            gestures
            if player.isWaiting, player.failure == nil {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large).tint(.white)
                    if let text = player.isFindingNext ? "Finding the next episode" : player.notice {
                        Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .allowsHitTesting(false)
            }
            if let flash {
                Text(flash).font(.title2.bold()).padding(18).background(.black.opacity(0.55), in: .capsule)
                    .allowsHitTesting(false)
            }
            if let failure = player.failure { failureView(failure) }
            else if showControls { controls.transition(.opacity) }
            if let engine = player.engine, player.failure == nil {
                SkipButton(player: player, clock: engine.clock)
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear { Orientation.lock(.landscape); scheduleHide() }
        .onDisappear { Orientation.lock(nil); hideTask?.cancel() }
        .onChange(of: player.isPlaying) { scheduleHide() }
        .accessibilityAction(.escape) { player.close() }
    }

    private var gestures: some View {
        HStack(spacing: 0) {
            tapZone { player.skip(-10); show(flash: "−10 s") }
            tapZone { player.skip(10); show(flash: "+10 s") }
        }
        .gesture(MagnifyGesture().onEnded { player.fills = $0.magnification > 1 })
    }

    private func tapZone(_ double: @escaping () -> Void) -> some View {
        Color.clear.contentShape(.rect)
            .onTapGesture(count: 2, perform: double)
            .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { showControls.toggle() }; scheduleHide() }
    }

    private func show(flash text: String) {
        flash = text
        Task { try? await Task.sleep(for: .milliseconds(600)); if flash == text { flash = nil } }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard showControls, player.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { showControls = false }
        }
    }

    // MARK: Controls

    private var controls: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.3),
                                   .init(color: .clear, location: 0.6), .init(color: .black.opacity(0.8), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack {
                topBar
                Spacer()
                if let engine = player.engine {
                    if player.request?.isLive == true { liveBar } else { Scrubber(player: player, clock: engine.clock, touched: scheduleHide) }
                }
            }
            .safeAreaPadding()
            .padding(.vertical, 8)
            HStack(spacing: 56) {
                if player.request?.isLive != true {
                    icon("gobackward.10", "Back 10 seconds", size: 30) { player.skip(-10) }
                }
                icon(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", size: 44) { player.toggle() }
                    .opacity(player.isWaiting ? 0 : 1)
                if player.request?.isLive != true {
                    icon("goforward.10", "Forward 10 seconds", size: 30) { player.skip(10) }
                }
            }
        }
    }

    private func icon(_ name: String, _ label: String, size: CGFloat = 19, action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: {
            Image(systemName: name).font(.system(size: size, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            icon("xmark", "Close player") { player.close() }
            VStack(alignment: .leading, spacing: 2) {
                Text(player.request?.title ?? "").font(.headline).lineLimit(1)
                if let s = player.request?.subtitle { Text(s).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
            }
            Spacer(minLength: 12)
            if player.pipPossible {
                icon("pip.enter", "Picture in Picture") { player.pip?.start() }
            }
            RoutePicker().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
            icon(player.fills ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                 player.fills ? "Fit picture" : "Fill screen") { player.fills.toggle() }
            trackMenu
            if player.request?.isLive != true { moreMenu }
        }
    }

    private var trackMenu: some View {
        Menu {
            Menu("Subtitles") {
                Button { player.selectSubtitle(nil) } label: { check("Off", player.activeSubtitle == nil) }
                ForEach(player.subtitleTracks) { t in
                    Button { player.selectSubtitle(t) } label: { check(Self.label(t), player.activeSubtitle == t.id) }
                }
            }
            Menu("Audio") {
                ForEach(player.audioTracks) { t in
                    Button { player.selectAudio(t) } label: { check(Self.label(t), player.activeAudio == t.id) }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Audio and subtitles")
    }

    private var moreMenu: some View {
        Menu {
            Menu("Speed") {
                ForEach([0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in
                    Button { player.setRate(r) } label: { check("\(r.formatted())×", player.rate == r) }
                }
            }
            if let source = player.request?.sourceName { Section(source) {} }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
        }
        .accessibilityLabel("More")
    }

    @ViewBuilder private func check(_ text: String, _ on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    static func label(_ t: TrackInfo) -> String {
        let lang = t.language.map { Lang.name($0) }
        var parts = [t.name.isEmpty ? (lang ?? "Track") : t.name]
        if let lang, !t.name.localizedCaseInsensitiveContains(lang) { parts.insert(lang, at: 0) }
        if t.channels > 2 { parts.append(t.channels == 6 ? "5.1" : t.channels == 8 ? "7.1" : "\(t.channels) ch") }
        if t.isForced { parts.append("Forced") }
        return parts.joined(separator: " · ")
    }

    private var liveBar: some View {
        HStack {
            Label("LIVE", systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(.red)
            Spacer()
        }
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text("This could not be played").font(.title3.bold())
            Text(message).font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                .lineLimit(4).frame(maxWidth: 460)
            HStack {
                Button("Close") { player.close() }.buttonStyle(.bordered)
                Button("Try again") { player.retry() }.buttonStyle(.borderedProminent)
            }
        }
        .tint(Theme.accent)
        .padding(30)
    }
}

/// The only part of the controls that follows the clock, so ten ticks a second redraw a bar and two labels.
/// It is not in the view tree at all while the controls are hidden.
private struct Scrubber: View {
    let player: PlayerController
    @ObservedObject var clock: PlaybackClock
    let touched: () -> Void
    @State private var dragging: Double?

    var body: some View {
        let duration = max(player.duration, 1)
        let time = dragging ?? clock.currentTime
        VStack(spacing: 4) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: 5)
                    Capsule().fill(.white.opacity(0.35)).frame(width: w * fraction(clock.bufferedPosition, duration), height: 5)
                    Capsule().fill(Theme.accent).frame(width: w * fraction(time, duration), height: 5)
                    Circle().fill(.white).frame(width: dragging == nil ? 14 : 20)
                        .offset(x: w * fraction(time, duration) - (dragging == nil ? 7 : 10))
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragging = Double(min(max(0, $0.location.x / w), 1)) * duration; touched() }
                    .onEnded { _ in
                        if let d = dragging { player.seek(to: d) }
                        // Keep the knob where the finger left it until the seek lands.
                        Task { try? await Task.sleep(for: .milliseconds(500)); dragging = nil }
                        touched()
                    })
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(Self.text(time))
            .accessibilityAdjustableAction { player.skip($0 == .increment ? 10 : -10) }
            HStack {
                Text(Self.text(time))
                Spacer()
                if player.nextVideo != nil {
                    Button("Next episode", systemImage: "forward.end.fill") { player.playNext() }.font(.subheadline.bold())
                        .buttonStyle(.plain)
                    Spacer()
                }
                Text("−" + Self.text(max(0, duration - time)))
            }
            .font(.caption.monospacedDigit())
        }
    }

    private func fraction(_ t: Double, _ d: Double) -> CGFloat { t.isFinite ? CGFloat(min(1, max(0, t / d))) : 0 }

    static func text(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Offers to skip an intro, or to go to the next episode at the credits.
private struct SkipButton: View {
    let player: PlayerController
    let clock: PlaybackClock
    @State private var active: SkipSegment?
    @State private var skipped: Set<SkipSegment> = []

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if let active {
                    let isNext = active.kind == .credits && player.nextVideo != nil
                    Button(isNext ? "Next episode" : active.label) {
                        isNext ? player.playNext() : player.seek(to: active.end)
                    }
                    .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black).fontWeight(.semibold)
                }
            }
        }
        .safeAreaPadding()
        .padding(.bottom, 74)
        .onReceive(clock.$currentTime) { t in
            guard !player.segments.isEmpty || active != nil else { return }
            let now = player.segments.first { t >= $0.start && t < $0.end - 1 }
            guard now != active else { return }
            active = now
            if let now, now.kind != .credits, AppSettings.shared.autoSkipIntro, skipped.insert(now).inserted {
                player.seek(to: now.end)
            }
        }
    }
}

/// Draws the current subtitle. The body only runs when the visible lines change, not on every clock tick.
private struct SubtitleOverlay: View {
    let engine: AetherEngine
    var raised: Bool
    @State private var visible: [SubtitleCue] = []
    @State private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { g in
            ZStack {
                ForEach(visible) { cue in
                    if case .image(let image) = cue.body { picture(image, in: g.size) }
                }
                VStack(spacing: 4) {
                    Spacer()
                    ForEach(visible) { cue in
                        if let text = Self.styled(cue) {
                            text.font(.system(size: settings.subtitleSize, weight: .semibold))
                                .multilineTextAlignment(.center)
                                .shadow(color: .black, radius: 1.5, x: 0, y: 1)
                                .shadow(color: .black.opacity(0.8), radius: 3)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 60)
                .padding(.bottom, raised ? 84 : 26)
            }
        }
        .allowsHitTesting(false)
        .onReceive(engine.clock.$sourceTime) { t in
            let now = engine.isSubtitleActive ? engine.subtitleCues.filter { $0.startTime <= t && t < $0.endTime } : []
            if now != visible { visible = now }
        }
    }

    private static func styled(_ cue: SubtitleCue) -> Text? {
        switch cue.body {
        case .text(let s): return Text(s)
        case .richText(let runs):
            return runs.reduce(Text("")) { out, r in
                var t = Text(r.text)
                if r.isBold { t = t.bold() }
                if r.isItalic { t = t.italic() }
                if r.isUnderlined { t = t.underline() }
                return out + t
            }
        case .image: return nil
        }
    }

    /// `position` is normalized to the picture, which is fitted into the screen.
    private func picture(_ image: SubtitleImage, in size: CGSize) -> some View {
        let w = CGFloat(engine.sourceVideoWidth), h = CGFloat(engine.sourceVideoHeight)
        let canvas = image.canvasSize.width > 0 ? image.canvasSize : CGSize(width: max(w, 16), height: max(h, 9))
        let fitted = AVMakeRect(aspectRatio: canvas, insideRect: CGRect(origin: .zero, size: size))
        let p = image.position
        return Image(decorative: image.cgImage, scale: 1).resizable()
            .frame(width: p.width * fitted.width, height: p.height * fitted.height)
            .position(x: fitted.minX + p.midX * fitted.width, y: fitted.minY + p.midY * fitted.height)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = true
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
