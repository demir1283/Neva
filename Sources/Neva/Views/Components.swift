import SwiftUI
import AppKit
import Observation

// MARK: - Buttons

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// "▶︎ Çal" / "Karıştır" style capsule buttons used on detail headers.
struct CapsuleButton: View {
    let title: String
    let systemImage: String
    var prominent = false
    let action: () -> Void
    @ViewState var hover = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : Color.brand)
                .padding(.horizontal, 18)
                .frame(height: 30)
                .background(
                    Capsule().fill(prominent ? Color.brand.opacity(hover ? 0.88 : 1) : Color.primary.opacity(hover ? 0.12 : 0.07))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { if hover != $0 { hover = $0 } }
    }
}

/// Round accent play button (used on artwork and artist headers).
struct PlayCircle: View {
    var size: CGFloat = 36
    var playing = false
    let action: () -> Void
    @ViewState var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: playing ? 0 : size * 0.03)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.brand))
                .scaleEffect(hover ? 1.06 : 1)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
        }
        .buttonStyle(PressScaleStyle())
        .onHover { if hover != $0 { hover = $0 } }
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityLabel(playing ? M.t("Duraklat", "Pause") : M.t("Çal", "Play"))
    }
}

struct ToolbarIconButton: View {
    let system: String
    var size: CGFloat = 15
    var active = false
    /// Gives the glyph a short bounce on every tap.
    var bounce = false
    var help: String = ""
    let action: () -> Void
    @ViewState var hover = false
    @ViewState var taps = 0

    var body: some View {
        Button {
            if bounce { taps += 1 }
            action()
        } label: {
            Image(systemName: system)
                .font(.system(size: size, weight: .medium))
                .symbolEffect(.bounce, value: taps)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(active ? Color.brand : (hover ? Color.primary : Color.secondary))
                .frame(width: size + 14, height: size + 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { if hover != $0 { hover = $0 } }
        .help(help)
        .accessibilityLabel(help.isEmpty ? system : help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Text

/// Text that underlines on hover when it navigates somewhere.
struct HoverLink: View {
    let text: String
    var font: Font = .system(size: 13)
    var color: Color = .secondary
    var action: (() -> Void)?
    @ViewState var hover = false

    init(_ text: String, font: Font = .system(size: 13), color: Color = .secondary, action: (() -> Void)? = nil) {
        self.text = text
        self.font = font
        self.color = color
        self.action = action
    }

    var body: some View {
        if let action {
            Button(action: action) {
                Text(text)
                    .underline(hover)
                    .font(font)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in
                guard hover != h else { return }
                hover = h
                if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        } else {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }
}

struct ArtistByline: View {
    let artists: [ArtistRef]
    let fallback: String
    var font: Font = .system(size: 13)
    var color: Color = .secondary
    /// Cards pass whether the pointer is over them: the names are links only then, so a page
    /// of cards doesn't watch the pointer for each name. (Always links with VoiceOver.)
    var links = true
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        if artists.isEmpty || !(links || voiceOver) {
            Text(artists.isEmpty ? fallback : artists.map(\.name).joined(separator: ", "))
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .transition(.identity)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.offset) { i, a in
                    HoverLink(a.name, font: font, color: color) { app.openArtist(a.id) }
                    if i < artists.count - 1 {
                        Text(", ").font(font).foregroundStyle(color)
                    }
                }
            }
            .lineLimit(1)
            .transition(.identity)
        }
    }
}

/// A credit line ("Miss Monique & Paradoks") with each artist's name a link to their page
/// and the words between them plain.
struct CreditLine: View {
    let text: String
    let artists: [ArtistRef]
    var font: Font = .system(size: 13)
    var color: Color = .secondary
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(ArtistCredit.segments(text, artists).enumerated()), id: \.offset) { _, part in
                if let a = part.artist {
                    HoverLink(part.text, font: font, color: color) { app.openArtist(a.id) }
                } else {
                    Text(part.text).font(font).foregroundStyle(color)
                }
            }
        }
        .lineLimit(1)
    }
}

enum ArtistCredit {
    /// `text` cut into the artists' names (links) and what lies between them (plain).
    /// YouTube sometimes links a whole "A & B" to A alone: a name made of other known names
    /// joined by "&", ",", "x", "ve", "and", "feat." is set aside, so A and B link apart.
    static func segments(_ text: String, _ artists: [ArtistRef]) -> [(text: String, artist: ArtistRef?)] {
        let joiners = [" & ", ", ", " x ", " X ", " ve ", " and ", " feat. ", " ft. "]
        var known: [ArtistRef] = []
        for a in artists where !a.name.isEmpty && !known.contains(where: { $0.name == a.name }) { known.append(a) }
        let names = known.filter { a in
            let joined = joiners.contains { a.name.contains($0) }
            let others = known.filter { $0.name != a.name && a.name.contains($0.name) }
            return !(joined && !others.isEmpty)
        }.sorted { $0.name.count > $1.name.count }

        var out: [(text: String, artist: ArtistRef?)] = []
        var plain = ""
        var i = text.startIndex
        while i < text.endIndex {
            if let a = names.first(where: { text[i...].hasPrefix($0.name) }) {
                if !plain.isEmpty { out.append((plain, nil)); plain = "" }
                out.append((a.name, a))
                i = text.index(i, offsetBy: a.name.count)
            } else {
                plain.append(text[i])
                i = text.index(after: i)
            }
        }
        if !plain.isEmpty { out.append((plain, nil)) }
        return out
    }
}

struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .frame(width: 13, height: 13)
            .background(RoundedRectangle(cornerRadius: 2.5).fill(Color.secondary))
    }
}

/// Animated "now playing" bars. The bars are Core Animation layers animated by the
/// render server, so SwiftUI (and the window's layout) is not touched once per frame.
struct EqualizerIcon: View {
    var animating = true
    /// nil = the current accent colour.
    var color: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activity = AppActivity.shared
        let moving = animating && activity.isActive && activity.isVisible && !reduceMotion
        EqualizerBars(color: NSColor(color ?? Color.brand), moving: moving)
            .frame(width: 15, height: 13)
            .allowsHitTesting(false)
    }
}

private struct EqualizerBars: NSViewRepresentable {
    let color: NSColor
    let moving: Bool

    func makeNSView(context: Context) -> EqualizerBarsView { EqualizerBarsView() }
    func updateNSView(_ v: EqualizerBarsView, context: Context) { v.update(color: color, moving: moving) }
    static func dismantleNSView(_ v: EqualizerBarsView, coordinator: ()) { v.tearDown() }
}

final class EqualizerBarsView: NSView {
    private var bars: [CALayer] = []
    private var barColor: NSColor?
    private var appliedColor: CGColor?
    private var requestedMoving = false
    private(set) var isEffectivelyVisible = false
    private(set) var isMoving = false
    private(set) var observedClipCount = 0
    private var hasObservers = false
    private static let rest: CGFloat = 4.0 / 13.0
    private static let durations: [Double] = [0.42, 0.57, 0.36, 0.5]
    private static let lows: [CGFloat] = [0.25, 0.35, 0.2, 0.3]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for _ in 0..<4 {
            let l = CALayer()
            l.cornerRadius = 1
            l.anchorPoint = CGPoint(x: 0.5, y: 0)
            l.transform = CATransform3DMakeScale(1, Self.rest, 1)
            layer?.addSublayer(l)
            bars.append(l)
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w: CGFloat = 2.5, gap: CGFloat = 1.5
        var x = (bounds.width - (4 * w + 3 * gap)) / 2 + w / 2
        for l in bars {
            l.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            l.position = CGPoint(x: x, y: 0)
            x += w + gap
        }
        CATransaction.commit()
        refreshVisibility()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            detachObservers()
            isEffectivelyVisible = false
            syncMotion()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachObservers()
        applyColor()
        refreshVisibility()
    }

    override func viewDidHide() {
        super.viewDidHide()
        refreshVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshVisibility()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    func update(color: NSColor, moving: Bool) {
        barColor = color
        applyColor()
        requestedMoving = moving
        refreshVisibility()
    }

    func tearDown() {
        detachObservers()
        requestedMoving = false
        isEffectivelyVisible = false
        syncMotion()
    }

    func refreshVisibility() {
        let visible = computeVisibility()
        guard visible != isEffectivelyVisible else {
            syncMotion()
            return
        }
        isEffectivelyVisible = visible
        syncMotion()
    }

    private func computeVisibility() -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, !bounds.isEmpty else { return false }
        let rect = visibleRect.intersection(bounds)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        if let content = window.contentView {
            let inContent = convert(rect, to: content)
            let clipped = inContent.intersection(content.bounds)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return false }
        }
        return true
    }

    private func applyColor() {
        guard let barColor else { return }
        var cg = barColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { cg = barColor.cgColor }
        guard appliedColor != cg else { return }
        appliedColor = cg
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in bars { l.backgroundColor = cg }
        CATransaction.commit()
    }

    private func syncMotion() {
        let shouldMove = requestedMoving && isEffectivelyVisible
        guard shouldMove != isMoving else { return }
        isMoving = shouldMove
        for (i, l) in bars.enumerated() {
            l.removeAnimation(forKey: "eq")
            guard shouldMove else { continue }
            let a = CABasicAnimation(keyPath: "transform.scale.y")
            a.fromValue = Self.lows[i]
            a.toValue = 1.0
            a.duration = Self.durations[i]
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.timeOffset = Double(i) * 0.13
            l.add(a, forKey: "eq")
        }
    }

    private func attachObservers() {
        detachObservers()
        guard let window else { return }
        let center = NotificationCenter.default
        hasObservers = true
        center.addObserver(self, selector: #selector(visibilityMayHaveChanged(_:)),
                           name: NSWindow.didResizeNotification, object: window)
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                clip.postsFrameChangedNotifications = true
                observedClipCount += 1
                center.addObserver(self, selector: #selector(visibilityMayHaveChanged(_:)),
                                   name: NSView.boundsDidChangeNotification, object: clip)
                center.addObserver(self, selector: #selector(visibilityMayHaveChanged(_:)),
                                   name: NSView.frameDidChangeNotification, object: clip)
            }
            ancestor = view.superview
        }
    }

    private func detachObservers() {
        guard hasObservers else { return }
        NotificationCenter.default.removeObserver(self)
        observedClipCount = 0
        hasObservers = false
    }

    @objc private func visibilityMayHaveChanged(_ notification: Notification) {
        refreshVisibility()
    }
}

// MARK: - Artwork

struct Artwork: View {
    let url: String?
    var cornerRadius: CGFloat = 6
    var circle = false
    var placeholder: String = "music.note"
    /// The longer side it is shown at, where it is known (RemoteImage.known).
    var side: CGFloat? = nil

    // One clip, by a plain shape: the system rounds the picture's own corners then, without
    // drawing it aside first (as it must for a shape it can't see through).
    var body: some View {
        let picture = RemoteImage(url: url, placeholderIcon: placeholder, known: side, clips: false)
        if circle {
            picture
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5).allowsHitTesting(false) }
        } else {
            picture
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    // Square ones sit in a card that has its own edge.
                    if cornerRadius > 0 {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// A thin line that fills from left to right, moved by Core Animation: told where it stands
/// at a moment and how fast it fills, the system's compositor moves it (the app does no work
/// per frame, in front or behind other windows). It is set up again only when where it
/// stands or how fast it fills changes (a seek, a pause, a new song).
struct FlowLine: NSViewRepresentable {
    /// The filled part (0…1) at `at`.
    let fraction: Double
    let at: Date
    /// The filled part gained per second (0: still).
    let rate: Double
    let track: NSColor
    let fill: NSColor
    var rounded = true

    func makeNSView(context: Context) -> FlowLineView { FlowLineView() }

    func updateNSView(_ view: FlowLineView, context: Context) {
        view.configure(FlowLineView.Motion(fraction: fraction, at: at, rate: rate),
                       track: track, fill: fill, rounded: rounded)
    }
}

final class FlowLineView: NSView {
    struct Motion: Equatable {
        var fraction: Double
        var at: Date
        var rate: Double
    }

    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private var lastBounds = CGRect.null
    private var motion = Motion(fraction: 0, at: .distantPast, rate: 0)
    private var trackColor = NSColor.clear
    private var fillColor = NSColor.clear
    private var rounded = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fillLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        let still: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(),
                                         "cornerRadius": NSNull()]
        trackLayer.actions = still
        fillLayer.actions = still
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(fillLayer)
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks and drags go to the SwiftUI view around it (the player bar's seek).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ m: Motion, track: NSColor, fill: NSColor, rounded: Bool) {
        if track != trackColor || fill != fillColor {
            trackColor = track
            fillColor = fill
            applyColors()
        }
        let motionChanged = m != motion
        let roundingChanged = rounded != self.rounded
        guard motionChanged || roundingChanged else { return }
        motion = m
        self.rounded = rounded
        updateLine(motionChanged: motionChanged, roundingChanged: roundingChanged)
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        updateLine()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackLayer.backgroundColor = trackColor.cgColor
            fillLayer.backgroundColor = fillColor.cgColor
        }
    }

    /// Hover changes the thickness without changing the horizontal animation.
    /// A new playback anchor or width needs a fresh target and remaining duration.
    private func updateLine(motionChanged: Bool = false, roundingChanged: Bool = false) {
        let b = bounds
        let restart = motionChanged || b.width != lastBounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if b != lastBounds || roundingChanged {
            lastBounds = b
            let radius = rounded ? b.height / 2 : 0
            trackLayer.frame = b
            trackLayer.cornerRadius = radius
            fillLayer.cornerRadius = radius
            fillLayer.position = CGPoint(x: b.minX, y: b.midY)
            if !restart { fillLayer.bounds.size.height = b.height }
        }
        guard restart else { return }
        fillLayer.removeAnimation(forKey: "flow")
        let now = min(max(motion.fraction + Date().timeIntervalSince(motion.at) * motion.rate, 0), 1)
        fillLayer.bounds = CGRect(x: 0, y: 0, width: b.width * now, height: b.height)
        if motion.rate > 0, now < 1, b.width > 0 {
            let a = CABasicAnimation(keyPath: "bounds.size.width")
            a.fromValue = b.width * now
            a.toValue = b.width
            a.duration = (1 - now) / motion.rate
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            fillLayer.bounds.size.width = b.width
            fillLayer.add(a, forKey: "flow")
        }
    }
}

// MARK: - States

/// Loading previews: see PageSkeleton (Skeletons.swift).

struct ErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(M.t("İçerik yüklenemedi", "Couldn't load the content"))
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(M.t("Yeniden Dene", "Try Again"), action: retry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding(32)
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    var message: String = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            if !message.isEmpty {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .padding(24)
    }
}

/// Section title in the Apple Music style ("Başlık  ›").
struct SectionTitle: View {
    let title: String
    var subtitle: String?
    var action: (() -> Void)?
    @ViewState var hover = false
    @Environment(\.density) private var d

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle.uppercased(with: M.language.locale))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: d.sectionTitle, weight: .bold))
                    .lineLimit(1)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(hover ? Color.primary : Color.secondary)
                }
            }
            .contentShape(Rectangle())
            .onHover { if hover != $0 { hover = $0 } }
            .onTapGesture { action?() }
        }
    }
}

struct FilterChips: View {
    let chips: [FilterChip]
    let selected: FilterChip?
    let onSelect: (FilterChip?) -> Void
    @Environment(\.density) private var d

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(M.t("Tümü", "All"), isOn: selected == nil) { onSelect(nil) }
                ForEach(chips) { c in
                    chip(c.title, isOn: selected?.id == c.id) {
                        onSelect(selected?.id == c.id ? nil : c)
                    }
                }
            }
            .padding(.horizontal, d.pad)
        }
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        ChipButton(title: title, isOn: isOn, action: action)
    }
}

/// One filter chip, as at the top of the home and search pages.
struct ChipButton: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(isOn ? Color.brand : Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
    }
}

// MARK: - Context menu

struct ItemMenu: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @Environment(\.playlistEdit) private var playlistEdit

    var body: some View {
        Button(M.t("Çal", "Play")) { app.play(item) }
        if item.playlistId != nil {
            Button(M.t("Karışık Çal", "Shuffle Play")) { app.shuffle(item) }
        }
        if item.isTrack {
            Button(M.t("Şarkı Radyosunu Başlat", "Start Song Radio")) { app.startRadio(item) }
        }
        if app.canQueue(item) || app.engine.hasUpcoming {
            Divider()
            if app.canQueue(item) {
                Button(M.t("Sıradaki Olarak Çal", "Play Next")) { app.enqueue(item, next: true) }
                Button(M.t("Sıraya Ekle", "Add to Queue")) { app.enqueue(item, next: false) }
            }
            if app.engine.hasUpcoming {
                Button(M.t("Sırayı Boşalt", "Clear Queue")) { app.clearQueue() }
            }
        }
        if item.isTrack, let v = item.videoId, app.engine.loggedIn {
            Divider()
            Button(M.t("Çalma Listesine Ekle…", "Add to Playlist…")) { app.addToPlaylist(item) }
            if let edit = playlistEdit {
                Button(edit.removeLabel) { edit.remove(item) }
                if edit.canMove, item.setVideoId != nil {
                    Button(M.t("Yukarı Taşı", "Move Up")) { edit.move(item, -1) }
                    Button(M.t("Aşağı Taşı", "Move Down")) { edit.move(item, 1) }
                }
            }
            Button(M.t("Beğen", "Like")) { app.engine.rate(videoId: v, status: .like) }
            if app.engine.isDisliked(v) {
                Button(M.t("Beğenmemeyi Geri Al", "Undo Dislike")) {
                    app.unhide(key: v)
                }
            } else {
                Button(M.t("Beğenmedim (bana önerme)", "Dislike (don't recommend)")) {
                    app.engine.rate(videoId: v, status: .dislike) { app.hide(item) }
                }
            }
        } else if !item.isTrack, item.kind != .category {
            Divider()
            let kept = app.engine.inLibrary(item)
            if app.engine.canKeepInLibrary(item) {
                let account = app.engine.accountTask
                if kept {
                    Button(item.isArtist ? M.t("Abonelikten Çık", "Unsubscribe") : M.t("Kitaplıktan Kaldır", "Remove from Library")) {
                        account.start { _ in _ = await app.engine.setInLibrary(item, false) }
                    }
                } else {
                    Button(item.isArtist ? M.t("Abone Ol", "Subscribe") : M.t("Kitaplığa Ekle", "Add to Library")) {
                        account.start { _ in _ = await app.engine.setInLibrary(item, true) }
                    }
                }
            }
            if app.engine.hiddenContent.isHidden(item.recommendationKey) {
                Button(M.t("Geri Al", "Bring Back")) { app.unhide(item) }
            } else if !kept {
                Button(M.t("Bana önerme", "Don't recommend")) { app.hide(item) }
            }
        }
        // Put under the artist's name by someone else? (ReleaseCheck)
        if item.kind == .album || item.isTrack, ReleaseCheck.shared.artistId(for: item) != nil {
            let check = ReleaseCheck.shared
            let epoch = app.engine.accountEpoch
            Divider()
            if check.isFake(item) {
                Button(M.t("Sahte İşaretini Kaldır", "Not Fake After All")) {
                    Task {
                        guard epoch == app.engine.accountEpoch else { return }
                        await check.unmark(item)
                    }
                }
            } else {
                Button(M.t("Sahte / Bu Sanatçıya Ait Değil", "Fake / Not This Artist's")) {
                    Task {
                        guard epoch == app.engine.accountEpoch else { return }
                        let marked = await check.markFake(item)
                        guard epoch == app.engine.accountEpoch, !Task.isCancelled else { return }
                        if marked {
                            app.hide(item)
                        } else {
                            app.showNotice(M.t("Yayın işaretlenemedi.", "Couldn’t mark release."), icon: "exclamationmark.circle")
                        }
                    }
                }
            }
        }
        if !item.artists.isEmpty {
            Divider()
            ForEach(item.artists, id: \.id) { a in
                Button(M.t("Sanatçıya Git: \(a.name)", "Go to Artist: \(a.name)")) { app.openArtist(a.id) }
            }
        }
        if let album = item.album {
            Button(M.t("Albüme Git", "Go to Album")) { app.openAlbum(album.id) }
        }
        Divider()
        Button(M.t("Bağlantıyı Kopyala", "Copy Link")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(shareLink, forType: .string)
        }
    }

    private var shareLink: String {
        if let v = item.videoId { return Sharing.songLink(v) }
        if let p = item.playlistId { return "https://music.youtube.com/playlist?list=\(p)" }
        if let id = item.browseId {
            return item.isArtist ? "https://music.youtube.com/channel/\(id)" : "https://music.youtube.com/browse/\(id)"
        }
        return "https://music.youtube.com"
    }
}

/// Offset reporting for "show compact header after scrolling" effects.
struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Page chrome

extension View {
    /// Floating player bar under the page (scroll content passes beneath it) and a
    /// legible scroll edge under the Liquid Glass toolbar.
    func pageChrome() -> some View {
        modifier(PageChrome())
    }
}

private struct PageChrome: ViewModifier {
    @Environment(\.density) private var d
    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PlayerBar()
                    // Notes such as "Sıraya eklendi" float just above the bar (no layout change).
                    .overlay(alignment: .top) {
                        NoticeToast().alignmentGuide(.top) { $0[.bottom] + 10 }
                    }
                    .padding(.horizontal, d.v(10, 16))
                    .padding(.top, d.v(4, 6))
                    .padding(.bottom, d.v(8, 12))
            }
            .modifier(ToolbarEdge())
    }
}

/// The app's short note (AppModel.notice) in a small capsule.
private struct NoticeToast: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            if let n = app.notice {
                HStack(spacing: 8) {
                    Image(systemName: n.icon).foregroundStyle(Color.brand)
                    Text(n.text).lineLimit(1)
                }
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
                .id(n.id)
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Fades a view in when it appears. Only opacity changes, so layout never animates.
private struct FadeIn: ViewModifier {
    @ViewState var shown = false
    @Environment(\.rowNearness) private var rowNearness
    private var coversLoad: Bool { rowNearness?.near ?? true }
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                // A row coming in while the page scrolls is simply there: fading, the whole
                // row would be drawn aside on every frame of it. One built ahead, far from
                // the window, has nobody to fade in for.
                if ScrollActivity.isScrolling || !coversLoad { shown = true; return }
                withAnimation(.easeOut(duration: 0.35)) { shown = true }
            }
    }
}

extension View {
    func fadeIn() -> some View { modifier(FadeIn()) }
}

/// The toolbar has no band of its own: the page is a rounded card below it.
private struct ToolbarEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

// MARK: - Marquee

/// One cancellable glide per label, shared by automatic and pointer starts.
@MainActor @Observable
final class MarqueeMotion {
    struct Request: Equatable {
        let id: String
        let distance: CGFloat

        init?(id: String, overflow: CGFloat, visible: Bool, reduceMotion: Bool) {
            guard visible, !reduceMotion, overflow.isFinite, overflow > 2 else { return nil }
            self.id = id
            distance = overflow
        }

        var duration: Double { max(1.2, Double(distance) / 32) }
    }

    private(set) var offset: CGFloat = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var running: Request?

    func stop() {
        task?.cancel()
        task = nil
        running = nil
        if offset != 0 {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { offset = 0 }
        }
    }

    func start(_ request: Request?, hover: Bool = false) {
        if hover, let running, running == request { return }
        stop()
        guard let request else { return }
        running = hover ? request : nil
        task = Task { [weak self] in
            do {
                if !hover { try await Task.sleep(for: .milliseconds(900)) }
                try Task.checkCancellation()
                self?.running = request
                withAnimation(.linear(duration: request.duration)) { self?.offset = request.distance }
                try await Task.sleep(for: .seconds(request.duration + 1.3))
                try Task.checkCancellation()
                withAnimation(.easeInOut(duration: 0.7)) { self?.offset = 0 }
                try await Task.sleep(for: .milliseconds(800))
                try Task.checkCancellation()
                self?.running = nil
                self?.task = nil
            } catch {
                // stop() already reset this run. A newer task may own the label now.
                return
            }
        }
    }
}

/// One line that doesn't fit: shortly after it appears (and again on hover) it glides to
/// show its end, pauses, glides back and then rests at the start, with the overflow
/// softly faded out at the edge.
struct Marquee<Content: View>: View {
    /// A new value restarts the glide (e.g. the track id).
    let id: String
    @ViewBuilder let content: () -> Content

    @ViewState var contentWidth: CGFloat = 0
    @ViewState var boxWidth: CGFloat = 0
    @ViewState private var motion = MarqueeMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var overflow: CGFloat { max(0, contentWidth - boxWidth) }

    var body: some View {
        let over = overflow > 2
        let request = MarqueeMotion.Request(id: id, overflow: overflow,
                                             visible: AppActivity.shared.isVisible, reduceMotion: reduceMotion)
        let offset = motion.offset
        // The box is exactly as wide as the space offered: a hidden 1-point-wide copy of
        // the line gives it the line's height without letting a long line widen it (a
        // long title used to stretch the box, so it never looked too long to scroll).
        content()
            .fixedSize()
            .hidden()
            .frame(width: 1, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    content()
                        .fixedSize()
                        .background(GeometryReader { g in
                            Color.clear
                                .onAppear { if contentWidth != g.size.width { contentWidth = g.size.width } }
                                .onChange(of: g.size.width) { _, w in if contentWidth != w { contentWidth = w } }
                        })
                        .offset(x: -offset)
                        .frame(width: box.size.width, height: box.size.height, alignment: .leading)
                        .clipped()
                        .mask {
                            if over {
                                // Fade the cut edge(s) instead of a hard clip.
                                LinearGradient(stops: [
                                    .init(color: offset > 1 ? .clear : .black, location: 0),
                                    .init(color: .black, location: 0.04),
                                    .init(color: .black, location: 0.9),
                                    .init(color: offset < overflow - 1 ? .clear : .black, location: 1),
                                ], startPoint: .leading, endPoint: .trailing)
                            } else {
                                Rectangle()
                            }
                        }
                        .onAppear { if boxWidth != box.size.width { boxWidth = box.size.width } }
                        .onChange(of: box.size.width) { _, w in if boxWidth != w { boxWidth = w } }
                }
            }
            .onHover { inside in
                if inside, let request { motion.start(request, hover: true) }
            }
            .onChange(of: request, initial: true) { _, next in motion.start(next) }
            .onDisappear { motion.stop() }
    }
}
