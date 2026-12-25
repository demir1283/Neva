import SwiftUI
import AppKit
import CoreImage
import Vision

// Rows only the home page has (see PersonalHome for what fills them).

// MARK: - Colours

/// Stable colours for station cards and mix bands (the same name always gets the same one).
enum HomePalette {
    static let colors: [Color] = [
        Color(red: 0.98, green: 0.42, blue: 0.38), Color(red: 0.53, green: 0.89, blue: 0.82),
        Color(red: 0.49, green: 0.69, blue: 0.97), Color(red: 0.98, green: 0.93, blue: 0.38),
        Color(red: 0.72, green: 0.68, blue: 0.98), Color(red: 0.97, green: 0.58, blue: 0.77),
        Color(red: 0.58, green: 0.87, blue: 0.47), Color(red: 0.99, green: 0.70, blue: 0.40),
    ]

    static func color(for key: String) -> Color {
        let hash = key.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
        return colors[Int(hash % UInt32(colors.count))]
    }
}

/// The coloured name band on mix covers ("Techno Mix", "ARTBAT Mix").
struct MixBand: View {
    let title: String
    let width: CGFloat

    var body: some View {
        let color = HomePalette.color(for: title)
        HStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.25)).frame(width: 4)
            Text(title)
                .font(.system(size: max(11, width * 0.085), weight: .bold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .padding(.horizontal, 7)
            Spacer(minLength: 0)
        }
        .frame(height: max(20, width * 0.15))
        .background(color)
        .padding(.bottom, width * 0.12)
        .allowsHitTesting(false)
    }
}

// MARK: - Greeting + tiles

/// "İyi akşamlar" and eight compact tiles in two rows, like the top of Spotify's home.
struct ShortcutGrid: View {
    let section: Shelf
    @Environment(\.density) private var d

    var body: some View {
        VStack(alignment: .leading, spacing: d.v(10, 14)) {
            // The greeting, then every ten minutes a line from the world of music: the old
            // line drifts up and fades as the new one rises in (Greeting).
            ZStack(alignment: .leading) {
                Text(Greeting.shared.text)
                    .font(.system(size: d.v(22, 26), weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .id(Greeting.shared.text)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)),
                                            removal: .opacity.combined(with: .offset(y: -10))))
            }
            .padding(.horizontal, d.pad)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: d.v(8, 10)), count: 4),
                      spacing: d.v(8, 10)) {
                ForEach(section.items) { item in
                    ShortcutTile(item: item)
                }
            }
            .padding(.horizontal, d.pad)
        }
    }
}

struct ShortcutTile: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d
    @ViewState var hover = false

    private var isCurrent: Bool {
        guard let v = item.videoId else { return false }
        return app.engine.track?.videoId == v
    }

    var body: some View {
        let side = d.v(48, 56)
        let playing = isCurrent && app.engine.isPlaying
        HStack(spacing: 10) {
            Artwork(url: item.thumbnail, cornerRadius: 0,
                    placeholder: item.isArtist ? "person.fill" : "music.note", side: side)
                .frame(width: side, height: side)
            Text(item.title)
                .font(.system(size: d.v(12.5, 13.5), weight: .semibold))
                .foregroundStyle(isCurrent ? Color.brand : Color.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hover || playing {
                PlayCircle(size: d.v(28, 32), playing: playing) {
                    if isCurrent { app.engine.togglePlay() } else { app.play(item) }
                }
                .padding(.trailing, 8)
                .transition(.opacity)
            }
        }
        .frame(height: side)
        .background(Color.primary.opacity(hover ? 0.12 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .scrollAwareHover($hover, animation: .easeOut(duration: 0.12))
        .onTapGesture { app.open(item) }
        .contextMenu { ItemMenu(item: item) }
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - "Senin için seçildi" + stations

/// Left: one pick at a time, as a showcase (the next one comes every few seconds). Right:
/// artist radios, as tall as the showcase.
/// Items of kind "artistradio" are the stations; the rest are the picks.
struct PicksRow: View {
    let section: Shelf
    @Environment(\.density) private var d

    var body: some View {
        let picks = section.items.filter { $0.kind != .artistRadio }
        let stations = section.items.filter { $0.kind == .artistRadio }
        HStack(alignment: .top, spacing: d.v(22, 32)) {
            if !picks.isEmpty || section.pending == true {
                VStack(alignment: .leading, spacing: d.v(8, 10)) {
                    SectionTitle(title: M.t("Senin için seçildi", "Picked for you"), subtitle: nil)
                    ZStack(alignment: .topLeading) {
                        if picks.isEmpty {
                            // Its place, still, until the whole set is chosen.
                            RoundedRectangle(cornerRadius: ShowcaseSlide.radius, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: PickDeckSize.card(d.card).width, height: PickDeckSize.card(d.card).height)
                                .accessibilityHidden(true)
                                .transition(.opacity)
                        } else {
                            PickShowcase(picks: picks).transition(.opacity)
                        }
                    }
                }
                .frame(width: PickDeckSize.card(d.card).width, alignment: .leading)
            }
            if !stations.isEmpty {
                VStack(alignment: .leading, spacing: d.v(8, 10)) {
                    SectionTitle(title: section.title, subtitle: section.strapline)
                    // Other stations fade over by themselves; the showcase stays (HomeView).
                    StationsCarousel(stations: stations)
                        .fadeSwap(stations.map { "\($0.id) \($0.title) \($0.thumbnail ?? "")" }.joined(separator: "|"), id: "stations")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, d.pad)
    }
}

/// The sizes of the "Senin için seçildi" showcase and the stations beside it: both grow
/// together slightly so their card heights match exactly, while the showcase stays wide.
enum PickDeckSize {
    /// How much larger than the home page's other cards.
    static let scale: CGFloat = 1.48
    /// The showcase's width to its height.
    static let ratio: CGFloat = 1.78

    /// A station card's width (it is `StationCard.aspect` times as tall).
    static func stationSide(_ card: CGFloat) -> CGFloat { (card * scale).rounded() }

    /// The showcase: exactly as tall as a station card.
    static func card(_ card: CGFloat) -> CGSize {
        let height = (stationSide(card) * StationCard.aspect).rounded()
        return CGSize(width: (height * ratio).rounded(), height: height)
    }

    /// The room under the station cards for their names.
    static func strip(_ d: Density) -> CGFloat { d.v(44, 50) }
}

/// "Senin için seçildi": one wide card at a time, like a cinema's showcase. The artist's
/// picture comes into focus and drifts slowly closer while it is shown; the next pick fades
/// in over it. Thin marks inside the card's bottom, one per pick, tell where it stands: the
/// current one is wider and fills until the next comes; each can be clicked. While the
/// pointer is over the card, or the app is in the background, it stays, and its mark starts
/// over afterwards. Arrows at the sides (on hover) or a sideways two-finger swipe move on or
/// back. A line under the card, level with the stations' own, says why the pick is there.
private struct PickShowcase: View {
    let picks: [MediaItem]
    /// What it goes through: `picks`, in an order that leaves the card on screen alone when
    /// others come (HomePicks.turned).
    @ViewState var deck: [MediaItem] = []
    private var items: [MediaItem] { deck.isEmpty ? picks : deck }
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var inViewport = false
    @ViewState var index = 0
    @ViewState var hover = false
    /// When the current pick's time began to run (nil: it isn't running), for its mark.
    @ViewState var lineFrom: Date? = nil
    /// The picture of each pick, by the pick's key: its artist's wide one, or without one its
    /// own (ownPicture). Kept from one showcase to the next.
    @ViewState var photos: [String: String] = PickShowcase.known
    private static var known: [String: String] = [:]
    /// Picks whose artist's picture didn't come in time: with their own, this time round.
    @ViewState var late: Set<String> = []

    static let interval: Double = 7
    private static let step = Animation.smooth(duration: 0.9)

    var body: some View {
        let activity = AppActivity.shared
        let running = items.count > 1 && !hover && activity.isActive && activity.isVisible && inViewport && !reduceMotion
        let current = items.isEmpty ? 0 : index % items.count
        let size = PickDeckSize.card(d.card)
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if items.indices.contains(current) {
                    let item = items[current]
                    ShowcaseSlide(item: item, photo: picture(of: item),
                                  width: size.width, height: size.height, showsPlay: hover)
                        .id(item.id)
                        .transition(.opacity)
                        .onTapGesture { app.open(item) }
                        .contextMenu { ItemMenu(item: item) }
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottom) {
                if items.count > 1 {
                    ShowcaseMarks(count: items.count, current: current, width: size.width - ShowcaseSlide.inset * 2,
                                  from: running ? lineFrom : nil, still: reduceMotion) { goTo($0) }
                        .padding(.bottom, 6)
                }
            }
            .overlay {
                if hover && items.count > 1 {
                    HStack {
                        ShowcaseArrow(system: "chevron.left") { go(-1) }
                        Spacer()
                        ShowcaseArrow(system: "chevron.right") { go(1) }
                    }
                    .padding(.horizontal, 1)
                    .transition(.opacity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: ShowcaseSlide.radius, style: .continuous))
            .cardShadow(cornerRadius: ShowcaseSlide.radius, opacity: 0.3, radius: 12, y: 4)

            // Level with the station cards' lines (same font and spacing).
            if items.indices.contains(current) {
                HStack(spacing: 12) {
                    Text(Self.reason(items[current]))
                        .lineLimit(1)
                        .id(current)
                        .transition(.opacity)
                    Spacer(minLength: 0)
                    if items.count > 1 {
                        Text("\(current + 1) / \(items.count)")
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .frame(width: size.width, alignment: .leading)
        .scrollAwareHover($hover)
        .onHorizontalSwipe { delta in go(delta) }
        .coverVisibility($inViewport)
        .onAppear { if deck.isEmpty { deck = picks } }
        .onChange(of: picks.map(\.recommendationKey)) { _, _ in
            let turned = HomePicks.turned(items, at: index, to: picks, without: app.hiddenKeys)
            index = min(index % max(items.count, 1), max(turned.count - 1, 0))
            deck = turned
        }
        // The current mark fills while the pick is shown; then the next one comes.
        .task(id: "\(running)|\(current)|\(items.count)") {
            guard running else {
                if lineFrom != nil { lineFrom = nil }
                return
            }
            lineFrom = Date()
            try? await Task.sleep(nanoseconds: UInt64(Self.interval * 1_000_000_000))
            guard !Task.isCancelled, inViewport, !hover, activity.isActive, activity.isVisible,
                  !reduceMotion else { return }
            show((current + 1) % items.count)
        }
        .task(id: PhotoTurn(visible: inViewport, item: items.indices.contains(current) ? items[current].id : nil, count: items.count)) {
            guard inViewport else { return }
            await findPhotos(from: current)
        }
    }

    /// What findPhotos starts anew for.
    private struct PhotoTurn: Equatable {
        let visible: Bool
        let item: String?
        let count: Int
    }

    private func picture(of item: MediaItem) -> String? {
        photos[item.recommendationKey].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A pick's own picture, for a card without its artist's: a video's largest frame, or
    /// the cover, large ("": none).
    private static func ownPicture(of item: MediaItem) async -> String {
        if let v = item.videoId, item.kind == .video || item.wide {
            let frame = "https://i.ytimg.com/vi/\(v)/maxresdefault.jpg"
            if await ImageLoader.shared.load(frame, maxPixel: DriftView.pixels) != nil { return frame }
        }
        return (item.thumbnail ?? "").replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w1200-h1200", options: .regularExpression)
    }

    /// The wide pictures of the pick shown and the next two, from their artists' pages. Asked
    /// for here, as they come up, so the home page itself doesn't wait for twenty pages.
    private func findPhotos(from current: Int) async {
        for step in 0..<min(3, items.count) {
            let item = items[(current + step) % items.count], key = item.recommendationKey
            // One that is being shown isn't swapped for another.
            if photos[key] != nil, step == 0 || !late.contains(key) { continue }
            let engine = app.engine
            let looking = Task { @MainActor in
                await RequestGate.Priority.$forced.withValue(.high) { await HomePicks.photo(of: item, engine) }
            }
            let found: HomePicks.Photo
            if step == 0 {
                found = await looking.value(within: 4) ?? .failed
            } else {
                found = await looking.value
            }
            guard !Task.isCancelled else { return }
            switch found {
            case .found(let url):
                // Ready before its turn, so it comes up at once.
                if step > 0 { _ = await ImageLoader.shared.load(url, maxPixel: DriftView.pixels) }
                guard !Task.isCancelled else { return }
                keep(url, key)
            case .none:
                EngineLog.write("Vitrin: \(item.title) — sanatçının geniş fotoğrafı yok, kendi görseliyle")
                let own = await Self.ownPicture(of: item)
                guard !Task.isCancelled else { return }
                keep(own, key)
            case .failed:
                // Asked again as its turn comes round.
                if step == 0 {
                    EngineLog.write("Vitrin: \(item.title) — sanatçı fotoğrafı yetişmedi, bu turda kendi görseliyle")
                    let own = await Self.ownPicture(of: item)
                    guard !Task.isCancelled else { return }
                    photos[key] = own
                    late.insert(key)
                }
            }
        }
    }

    private func keep(_ url: String, _ key: String) {
        photos[key] = url
        late.remove(key)
        if Self.known.count > 300 { Self.known.removeAll() }
        Self.known[key] = url
    }

    /// Why the pick is there: where HomePicks took it from.
    private static func reason(_ item: MediaItem) -> String {
        switch ShowcaseSlide.source(of: item) {
        case .video: return M.t("Takip ettiğin kanaldan", "From a channel you follow")
        case .list: return M.t("Şu an çok dinlenen listelerden", "From the lists played most now")
        case .release: return M.t("Yeni çıkanlardan senin için", "From the new releases, for you")
        }
    }

    private func go(_ delta: Int) {
        guard items.count > 1 else { return }
        let n = items.count
        show(((index % n) + delta + n) % n)
    }

    private func goTo(_ target: Int) {
        guard items.indices.contains(target), target != index % items.count else { return }
        show(target)
    }

    /// The new pick's mark starts empty (the body's task sets its time running).
    private func show(_ target: Int) {
        lineFrom = nil
        withAnimation(reduceMotion ? nil : Self.step) { index = target }
    }
}

/// Where the showcase stands, inside the card's bottom: one thin mark per pick, the passed
/// ones brighter, the current one wider and filling with its time (moved by the system's
/// compositor, see FlowLine). A click on a mark goes to its pick.
private struct ShowcaseMarks: View {
    let count: Int
    let current: Int
    let width: CGFloat
    /// When the current pick's time began to run (nil: it isn't running).
    let from: Date?
    /// Reduce Motion: the current mark is simply full.
    let still: Bool
    let go: (Int) -> Void

    private static let gap: CGFloat = 3
    /// How many times as wide as the others the current mark is.
    private static let grow: CGFloat = 4

    var body: some View {
        // The gaps belong to the marks, so there is no dead spot between two of them.
        let unit = max(2, (width - Self.gap * CGFloat(count - 1)) / (CGFloat(count - 1) + Self.grow))
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                ShowcaseMark(active: i == current, passed: i < current, from: from, still: still,
                             label: M.t("\(i + 1). öneri", "Pick \(i + 1)")) { go(i) }
                    .padding(.horizontal, Self.gap / 2)
                    .frame(width: unit * (i == current ? Self.grow : 1) + Self.gap)
            }
        }
        .animation(still ? nil : .smooth(duration: 0.45), value: current)
    }
}

private struct ShowcaseMark: View {
    let active: Bool
    let passed: Bool
    let from: Date?
    let still: Bool
    let label: String
    let action: () -> Void
    @ViewState var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if active {
                    FlowLine(fraction: still ? 1 : 0, at: from ?? .distantPast,
                             rate: from == nil ? 0 : 1 / PickShowcase.interval,
                             track: NSColor.white.withAlphaComponent(0.34), fill: .white)
                } else {
                    Capsule().fill(.white.opacity(hover ? 0.95 : (passed ? 0.72 : 0.34)))
                }
            }
            .frame(height: 2.5)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { h in if hover != h { withAnimation(.soft) { hover = h } } }
    }
}

/// A bare chevron at the showcase's side, in the room beside the text: soft white, brighter
/// on hover.
private struct ShowcaseArrow: View {
    let system: String
    let action: () -> Void
    @ViewState var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(hover ? 1 : 0.7))
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                .frame(width: 30, height: 64)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(system == "chevron.left" ? M.t("Önceki öneri", "Previous pick") : M.t("Sonraki öneri", "Next pick"))
        .onHover { h in if hover != h { withAnimation(.soft) { hover = h } } }
    }
}

/// One pick of the showcase. The artist's own picture stands at the right, coming into
/// focus and drifting slowly closer; toward the left it blurs more and more and melts into
/// its own tones, where the cover, the title and the artists are. Without the artist's
/// picture the pick's own takes its place; the layout is the same for every card.
private struct ShowcaseSlide: View {
    let item: MediaItem
    /// The picture (nil while it is looked for: the tones alone show).
    let photo: String?
    let width: CGFloat
    let height: CGFloat
    let showsPlay: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState var shown = false
    static let radius: CGFloat = 14
    /// The room at the card's sides, wide enough for the arrows beside the text.
    static let inset: CGFloat = 32

    /// The three sources of HomePicks.candidates.
    enum Source { case video, list, release }

    private static func kind(_ source: Source) -> String {
        switch source {
        case .video: return M.t("Yeni video", "New video")
        case .list: return M.t("Trend liste", "Trending")
        case .release: return M.t("Yeni çıkan", "New")
        }
    }

    static func source(of item: MediaItem) -> Source {
        if item.kind == .video || item.wide { return .video }
        return HomeContentRules.isOfficial(item) || item.kind == .playlist ? .list : .release
    }

    var body: some View {
        let source = Self.source(of: item)
        let isVideo = source == .video
        ZStack(alignment: .topLeading) {
            // The picture's tones, as a soft field behind everything.
            Color.black
            SoftTones(url: photo ?? item.thumbnail)
                .frame(width: width, height: height)
                .scaleEffect(1.6)
                .opacity(0.9)
            Color.black.opacity(0.22)

            if let photo {
                // Placed by its face and melted into the tones at its left by DriftView;
                // moved by the system's compositor (no work per frame).
                DriftingArtwork(url: photo, moving: AppActivity.shared.isActive && AppActivity.shared.isVisible,
                                seconds: PickShowcase.interval + 1.5)
                    .frame(width: width, height: height)
            }

            // Under the text and the marks, so they read on any picture.
            LinearGradient(stops: [
                .init(color: .black.opacity(0.42), location: 0),
                .init(color: .black.opacity(0.32), location: 0.3),
                .init(color: .clear, location: 0.66),
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.68),
                .init(color: .black.opacity(0.55), location: 1),
            ], startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 11) {
                let side = (height * 0.256).rounded()
                cover(width: isVideo ? (side * 16 / 9).rounded() : side, height: side)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.kind(source))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                    Text(item.title)
                        .font(.system(size: height * 0.079, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .shadow(color: .black.opacity(0.3), radius: 5, y: 1)
                    // Each artist opens their page (the card itself opens the release).
                    ArtistByline(artists: item.artists, fallback: item.bylineText,
                                 font: .system(size: 12.5, weight: .medium), color: .white.opacity(0.9))
                }
            }
            .frame(width: width * 0.46, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, Self.inset)
            .padding(.bottom, 42)
            .offset(y: shown ? 0 : 7)
            .opacity(shown ? 1 : 0)

            if showsPlay {
                PlayCircle(size: 40) { app.play(item) }
                    .padding(.trailing, Self.inset)
                    .padding(.bottom, 37)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.8).delay(0.3)) { shown = true }
        }
    }

    private func cover(width: CGFloat, height: CGFloat) -> some View {
        Artwork(url: item.thumbnail, cornerRadius: 7, side: max(width, height))
            .frame(width: width, height: height)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.38), radius: 14, y: 6)
    }
}

/// The small tag at the top of the home page's tall cards ("RADYO", "YENİ ÇIKAN").
private struct CardTag: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 9.5, weight: .heavy))
            .tracking(0.4)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(0.32)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
    }
}

/// The stations, scrolled like every other row: by trackpad, or with the arrows that show
/// on hover when the cards don't all fit.
private struct StationsCarousel: View {
    let stations: [MediaItem]
    @Environment(\.density) private var d
    @ViewState var hover = false
    @ViewState var position: String? = nil
    @ViewState var viewport: CGFloat = 0

    var body: some View {
        let side = PickDeckSize.stationSide(d.card)
        let content = CGFloat(stations.count) * side + d.cardGap * CGFloat(max(stations.count - 1, 0)) + d.pad
        let overflows = content > viewport + 1
        let index = position.flatMap { p in stations.firstIndex { $0.id == p } } ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: d.cardGap) {
                ForEach(stations) { station in
                    StationCard(item: station, side: side)
                        .id(station.id)
                }
            }
            .scrollTargetLayout()
            .padding(.trailing, d.pad)
        }
        .scrollPosition(id: $position, anchor: .leading)
        .frame(height: side * StationCard.aspect + PickDeckSize.strip(d))
        .background(GeometryReader { g in
            Color.clear
                .onAppear { if viewport != g.size.width { viewport = g.size.width } }
                .onChange(of: g.size.width) { _, w in if viewport != w { viewport = w } }
        })
        .overlay(alignment: .leading) {
            if hover && overflows && index > 0 {
                CarouselArrow(system: "chevron.left") { move(-3) }
                    .padding(.leading, 10)
            }
        }
        .overlay(alignment: .trailing) {
            if hover && overflows && index < stations.count - 3 {
                CarouselArrow(system: "chevron.right") { move(3) }
                    .padding(.trailing, 10)
            }
        }
        .scrollAwareHover($hover, animation: .easeOut(duration: 0.15))
    }

    private func move(_ delta: Int) {
        guard !stations.isEmpty else { return }
        let current = position.flatMap { p in stations.firstIndex { $0.id == p } } ?? 0
        let target = max(0, min(stations.count - 1, current + delta))
        withAnimation(.easeInOut(duration: 0.4)) { position = stations[target].id }
    }
}

/// An artist's radio: a tall card filled by the artist's photo, washed into the artist's
/// colour towards the bottom, with the name over it and a small "RADYO" tag.
struct StationCard: View {
    let item: MediaItem
    /// The card's width; it is `aspect` times as tall.
    let side: CGFloat
    nonisolated static let aspect: CGFloat = 1.25
    private static let radius: CGFloat = 12
    @Environment(AppModel.self) private var app
    @ViewState var hover = false

    var body: some View {
        let color = HomePalette.color(for: item.title)
        let height = side * Self.aspect
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                // The artist's colour: behind the photo, and alone when there is none.
                LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                if item.thumbnail != nil {
                    Artwork(url: item.thumbnail, cornerRadius: 0, placeholder: "person.fill", side: height)
                        .frame(width: side, height: height)
                        .allowsHitTesting(false)
                        .scaleEffect(hover ? 1.04 : 1)
                        .animation(.soft, value: hover)
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: side * 0.3, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // The colour rises from the bottom, so the name reads over any photo.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.4),
                    .init(color: color.opacity(0.3), location: 0.64),
                    .init(color: .black.opacity(0.78), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 7) {
                    Text(item.title)
                        .font(.system(size: titleSize, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    Capsule().fill(color).frame(width: side * 0.16, height: 3)
                }
                .padding(12)
                .allowsHitTesting(false)

                CardTag(title: M.t("RADYO", "RADIO"), systemImage: "dot.radiowaves.left.and.right")
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)

                // Top right, across from the tag, so the name below has the card's full width.
                if hover {
                    PlayCircle(size: 32) { app.play(item) }
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.opacity)
                }
            }
            .frame(width: side, height: height)
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .cardShadow(cornerRadius: Self.radius, opacity: hover ? 0.28 : 0, radius: 12, y: 4)
            Text(item.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: side, alignment: .leading)
        }
        .contentShape(Rectangle())
        .scrollAwareHover($hover, animation: .easeOut(duration: 0.15))
        .onTapGesture { app.open(item) }
        .contextMenu { ItemMenu(item: item) }
    }

    /// The name's size: as large as the card allows, but small enough that its longest
    /// word fits on one line, so a one-word name ("Tomorrowland") is never cut in two.
    private var titleSize: CGFloat {
        let base = side * 0.12
        let room = side - 24 - 4   // the padding around the name, and a little air
        let font = NSFont.systemFont(ofSize: base, weight: .heavy)
        let widest = item.title.split(separator: " ").map {
            (String($0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        guard widest > room, widest > 0 else { return base }
        return max(base * 0.5, (base * room / widest).rounded(.down))
    }
}

// MARK: - "X ile benzer diğer müzikler"

/// A row headed by an artist's portrait (`section.top`).
struct SimilarRow: View {
    let section: Shelf
    let alreadyFiltered: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d

    var body: some View {
        VStack(alignment: .leading, spacing: d.v(8, 10)) {
            HStack(spacing: 12) {
                if let artist = section.top, artist.thumbnail != nil {
                    Artwork(url: artist.thumbnail, cornerRadius: 6, placeholder: "person.fill")
                        .frame(width: d.v(40, 48), height: d.v(40, 48))
                        .onTapGesture { app.open(artist) }
                        .accessibilityLabel(artist.title)
                        .accessibilityAddTraits(.isButton)
                }
                SectionTitle(title: section.title, subtitle: section.strapline)
            }
            .padding(.horizontal, d.pad)
            CardCarousel(section: Shelf(id: section.id + "-row", title: "", strapline: nil, layout: .cards,
                                        items: section.items, more: nil, continuation: nil, top: nil),
                         alreadyFiltered: alreadyFiltered)
        }
    }
}

/// The showcase's artist: a picture that comes into focus and drifts slowly nearer, once,
/// blurred toward its left. The motion is a Core Animation animation, run by the system's
/// compositor rather than by the app (the app does no work per frame); it stops when the
/// app isn't in front or the card scrolls away.
struct DriftingArtwork: View {
    let url: String?
    let moving: Bool
    /// How long it takes to come its whole way.
    let seconds: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var inViewport = false
    @ViewState private var appeared = false

    var body: some View {
        DriftSurface(url: url, moving: moving && inViewport && !reduceMotion, seconds: seconds, appeared: appeared)
            .coverVisibility($inViewport)
            .onAppear { appeared = true }
            .onDisappear { appeared = false }
    }
}

// Lazy containers may retain a card after it leaves the scroll viewport.
private extension View {
    func coverVisibility(_ visible: Binding<Bool>) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            return !viewport.intersection(CGRect(origin: .zero, size: proxy.size)).isEmpty
        } action: { value in
            if visible.wrappedValue != value { visible.wrappedValue = value }
        }
    }
}

private struct DriftSurface: NSViewRepresentable {
    let url: String?
    let moving: Bool
    let seconds: Double
    let appeared: Bool

    func makeNSView(context: Context) -> DriftView { DriftView() }

    func updateNSView(_ view: DriftView, context: Context) {
        view.seconds = seconds
        if appeared {
            view.load(url)
        } else {
            view.cancelPendingLoad()
        }
        view.moving = appeared && moving
    }

    static func dismantleNSView(_ view: DriftView, coordinator: ()) {
        view.stop()
    }
}

final class DriftView: NSView {
    /// The longer side the picture is read at.
    static let pixels = 1300

    /// How long the drift takes.
    var seconds: Double = 8 {
        didSet {
            guard seconds != oldValue else { return }
            resetMotion()
            updateAnimation()
        }
    }
    private var lastBounds: CGRect = .null
    private var started: CFTimeInterval?
    private var elapsed: CFTimeInterval = 0
    private let imageLayer = CALayer()
    /// Holds the picture; `edgeMask` melts its left into what is behind.
    private let stage = CALayer()
    private let edgeMask = CAGradientLayer()
    /// The picture's size and where its face is (0…1, from the bottom left).
    private var shot: (size: CGSize, face: CGRect?)?
    /// Faces found before, by picture (the showcase comes round to the same ones).
    private static var faces: [String: CGRect?] = [:]
    /// The picture blurred, over its left (more and more toward the edge), and over all of it
    /// for the moment it comes into focus. Both move with the picture.
    private let sideHaze = CALayer()
    private let sideMask = CAGradientLayer()
    private let focusHaze = CALayer()
    private var url: String?
    private var loadTask: Task<Void, Never>?

    var moving = false {
        didSet { if moving != oldValue { updateAnimation() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        let still: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull()]
        stage.actions = still
        layer?.addSublayer(stage)
        stage.addSublayer(imageLayer)
        for haze in [sideHaze, focusHaze] {
            haze.contentsGravity = .resizeAspectFill
            haze.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
            imageLayer.addSublayer(haze)
        }
        focusHaze.opacity = 0
        sideMask.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        edgeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        for mask in [sideMask, edgeMask] {
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            mask.actions = still
        }
        sideHaze.mask = sideMask
        stage.mask = edgeMask
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks go to the card around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        let resized = lastBounds.size != bounds.size
        lastBounds = bounds
        if resized { pauseMotion() }
        place()
        updateAnimation()
    }

    private func place() {
        stage.frame = bounds
        placeByFace()
        for part in [sideHaze, sideMask, focusHaze] { part.frame = imageLayer.bounds }
    }

    /// The picture at the card's right, its face in the middle of the room beside the text:
    /// a close-up is shown smaller, so the whole face fits; a small or high one is brought
    /// down as far as the picture reaches. Without a face, the upper part is shown.
    private func placeByFace() {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let size = shot?.size ?? CGSize(width: 1, height: 1)
        let face = shot?.face
        // The picture's shorter side: as wide as the design's, less for a close-up, and
        // always enough to cover the card's height.
        let shorter = min(size.width, size.height)
        let ratio = CGSize(width: size.width / shorter, height: size.height / shorter)
        // A wide picture (an artist page's) reaches across most of the card, smaller.
        var side = w * (ratio.width > 1.3 ? 0.65 : 0.827)
        if let face { side = min(side, h * 0.5 / max(face.height * ratio.height, 0.01)) }
        side = max(side, h * 1.03)
        let picture = CGSize(width: side * ratio.width, height: side * ratio.height)

        // Measured from the card's top left; the right edge and both others stay covered.
        let focus = face.map { CGPoint(x: $0.midX, y: 1 - $0.midY) } ?? CGPoint(x: 0.5, y: 0.36)
        let left = max(min(w * 0.69 - focus.x * picture.width, w * 0.38), w - picture.width)
        let top = min(0, max(h * 0.44 - focus.y * picture.height, h - picture.height))
        imageLayer.bounds = CGRect(origin: .zero, size: picture)
        imageLayer.position = CGPoint(x: left + picture.width / 2, y: h - top - picture.height / 2)

        // It is whole from just before the face on, and gone before its own left edge.
        var whole = w * 0.62
        if let face {
            whole = min(max(left + face.minX * picture.width - w * 0.02, w * 0.44), w * 0.62)
        }
        let gone = max(left + 2, min(w * 0.28, whole - w * 0.24))
        whole = max(whole, gone + w * 0.12)
        edgeMask.frame = bounds
        edgeMask.locations = [gone / w, whole / w].map { NSNumber(value: Double($0)) }
        sideMask.locations = [gone + (whole - gone) * 0.25, whole].map {
            NSNumber(value: Double(min(1, max(0, ($0 - left) / picture.width))))
        }
    }

    func load(_ url: String?) {
        guard url != self.url else { return }
        cancelPendingLoad()
        self.url = url
        resetMotion()
        imageLayer.contents = nil
        sideHaze.contents = nil
        focusHaze.contents = nil
        shot = nil
        guard let url else { return }
        loadTask = Task { [weak self] in
            let image = await ImageLoader.shared.load(url, maxPixel: Self.pixels)
            let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            var haze: CGImage?
            var face: CGRect?
            if let picture, !Task.isCancelled {
                haze = await Haze.image(of: picture, shorter: 240, sigma: 0.0256)
                if let known = Self.faces[url] {
                    face = known
                } else {
                    face = await Self.face(in: picture)
                    if Self.faces.count > 300 { Self.faces.removeAll() }
                    Self.faces[url] = .some(face)
                }
            }
            guard !Task.isCancelled, let self, self.url == url else { return }
            self.loadTask = nil
            self.imageLayer.contents = picture
            self.sideHaze.contents = haze
            self.focusHaze.contents = haze
            if let picture {
                self.shot = (CGSize(width: picture.width, height: picture.height), face)
                self.place()
            }
            self.updateAnimation()
        }
    }

    /// Where the picture's face is (0…1, from the bottom left), found on this Mac by the
    /// system (Vision), off the main thread. In a group: all the faces near the largest's size.
    nonisolated private static func face(in picture: CGImage) async -> CGRect? {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        let found = (request.results ?? []).map(\.boundingBox)
        guard let largest = found.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let area = largest.width * largest.height
        return found.filter { $0.width * $0.height > area * 0.4 }.reduce(largest) { $0.union($1) }
    }

    func cancelPendingLoad() {
        guard let loadTask else { return }
        loadTask.cancel()
        self.loadTask = nil
        url = nil
    }

    func stop() {
        moving = false
        cancelPendingLoad()
        resetMotion()
    }

    private func resetMotion() {
        started = nil
        elapsed = 0
        imageLayer.removeAnimation(forKey: "drift")
        focusHaze.removeAnimation(forKey: "focus")
        imageLayer.transform = CATransform3DIdentity
    }

    // Freeze the displayed frame, then resume at the same point in the easing
    // curve even if the card was resized while off screen.
    private func pauseMotion() {
        guard let started else { return }
        elapsed += max(0, imageLayer.convertTime(CACurrentMediaTime(), from: nil) - started)
        self.started = nil
        if let frame = imageLayer.presentation() { imageLayer.transform = frame.transform }
        imageLayer.removeAnimation(forKey: "drift")
    }

    private func updateAnimation() {
        guard moving, imageLayer.contents != nil, !imageLayer.bounds.isEmpty else {
            pauseMotion()
            return
        }
        guard started == nil else { return }
        let now = imageLayer.convertTime(CACurrentMediaTime(), from: nil)
        started = now
        imageLayer.transform = CATransform3DIdentity
        // Toward the face (without one: above the middle), so it stays where it was put.
        let to = shot?.face.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.64)
        let p = CGPoint(x: imageLayer.bounds.width * (to.x - 0.5), y: imageLayer.bounds.height * (to.y - 0.5))
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.toValue = NSValue(caTransform3D: CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-p.x, -p.y, 0), CATransform3DMakeScale(1.09, 1.09, 1)),
            CATransform3DMakeTranslation(p.x, p.y, 0)))
        a.beginTime = now - min(seconds, elapsed)
        a.duration = seconds
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.6, 0.3, 1)
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        imageLayer.add(a, forKey: "drift")
        // It comes into focus once, as it is first shown.
        if elapsed == 0, focusHaze.contents != nil {
            let f = CABasicAnimation(keyPath: "opacity")
            f.fromValue = 1
            f.toValue = 0
            f.duration = 1.1
            f.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            focusHaze.add(f, forKey: "focus")
        }
    }
}
