import SwiftUI
import AppKit
import ImageIO
import CoreImage

/// Only size changes on known square thumbnail URLs can share pixels.
/// Preserve the host, crop, format and other transforms. Never rewrite a
/// query string, or use a smaller source to satisfy a larger one.
struct ArtworkSource {
    let url: String
    let key: String
    let size: Int
    let fallback: String?

    init(_ url: String) {
        self.url = url
        guard let eq = url.lastIndex(of: "="), !url.contains("?"), !url.contains("#"),
              let host = URL(string: url)?.host?.lowercased(),
              ["googleusercontent.com", "ggpht.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              let slash = url.lastIndex(of: "/"), eq > slash,
              let prefix = url[url.index(after: eq)...].first, prefix == "s" || prefix == "w" else {
            key = url
            size = 0
            fallback = nil
            return
        }
        let base = String(url[..<eq])
        fallback = base
        let parts = url[url.index(after: eq)...].split(separator: "-", omittingEmptySubsequences: false)
        let digits = parts[0].dropFirst()
        let square = prefix == "s" || (parts.count >= 2 && parts[1] == "h" + digits)
        guard square, let pixels = Int(digits), pixels > 0 else {
            key = url
            size = 0
            return
        }
        size = pixels
        let suffix = parts.dropFirst(prefix == "s" ? 1 : 2).joined(separator: "-")
        key = "square:\(base)=\(prefix)-\(suffix)"
    }
}

@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    private struct File {
        let data: Data
        let size: Int
    }

    private struct Picture {
        let image: NSImage
        let size: Int
        let asked: Int

        func fits(_ source: ArtworkSource, _ pixels: Int) -> Bool {
            size >= source.size && asked * 5 >= pixels * 4
        }
    }

    private let files = LRUCache<File>(limit: 2048, costLimit: 24 * 1024 * 1024)
    private let pictures = LRUCache<Picture>(limit: 1024, costLimit: 40 * 1024 * 1024)
    private var generation = 0
    private let reads = SharedReads<String, Picture?>()
    private struct Demand {
        let source: ArtworkSource
        let pixels: Int
    }
    private var demands: [String: [UUID: Demand]] = [:]
    private let fetch: @MainActor (String) async -> Data?

    init(fetch: (@MainActor (String) async -> Data?)? = nil) {
        self.fetch = fetch ?? { await Self.download($0) }
    }

    func clear() {
        reads.cancelAll()
        demands.removeAll()
        purgeCachedImages()
    }

    /// Keep visible requests running but never repopulate from pre-purge work.
    func purgeCachedImages() {
        generation += 1
        files.trim(to: 0)
        pictures.trim(to: 0)
    }

    func cached(_ url: String, maxPixel: Int = 0) -> NSImage? {
        let source = ArtworkSource(url)
        guard let picture = pictures.value(for: source.key), picture.fits(source, maxPixel) else { return nil }
        return picture.image
    }

    func isKept(_ url: String) -> Bool {
        let source = ArtworkSource(url)
        return (pictures.value(for: source.key)?.size ?? -1) >= source.size ||
            (files.value(for: source.key)?.size ?? -1) >= source.size
    }

    func load(_ url: String, maxPixel: Int = 720) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let source = ArtworkSource(url)
        let pixels = min(1600, max(32, maxPixel))
        let key = source.key
        if let picture = pictures.value(for: key), picture.fits(source, pixels) { return picture.image }
        let id = UUID()
        demands[key, default: [:]][id] = Demand(source: source, pixels: pixels)
        defer {
            demands[key]?[id] = nil
            if demands[key]?.isEmpty == true { demands[key] = nil }
        }
        // A larger request arriving during decoding may need one more pass
        // using the downloaded bytes. Other waiters share that pass too.
        while !Task.isCancelled {
            guard let picture = try? await reads.value(for: key, { [self] in
                await prepare(key)
            }), demands[key]?[id] != nil else { return nil }
            if picture.fits(source, pixels) { return picture.image }
        }
        return nil
    }

    private func prepare(_ key: String) async -> Picture? {
        let start = generation
        guard let source = demands[key]?.values.max(by: { $0.source.size < $1.source.size })?.source else {
            return nil
        }
        let file: File
        if let kept = files.value(for: source.key), kept.size >= source.size {
            file = kept
        } else {
            var data = await fetch(source.url)
            if data == nil, !Task.isCancelled, let base = source.fallback {
                data = await fetch(base)
            }
            guard let data, !Task.isCancelled else { return nil }
            file = File(data: data, size: source.size)
        }
        guard let pixels = demands[key]?.values.map(\.pixels).max(), !Task.isCancelled,
              let cg = await Self.decode(file.data, maxPixel: pixels), !Task.isCancelled else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let picture = Picture(image: image, size: file.size, asked: pixels)
        guard start == generation else { return picture }
        if (files.value(for: source.key)?.size ?? -1) < file.size {
            files.insert(file, for: source.key, cost: file.data.count)
        }
        if let old = pictures.value(for: source.key), old.size >= file.size && old.asked >= pixels {
            return old
        }
        pictures.insert(picture, for: source.key, cost: cg.bytesPerRow * cg.height)
        return picture
    }

    nonisolated private static func decode(_ data: Data, maxPixel: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixel),
        ] as [CFString: Any] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func download(_ url: String) async -> Data? {
        guard let u = URL(string: url) else { return nil }
        for attempt in 0..<3 {
            if Task.isCancelled { return nil }
            var req = URLRequest(url: u)
            req.timeoutInterval = 20
            if let result = try? await session.data(for: req),
               case let (data, resp) = result,
               let http = resp as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode), !data.isEmpty { return data }
                if (400..<500).contains(http.statusCode) { return nil }
            }
            guard attempt < 2 else { break }
            try? await Task.sleep(nanoseconds: UInt64(400_000_000 * (attempt + 1)))
        }
        return nil
    }
}

/// Whether a row built ahead of time is near the window: far away, its covers aren't loaded,
/// and those it had are let go of. An object that stays the same, not a value in the
/// environment: when a value there changes, every text in the row is drawn again.
@MainActor @Observable
final class RowNearness {
    var near = true
}

private struct RowNearnessKey: EnvironmentKey {
    static let defaultValue: RowNearness? = nil
}

extension EnvironmentValues {
    /// nil: not in such a row (covers load).
    var rowNearness: RowNearness? {
        get { self[RowNearnessKey.self] }
        set { self[RowNearnessKey.self] = newValue }
    }
}

/// Async image that fills its frame (crop) and shows a neutral placeholder while loading.
struct RemoteImage: View {
    let url: String?
    var placeholderIcon: String = "music.note"
    var placeholderSize: CGFloat = 20
    /// The longer side it is shown at, where the caller knows it: nothing is measured then,
    /// and a card is laid out once instead of twice.
    var known: CGFloat? = nil
    /// False when the caller clips it to its own shape (one clip instead of two).
    var clips = true

    @Environment(\.rowNearness) private var rowNearness
    private var coversLoad: Bool { rowNearness?.near ?? true }
    @ViewState var image: NSImage? = nil
    @ViewState var loadedURL: String? = nil
    @ViewState private var loadedPixels = 0
    private struct Request: Equatable {
        let url: String?
        let side: CGFloat
        let visible: Bool
        let near: Bool
    }
    @ViewState var side: CGFloat = 0
    /// Fade in only what had to be downloaded; a picture from memory just appears. (While a
    /// cover fades, the texts of its whole row are drawn again on every frame.)
    @ViewState var fade = false

    private var span: CGFloat { known ?? side }

    /// Pixels needed for the size this view is shown at (Retina), within sane bounds.
    private func pixelBudget() async -> Int {
        if span <= 0 { try? await Task.sleep(nanoseconds: 40_000_000) }   // wait for layout
        guard span > 0 else { return 720 }
        return min(1600, max(96, Int((span * 2).rounded(.up))))
    }

    var body: some View {
        Color.subtleFill
            .background {
                if known == nil {
                    GeometryReader { g in
                        Color.clear
                            .onAppear {
                                let m = max(g.size.width, g.size.height)
                                if side != m { side = m }
                            }
                            .onChange(of: g.size) { _, s in
                                // Only a clearly bigger frame matters (the image is reloaded sharper).
                                let m = max(s.width, s.height)
                                if m > 0, (m > side * 1.5 || side == 0), side != m { side = m }
                            }
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                // A picture already in memory shows straight away (no placeholder, no fade).
                let shown = !coversLoad ? nil : loadedURL == url ? image : url.flatMap { ImageLoader.shared.cached($0, maxPixel: span > 0 ? Int(span * 2) : 96) }
                ZStack {
                    if let img = shown {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .id(url)
                            .transition(.opacity)
                    } else {
                        Image(systemName: placeholderIcon)
                            .font(.system(size: placeholderSize, weight: .regular))
                            .foregroundStyle(.tertiary)
                            .transition(.opacity)
                    }
                }
                // Images fade in when they arrive and cross-fade when the URL changes.
                .animation(fade ? .easeInOut(duration: 0.35) : nil, value: shown == nil ? "" : (url ?? ""))
                // The view around it takes the clicks: one thing less to look through.
                .allowsHitTesting(false)
            }
            .modifier(OwnClip(on: clips))
            .task(id: Request(url: url, side: span, visible: AppActivity.shared.isVisible, near: coversLoad)) {
                guard coversLoad else {
                    // Not in the middle of a scroll: it can wait.
                    while ScrollActivity.isScrolling, !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
                    if !Task.isCancelled, image != nil {
                        if fade { fade = false }
                        image = nil
                        loadedURL = nil
                    }
                    return
                }
                guard AppActivity.shared.isVisible, !Task.isCancelled else { return }
                guard let url else { image = nil; loadedURL = nil; return }
                let fades = !ImageLoader.shared.isKept(url)
                if fade != fades { fade = fades }
                let budget = await pixelBudget()
                guard !Task.isCancelled else { return }
                if loadedURL == url, image != nil, loadedPixels * 5 >= budget * 4 { return }
                var img = await ImageLoader.shared.load(url, maxPixel: budget)
                if img == nil && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    img = await ImageLoader.shared.load(url, maxPixel: budget)
                }
                guard !Task.isCancelled else { return }
                // Covers landing mid-scroll appear together, a few times a second, without
                // fading: one by one, each would redraw the page on its own.
                await CoverBatch.turn()
                guard !Task.isCancelled else { return }
                if ScrollActivity.isScrolling, fade { fade = false }
                if img == nil, loadedURL == url, image != nil { return }
                image = img
                loadedPixels = budget
                loadedURL = url
            }
            // Off screen: the view lets go of it (the loader's memory keeps it for a while).
            .onDisappear { image = nil; loadedURL = nil }
    }
}

private struct OwnClip: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.clipped() } else { content }
    }
}

/// Lets the covers that arrive while the page scrolls through in groups.
@MainActor
enum CoverBatch {
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// At once when nothing scrolls; otherwise with the others of the same tenth of a second.
    static func turn() async {
        guard ScrollActivity.isScrolling else { return }
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            waiting.append(go)
            guard waiting.count == 1 else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                let group = waiting
                waiting = []
                for one in group { one.resume() }
            }
        }
    }
}

/// Pictures blurred once, small, instead of by the screen on every frame.
enum Haze {
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])

    /// `picture` with its shorter side at most `shorter` pixels, blurred by `sigma` (a share
    /// of that side). Smooth, so it scales up unseen. Off the main thread.
    nonisolated static func image(of picture: CGImage, shorter: CGFloat, sigma: CGFloat) async -> CGImage? {
        let side = CGFloat(min(picture.width, picture.height))
        guard side > 0 else { return nil }
        let scale = min(1, shorter / side)
        let small = CIImage(cgImage: picture).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let area = small.extent.integral
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: Double(side * scale * sigma))
        return context.createCGImage(blurred, from: area)
    }
}

/// A picture's tones as a soft field, filling its frame.
struct SoftTones: View {
    let url: String?
    @ViewState private var image: NSImage? = nil
    @ViewState private var loaded: String? = nil
    @MainActor private static let made = LRUCache<NSImage>(limit: 60)

    var body: some View {
        let shown = loaded == url ? image : url.flatMap { Self.made.value(for: $0) }
        Color.clear
            .overlay {
                ZStack {
                    if let shown {
                        Image(nsImage: shown)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .id(url)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.35), value: shown == nil ? "" : (url ?? ""))
            }
            .allowsHitTesting(false)
            .task(id: url) {
                guard let url, Self.made.value(for: url) == nil else { return }
                guard let picture = await ImageLoader.shared.load(url, maxPixel: 192)?
                        .cgImage(forProposedRect: nil, context: nil, hints: nil), !Task.isCancelled,
                      let soft = await Haze.image(of: picture, shorter: 96, sigma: 0.07), !Task.isCancelled else { return }
                let made = NSImage(cgImage: soft, size: NSSize(width: soft.width, height: soft.height))
                Self.made.insert(made, for: url)
                image = made
                loaded = url
            }
    }
}

/// Picks a vivid "dominant" colour from artwork, used for gradient headers.
enum ColorExtractor {
    static func color(for url: String?) async -> Color? {
        guard let url, let image = await ImageLoader.shared.load(url, maxPixel: 48),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return Color(nsColor: dominant(cg))
    }

    static func dominant(_ image: CGImage) -> NSColor {
        let w = 24, h = 24
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .darkGray }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return .darkGray }
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)

        var bins = [(weight: Double, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 12)
        var tr = 0.0, tg = 0.0, tb = 0.0
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            tr += r; tg += g; tb += b
            var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
            guard bri > 0.15, bri < 0.98 else { continue }
            let weight = Double(sat * sat) * (0.3 + Double(bri))
            let bin = min(11, Int(hue * 12))
            bins[bin].weight += weight
            bins[bin].r += r * weight
            bins[bin].g += g * weight
            bins[bin].b += b * weight
        }

        let best = bins.max { $0.weight < $1.weight } ?? (0, 0, 0, 0)
        let vivid = best.weight > 2
        let base: NSColor
        if vivid {
            base = NSColor(srgbRed: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight, alpha: 1)
        } else {
            let n = Double(w * h)
            base = NSColor(srgbRed: tr / n, green: tg / n, blue: tb / n, alpha: 1)
        }
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        (base.usingColorSpace(.sRGB) ?? base).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        sat = vivid ? min(max(sat, 0.35), 0.8) : min(sat, 0.25)
        bri = min(max(bri, 0.38), 0.6)
        return NSColor(hue: hue, saturation: sat, brightness: bri, alpha: 1)
    }
}
