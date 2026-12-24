import AppKit
import SwiftUI

/// Sharing the song that plays: its link copied, or X, WhatsApp, Telegram, Messages or
/// Mail with the song and its link filled in. Nothing is sent from the app: the sites open
/// in the browser (or their own app) and the message is sent from there.
enum Sharing {
    enum Site {
        case x, whatsApp, telegram
    }

    /// The song's YouTube Music address.
    static func songLink(_ videoId: String) -> String {
        "https://music.youtube.com/watch?v=\(videoId)"
    }

    /// "Song — Artist".
    static func text(title: String, artist: String) -> String {
        artist.isEmpty ? title : "\(title) — \(artist)"
    }

    static func copy(_ link: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    /// The site's own sharing address, with the text and the link filled in.
    static func url(_ site: Site, text: String, link: String) -> URL? {
        switch site {
        case .x:
            return URL(string: "https://x.com/intent/tweet?text=\(encoded(text))&url=\(encoded(link))")
        case .whatsApp:
            return URL(string: "https://wa.me/?text=\(encoded(text + " " + link))")
        case .telegram:
            return URL(string: "https://t.me/share/url?url=\(encoded(link))&text=\(encoded(text))")
        }
    }

    /// Everything but unreserved ASCII percent-encoded (a "&", "+" or "#" in a title would
    /// otherwise cut the text short or turn into a space).
    private static func encoded(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// In the player bar, right of the like buttons: opens the sharing panel, like the sleep
/// timer's.
struct ShareButton: View {
    @Environment(AppModel.self) private var app
    @ViewState var open = false

    var body: some View {
        let e = app.engine
        ToolbarIconButton(system: "square.and.arrow.up", size: 14, help: M.t("Paylaş", "Share")) { open.toggle() }
            .disabled(e.track == nil)
            .popover(isPresented: $open, arrowEdge: .top) {
                if let t = e.track {
                    SharePanel(title: t.title, artist: t.artist, videoId: t.videoId) { open = false }
                }
            }
    }
}

/// The sharing panel: the song, Copy Link, the sites, then Messages and Mail. Its
/// symbols are plain, like the player bar's.
private struct SharePanel: View {
    let title: String
    let artist: String
    let videoId: String
    let close: () -> Void
    @ViewState var copied = false

    var body: some View {
        let link = Sharing.songLink(videoId)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14))
                Text(M.t("Paylaş", "Share"))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 8)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            Divider().padding(.vertical, 4)
            OutputRow(symbol: copied ? "checkmark" : "link",
                      title: copied ? M.t("Bağlantı kopyalandı", "Link copied") : M.t("Bağlantıyı kopyala", "Copy link"),
                      detail: copied ? nil : "music.youtube.com", selected: false) {
                Sharing.copy(link)
                withAnimation(.soft) { copied = true }
                // A moment to see it was copied, then the panel goes.
                Task {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    close()
                }
            }
            Divider().padding(.vertical, 4)
            OutputRow(symbol: "xmark", title: "X", detail: nil, selected: false, action: { share(.x, link) }, glyph: "𝕏")
            OutputRow(symbol: "message", title: "WhatsApp", detail: nil, selected: false,
                      action: { share(.whatsApp, link) }, mark: AnyView(WhatsAppMark()))
            OutputRow(symbol: "paperplane", title: "Telegram", detail: nil, selected: false) { share(.telegram, link) }
            Divider().padding(.vertical, 4)
            OutputRow(symbol: "message", title: M.t("Mesajlar", "Messages"), detail: nil, selected: false) {
                system(.composeMessage, link)
            }
            OutputRow(symbol: "envelope", title: M.t("E-posta", "Mail"), detail: nil, selected: false) {
                system(.composeEmail, link)
            }
        }
        .padding(10)
        .frame(width: 260)
    }

    private var text: String { Sharing.text(title: title, artist: artist) }

    private func share(_ site: Sharing.Site, _ link: String) {
        if let url = Sharing.url(site, text: text, link: link) { NSWorkspace.shared.open(url) }
        close()
    }

    /// Messages or Mail, through macOS's own sharing (a new message with the song in it).
    private func system(_ name: NSSharingService.Name, _ link: String) {
        let service = NSSharingService(named: name)
        if name == .composeEmail { service?.subject = text }
        let items: [Any] = [text] + (URL(string: link).map { [$0] } ?? [])
        close()
        service?.perform(withItems: items)
    }
}

/// WhatsApp's sign drawn plainly, in the row's colour like the other symbols: a round
/// speech bubble with its tail at the lower left, a handset inside.
private struct WhatsAppMark: View {
    var body: some View {
        ZStack {
            RoundBubble().stroke(style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            Image(systemName: "phone.fill").font(.system(size: 6.5, weight: .semibold))
        }
        .frame(width: 14, height: 14)
    }
}

/// A circle open at its lower left, where a short tail points down and out.
private struct RoundBubble: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius = min(r.width, r.height) / 2 - 0.6
        func point(_ degrees: Double, _ scale: Double = 1) -> CGPoint {
            let a = degrees * .pi / 180
            return CGPoint(x: c.x + CGFloat(cos(a)) * radius * scale, y: c.y + CGFloat(sin(a)) * radius * scale)
        }
        var p = Path()
        // From the tail's upper side the long way round (y points down: 90° is the bottom).
        p.addArc(center: c, radius: radius, startAngle: .degrees(150), endAngle: .degrees(120), clockwise: false)
        p.addLine(to: point(135, 1.42))
        p.closeSubpath()
        return p
    }
}
