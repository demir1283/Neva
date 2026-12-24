import SwiftUI
import AppKit
import Observation

/// Keep high-frequency changes local to the line. The label only observes whole seconds.
@MainActor
@Observable
final class PlayerScrub {
    private(set) var seconds: Double?
    private(set) var displayedSecond: Double?

    @ObservationIgnored private var owner: Int?

    func preview(_ value: Double, token: Int) {
        owner = token
        update(value)
    }

    func cancel(token: Int) {
        guard owner == token else { return }
        owner = nil
        update(nil)
    }

    func finish(_ value: Double, token: Int, currentToken: Int) -> Double? {
        guard owner == token else { return nil }
        cancel(token: token)
        return token == currentToken ? value : nil
    }

    static func position(x: CGFloat, width: CGFloat, duration: Double) -> Double {
        min(max(x / max(1, width), 0), 1) * duration
    }

    func update(_ value: Double?) {
        guard seconds != value else { return }
        seconds = value
        let second = value?.rounded(.down)
        if displayedSecond != second { displayedSecond = second }
    }
}

/// Floating glass player capsule at the bottom of the content area.
struct PlayerBar: View {
    @Environment(AppModel.self) private var app
    @ViewState var hover = false
    @ViewState private var scrub = PlayerScrub()
    /// Width the right-hand controls actually take (measured): the side columns are at
    /// least this wide, so no button ever spills over the now-playing block.
    @ViewState var trailingWidth: CGFloat = 0
    @Environment(\.density) private var d

    var body: some View {
        GeometryReader { geo in
            // Three widths: below 820 pt the short set of controls; up to 960 pt all of
            // them with a shorter volume slider (they then fit the 240 pt columns); above,
            // the long slider. The now-playing block keeps ~300 pt or more throughout.
            let compact = geo.size.width < 820
            let slider: CGFloat = geo.size.width < 960 ? 48 : 80
            // Layout rule: the controls sit in two equally wide side columns, so the
            // now-playing block between them is always exactly centred in the bar. Inside
            // the block the cover is as tall as the text column and the times sit at its
            // right end; the song's progress runs along the bottom edge of the capsule.
            let side: CGFloat = max(compact ? 110 : 240, trailingWidth)
            // When centring would leave the now-playing block too little room (a laptop's
            // own screen: the left column, as wide as the right one, is mostly empty), the
            // block moves left, next to the transport buttons, and takes that room instead.
            let centred = geo.size.width - 32 - 24 - 2 * side
            let besideTransport = centred < Self.roomyCentre
            HStack(spacing: 12) {
                TransportControls(compact: compact)
                    .fixedSize()
                    .frame(width: besideTransport ? nil : side, alignment: .leading)
                NowPlayingCenter(artSide: d.playerBar - 14, scrub: scrub)
                    .padding(.leading, besideTransport ? 6 : 0)
                    .frame(maxWidth: .infinity, alignment: besideTransport ? .leading : .center)
                TrailingControls(compact: compact, slider: slider)
                    .fixedSize()
                    .background(GeometryReader { g in
                        Color.clear.preference(key: TrailingWidthKey.self, value: g.size.width)
                    })
                    .frame(width: besideTransport ? nil : side, alignment: .trailing)
            }
            .onPreferenceChange(TrailingWidthKey.self) { width in
                if trailingWidth != width { trailingWidth = width }
            }
            .padding(.horizontal, 16)
            .frame(width: geo.size.width, height: d.playerBar)
            // A wash of the window's colour under the glass keeps the buttons and the title
            // readable over busy covers; on hover the bar grows a touch and turns more solid.
            .background(
                Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(hover ? 0.72 : Self.restingWash))
            )
            .glassCapsule()
            .overlay(alignment: .bottom) {
                EdgeProgress(scrub: scrub)
                    // On the flat part of the capsule's bottom edge, between its round ends.
                    .padding(.horizontal, d.playerBar / 2)
            }
            .scaleEffect(hover ? 1.012 : 1, anchor: .center)
            .shadow(color: .black.opacity(hover ? 0.22 : 0), radius: 16, y: 6)
            .onHover { h in
                guard h != hover else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { hover = h }
            }
        }
        .frame(height: d.playerBar)
    }

    /// How much of the window's colour sits under the glass at rest (0: clear glass).
    private static let restingWash: Double = 0.5

    /// Below this, the centred now-playing block cuts titles short (cover, a readable title
    /// and the times).
    private static let roomyCentre: CGFloat = 420
}

private struct TrailingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TransportControls: View {
    let compact: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        HStack(spacing: compact ? 6 : 10) {
            if !compact {
                ToolbarIconButton(system: "shuffle", size: 14, help: M.t("Karıştır", "Shuffle")) { e.shuffle() }
            }
            ToolbarIconButton(system: "backward.fill", size: 16, bounce: true, help: M.t("Önceki", "Previous")) { e.previous() }
            Button { e.togglePlay() } label: {
                ZStack {
                    if e.isLoading && e.track != nil {
                        ProgressView().controlSize(.small)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else {
                        // Play ⇄ pause morphs with a symbol replace, plus a small bounce.
                        Image(systemName: e.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.primary)
                            .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                            .symbolEffect(.bounce.down, value: e.isPlaying)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: e.isPlaying)
                .animation(.easeInOut(duration: 0.2), value: e.isLoading && e.track != nil)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .help(e.isPlaying ? M.t("Duraklat", "Pause") : M.t("Çal", "Play"))
            .accessibilityLabel(e.isPlaying ? M.t("Duraklat", "Pause") : M.t("Çal", "Play"))
            ToolbarIconButton(system: "forward.fill", size: 16, bounce: true, help: M.t("Sonraki", "Next")) { e.next() }
            if !compact {
                ToolbarIconButton(system: e.repeatMode == .one ? "repeat.1" : "repeat", size: 14,
                                  active: e.repeatMode != .off,
                                  help: M.t("Tekrarlama: \(e.repeatMode == .off ? "Kapalı" : (e.repeatMode == .all ? "Tümü" : "Tek şarkı"))", "Repeat: \(e.repeatMode == .off ? M.t("Kapalı", "Off") : (e.repeatMode == .all ? M.t("Tümü", "All") : M.t("Tek şarkı", "One song")))")) {
                    e.cycleRepeat()
                }
            }
        }
        .disabled(e.track == nil)
    }
}

private struct NowPlayingCenter: View {
    /// Height of the cover (and of the text column beside it).
    let artSide: CGFloat
    // Pass the reference through without observing positions in the artwork and metadata.
    let scrub: PlayerScrub
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        // Videos get their real 16:9 frame (mqdefault has no black bars), songs a square cover.
        let isVideo = e.track?.artwork?.contains("ytimg.com") ?? false
        HStack(spacing: 10) {
            Artwork(url: isVideo ? e.track.map { "https://i.ytimg.com/vi/\($0.videoId)/mqdefault.jpg" } : e.track?.artwork,
                    cornerRadius: 5)
                .frame(width: isVideo ? (artSide * 16 / 9).rounded() : artSide, height: artSide)
                .animation(.easeInOut(duration: 0.25), value: isVideo)

            Group {
                if let t = e.track {
                    let albumId = e.currentAlbumId
                    VStack(alignment: .leading, spacing: 2) {
                        Marquee(id: t.videoId) {
                            HoverLink(t.title, font: .system(size: 13, weight: .semibold), color: .primary,
                                      action: albumId.map { id in { app.openAlbum(id) } })
                                .help(albumId == nil ? "" : M.t("Albüme git", "Go to album"))
                        }
                        Marquee(id: t.videoId + "a") {
                            ArtistByline(artists: e.currentArtists, fallback: t.artist, font: .system(size: 11.5))
                        }
                    }
                    .id(t.videoId)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)),
                                            removal: .opacity.combined(with: .offset(y: -6))))
                } else {
                    Text(M.t("Çalan bir şey yok", "Nothing playing"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if e.track != nil {
                TimeReadout(scrub: scrub)
            }
        }
        .frame(height: artSide)
        // One block of fixed maximum width, centred in the bar by its parent.
        .frame(maxWidth: 520)
        .animation(.easeInOut(duration: 0.35), value: e.track?.videoId)
    }
}

/// "1:23 / 3:45" at the right end of the now-playing block. While the edge line is
/// dragged it shows the time the song would jump to.
private struct TimeReadout: View {
    let scrub: PlayerScrub
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        let duration = e.track?.duration ?? 0
        // Wakes once per second of the song, only while it plays and a window is on screen.
        let preview = scrub.displayedSecond
        let ticking = preview == nil && e.isPlaying && !e.isLoading && AppActivity.shared.isVisible
        TimelineView(PlaybackSchedule(position: preview ?? e.position,
                                      date: preview == nil ? e.positionDate : .distantPast,
                                      running: ticking, step: 1)) { ctx in
            let pos = min(max(preview ?? e.position(at: ctx.date), 0), duration)
            Text(formatTime(pos) + " / " + formatTime(duration))
        }
        .font(.system(size: 10.5).monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        .opacity(duration > 0 ? 1 : 0)
    }
}

/// The song's progress as a line along the bottom edge of the capsule. Thin while
/// listening; under the pointer (and while dragged) it thickens so it is easy to grab.
private struct EdgeProgress: View {
    let scrub: PlayerScrub
    @Environment(AppModel.self) private var app
    @ViewState var hover = false

    var body: some View {
        let e = app.engine
        let duration = e.track?.duration ?? 0
        let preview = scrub.seconds
        let thick = hover || preview != nil
        // It flows while the song plays, moved by the system's compositor (FlowLine): set
        // up again only on a seek, a pause or a new song, never per frame.
        let running = preview == nil && duration > 0 && e.isPlaying && !e.isLoading && AppActivity.shared.isVisible
        GeometryReader { g in
            let w = g.size.width
            FlowLine(fraction: duration > 0 ? (preview ?? e.position) / duration : 0,
                     at: preview == nil ? e.positionDate : .distantPast,
                     rate: running ? 1 / duration : 0,
                     track: NSColor.labelColor.withAlphaComponent(0.1),
                     fill: NSColor.labelColor.withAlphaComponent(thick ? 0.8 : 0.55))
                .frame(height: thick ? 5 : 2.5)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .overlay {
                    // Replacing just the hit area cancels the old gesture without
                    // restarting the compositor animation on the progress line.
                    ProgressDrag(scrub: scrub, token: e.playback.playToken, width: w, duration: duration)
                        .id(e.playback.playToken)
                }
        }
        // A strip just tall enough to grab, kept clear of the buttons above it.
        .frame(height: 8)
        .disabled(e.track == nil || duration <= 0)
        .onHover { h in
            guard h != hover else { return }
            withAnimation(.easeOut(duration: 0.12)) { hover = h }
        }
        .animation(.easeOut(duration: 0.12), value: thick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(M.t("Çalma konumu", "Playback position"))
        .accessibilityValue(duration > 0 ? "\(formatTime(min(max(preview ?? e.position(at: Date()), 0), duration))) / \(formatTime(duration))" : "")
        .accessibilityAdjustableAction { direction in
            guard e.track != nil, duration > 0 else { return }
            let current = min(max(e.position(at: Date()), 0), duration)
            switch direction {
            case .increment: e.seek(to: min(duration, current + 10))
            case .decrement: e.seek(to: max(0, current - 10))
            @unknown default: break
            }
        }
    }
}

private struct ProgressDrag: View {
    let scrub: PlayerScrub
    let token: Int
    let width: CGFloat
    let duration: Double
    @Environment(AppModel.self) private var app
    @GestureState private var dragging = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { drag in
                        guard token == app.engine.playback.playToken else { return }
                        let value = PlayerScrub.position(x: drag.location.x, width: width, duration: duration)
                        scrub.preview(value, token: token)
                    }
                    .onEnded { drag in
                        let engine = app.engine
                        let value = PlayerScrub.position(x: drag.location.x, width: width, duration: duration)
                        if let target = scrub.finish(value, token: token, currentToken: engine.playback.playToken) {
                            engine.seek(to: target)
                        }
                    }
            )
            .onChange(of: dragging) { _, active in
                if !active { scrub.cancel(token: token) }
            }
            .onDisappear { scrub.cancel(token: token) }
    }
}

/// Minimal slider: thin track that thickens on hover.
struct ThinSlider: View {
    var value: Double
    var onChanged: (Double) -> Void
    var onEnded: (Double) -> Void
    var tint: Color = .primary
    @ViewState var hover = false
    @ViewState var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let v = min(max(value.isFinite ? value : 0, 0), 1)
            let thickness: CGFloat = hover || dragging ? 5 : 3
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15)).frame(height: thickness)
                Capsule().fill(tint.opacity(0.75)).frame(width: w * v, height: thickness)
            }
            .frame(width: w, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { d in
                        if !dragging { dragging = true }
                        onChanged(min(max(d.location.x / w, 0), 1))
                    }
                    .onEnded { d in
                        if dragging { dragging = false }
                        onEnded(min(max(d.location.x / w, 0), 1))
                    }
            )
        }
        .frame(height: 10)
        .onHover { h in
            guard h != hover else { return }
            withAnimation(.easeOut(duration: 0.12)) { hover = h }
        }
    }
}

private struct TrailingControls: View {
    let compact: Bool
    /// Width of the volume slider.
    var slider: CGFloat = 80
    @Environment(AppModel.self) private var app
    @AppStorage(AudioSettings.crossfadeKey) private var crossfade = 0

    var body: some View {
        HStack(spacing: 4) {
            RatingControls(compact: compact)
            if !compact {
                ShareButton()
                PlaylistMembershipButton()
            }
            VolumeControls(compact: compact, slider: slider)
            if !compact || crossfade > 0 { CrossfadeButton() }
            if !compact || app.engine.sleepTimer != .off { SleepButton() }
            OutputButton()
            LyricsButton()
        }
        .animation(.soft, value: app.engine.sleepTimer)
    }
}

private struct RatingControls: View {
    let compact: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        if !compact {
            ToolbarIconButton(system: e.likeStatus == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                              size: 14, active: e.likeStatus == .dislike,
                              help: e.likeStatus == .dislike ? M.t("Beğenmemeyi Geri Al", "Undo Dislike")
                                  : M.t("Beğenmedim", "Dislike")) { e.dislike() }
                .disabled(e.track == nil)
        }
        ToolbarIconButton(system: e.likeStatus == .like ? "hand.thumbsup.fill" : "hand.thumbsup",
                          size: 14, active: e.likeStatus == .like, help: M.t("Beğen", "Like")) { e.like() }
            .disabled(e.track == nil)
    }
}

private struct PlaylistMembershipButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        if e.loggedIn {
            let lists = e.savedIn
            let saved = !lists.isEmpty
            let titles = lists.joined(separator: ", ")
            ToolbarIconButton(system: saved ? "text.badge.checkmark" : "text.badge.plus", size: 14, active: saved,
                              help: saved ? M.t("Şu listelerde: \(titles) — başka bir listeye ekle", "In \(titles) — add to another playlist")
                                          : M.t("Çalma listesine ekle", "Add to playlist")) {
                app.addCurrentToPlaylist()
            }
            .disabled(e.track == nil)
        }
    }
}

private struct LyricsButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        let hasLyrics = LyricsCenter.shared.available(for: e.track?.videoId)
        let isSet = hasLyrics && LyricsCenter.shared.hasSetlist
        let open = app.isPanelVisible && app.showLyrics
        ToolbarIconButton(system: isSet ? "list.bullet.rectangle" : "quote.bubble", size: 14, active: hasLyrics && open,
                          help: !hasLyrics ? M.t("Bu şarkının sözleri yok", "This song has no lyrics")
                              : isSet ? (open ? M.t("Set listesini gizle", "Hide the set list") : M.t("Set listesini göster", "Show the set list"))
                              : (open ? M.t("Şarkı sözlerini gizle", "Hide lyrics") : M.t("Şarkı sözlerini göster", "Show lyrics"))) {
            app.toggleLyrics()
        }
        .disabled(!hasLyrics)
        .opacity(hasLyrics ? 1 : 0.35)
    }
}

private struct VolumeControls: View {
    let compact: Bool
    let slider: CGFloat
    @Environment(AppModel.self) private var app

    var body: some View {
        let e = app.engine
        ToolbarIconButton(system: volumeIcon(e), size: 14, help: e.muted ? M.t("Sesi aç", "Unmute") : M.t("Sessiz", "Mute")) { e.toggleMute() }
        if !compact {
            ThinSlider(value: e.muted ? 0 : e.volume / 100,
                       onChanged: { e.setVolume(($0 * 100).rounded()) },
                       onEnded: { e.setVolume(($0 * 100).rounded()) })
                .frame(width: slider)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(M.t("Ses düzeyi", "Volume"))
                .accessibilityValue("\(Int(e.muted ? 0 : e.volume))%")
                .accessibilityAdjustableAction { direction in
                    let current = e.muted ? 0 : e.volume
                    switch direction {
                    case .increment: e.setVolume(min(100, current + 5))
                    case .decrement: e.setVolume(max(0, current - 5))
                    @unknown default: break
                    }
                }
        }
    }

    private func volumeIcon(_ e: YTMusic) -> String {
        if e.muted || e.volume == 0 { return "speaker.slash.fill" }
        if e.volume < 34 { return "speaker.wave.1.fill" }
        if e.volume < 67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}
