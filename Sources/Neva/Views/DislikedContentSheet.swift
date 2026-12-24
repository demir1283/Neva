import SwiftUI

extension HiddenKind {
    var title: String {
        switch self {
        case .artist: return M.t("Sanatçılar", "Artists")
        case .playlist: return M.t("Çalma listeleri", "Playlists")
        case .album: return M.t("Albümler", "Albums")
        case .single: return M.t("Single'lar", "Singles")
        case .song: return M.t("Parçalar", "Songs")
        case .other: return M.t("Diğer", "Other")
        }
    }
}

struct DislikedContentSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        DislikedPages().id(app.engine.accountEpoch)
    }
}

private struct DislikedPages: View {
    @Environment(AppModel.self) private var app
    private struct Request: Equatable {
        let epoch: Int
        let revision: Int
        let query: String
        let indices: [HiddenKind: Int]
        let retry: Int
    }
    @ViewState private var indices: [HiddenKind: Int] = [:]
    @ViewState private var displayed: Request?
    @ViewState private var page: HiddenPage?
    @ViewState private var failed = false
    @ViewState private var retry = 0
    @Environment(\.dismiss) private var dismiss
    @ViewState var query = ""
    /// Only this kind is listed (nil: all of them).
    @ViewState var only: HiddenKind? = nil
    @ViewState var confirmAll = false
    /// Older records that couldn't be looked up: shown by their id.
    @ViewState var notFound: Set<String> = []

    private var request: Request {
        Request(epoch: app.engine.accountEpoch, revision: app.engine.hiddenContent.revision,
                query: query, indices: indices, retry: retry)
    }

    var body: some View {
        let input = request
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(M.t("Beğenilmeyen içerik", "Disliked content"))
                    .font(.system(size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(M.t("Bitti", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                GlassSearchField(text: Binding(get: { query }, set: { query = $0; indices = [:] }))
                Button(M.t("Tümünü Geri Al", "Bring All Back")) { confirmAll = true }
                    .disabled(app.hiddenKeys.isEmpty)
                    .confirmationDialog(M.t("Hepsi geri alınsın mı?", "Bring them all back?"), isPresented: $confirmAll) {
                        Button(M.t("Tümünü Geri Al", "Bring All Back")) { app.unhideAll() }
                        Button(M.t("Vazgeç", "Cancel"), role: .cancel) {}
                    } message: {
                        Text(M.t("Yeniden önerilebilirler; beğenmediğin şarkıların beğenmeme işareti de kalkar.",
                                 "They can be recommended again, and the songs you disliked are no longer disliked."))
                    }
            }

            if let page, !failed, !app.hiddenKeys.isEmpty { kinds(page) }

            Group {
                if failed {
                    Button(M.t("Yüklenemedi. Yeniden dene", "Load failed. Retry")) { retry += 1 }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.softReveal)
                } else if page == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.softReveal)
                } else if page?.keys.isEmpty == true {
                    Text(app.hiddenKeys.isEmpty
                         ? M.t("Beğenilmeyen bir şey kalmadı.", "Nothing disliked any more.")
                         : M.t("Aramaya uyan bir şey yok.", "Nothing matches the search."))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.softReveal)
                } else if let page {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(page.sections.filter { $0.count > 0 && (shownKind(page) ?? $0.kind) == $0.kind }) { group in
                                VStack(alignment: .leading, spacing: 6) {
                                    header(group)
                                    VStack(spacing: 0) {
                                        ForEach(group.keys, id: \.self) { key in
                                            HiddenRow(key: key, info: page.info[key], lookingUp: !notFound.contains(key))
                                            if key != group.keys.last { Divider().padding(.leading, 60) }
                                        }
                                    }
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
                                }
                            }
                        }
                    }
                    .disabled(displayed != input)
                    .transition(.softReveal)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .animation(.soft, value: page?.keys)
        .animation(.soft, value: displayed != input)
        .animation(.soft, value: failed)
        .animation(.soft, value: only)
        .padding(20)
        .frame(width: 560, height: 600)
        .task(id: input) { await load(input) }
    }

    /// The kind chosen, while there is something of it to list.
    private func shownKind(_ page: HiddenPage) -> HiddenKind? {
        only.flatMap { kind in page.sections.contains { $0.kind == kind && $0.count > 0 } ? kind : nil }
    }

    /// One chip per kind, with how many there are; the kinds without any are faint.
    private func kinds(_ page: HiddenPage) -> some View {
        let shown = shownKind(page)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ChipButton(title: M.t("Tümü", "All"), isOn: shown == nil) { only = nil }
                ForEach(page.sections.filter { $0.kind != .other || $0.count > 0 }) { group in
                    ChipButton(title: group.count > 0 ? "\(group.kind.title) · \(group.count)" : group.kind.title,
                               isOn: shown == group.kind) { only = shown == group.kind ? nil : group.kind }
                        .disabled(group.count == 0)
                        .opacity(group.count == 0 ? 0.45 : 1)
                }
            }
        }
    }

    private func header(_ group: HiddenPage.Section) -> some View {
        HStack {
            Text("\(group.kind.title) · \(group.count)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if group.count > HiddenPage.size {
                HStack {
                    Button(M.t("Önceki", "Previous")) { indices[group.kind] = group.index - 1 }
                        .disabled(group.index == 0)
                    Text("\(group.index + 1) / \((group.count - 1) / HiddenPage.size + 1)")
                        .monospacedDigit()
                    Button(M.t("Sonraki", "Next")) { indices[group.kind] = group.index + 1 }
                        .disabled((group.index + 1) * HiddenPage.size >= group.count)
                }
                .controlSize(.small)
                .transition(.softReveal)
            }
        }
        .animation(.soft, value: group.count)
    }

    private func load(_ input: Request) async {
        guard !Task.isCancelled, input == request else { return }
        failed = false
        let store = app.engine.hiddenContent
        let result: HiddenPage
        do {
            if !input.query.isEmpty, displayed?.query != input.query {
                try await Task.sleep(for: .milliseconds(220))
            }
            result = try await store.page(query: input.query, indices: input.indices)
        } catch {
            guard !Task.isCancelled, input == request else { return }
            page = nil
            failed = true
            return
        }
        guard !Task.isCancelled, input == request else { return }
        displayed = input
        page = result
        notFound.formIntersection(result.keys)
        let missing = result.keys.filter { result.info[$0] == nil && !notFound.contains($0) }
        let engine = app.engine
        for start in stride(from: 0, to: missing.count, by: 4) {
            guard !Task.isCancelled, input == request else { return }
            let chunk = missing[start..<min(start + 4, missing.count)]
            let found = await withTaskGroup(of: (String, AppModel.HiddenInfo?).self) { group in
                for key in chunk { group.addTask { (key, await Self.lookUp(key, engine: engine, epoch: input.epoch)) } }
                var out: [(String, AppModel.HiddenInfo?)] = []
                for await r in group { out.append(r) }
                return out
            }
            guard !Task.isCancelled, input == request else { return }
            for (key, info) in found {
                if let info {
                    store.describe(key, as: info, revision: input.revision)
                    page?.info[key] = info
                } else { notFound.insert(key) }
            }
        }
    }

    @MainActor private static func lookUp(_ key: String, engine: YTMusic, epoch: Int) async -> AppModel.HiddenInfo? {
        guard !Task.isCancelled, engine.accountEpoch == epoch else { return nil }
        switch HiddenKind.of(key) {
        case .song:
            // YouTube's public oEmbed answer: the video's title and channel.
            guard let info = await engine.oEmbedInfo(videoId: key) else { return nil }
            return AppModel.HiddenInfo(title: info.title, subtitle: info.author,
                                       thumbnail: "https://i.ytimg.com/vi/\(key)/hqdefault.jpg", date: .distantPast)
        case .album, .single, .artist, .playlist:
            let id = ["PL", "RD", "OLAK"].contains(where: { key.hasPrefix($0) }) ? "VL" + key : key
            guard let header = try? await engine.browse(id, params: nil).header, !header.title.isEmpty else { return nil }
            // An artist or channel: its own square picture, not its page's banner.
            guard !Task.isCancelled, engine.accountEpoch == epoch else { return nil }
            var picture = header.thumbnail
            if HiddenKind.of(key) == .artist { picture = await engine.channelPhotos([key])[key] }
            return AppModel.HiddenInfo(title: header.title, subtitle: header.subtitle,
                                       thumbnail: picture, date: .distantPast)
        case .other:
            return nil
        }
    }
}

/// A search field as the system draws them now: a glass capsule with a magnifying glass, and
/// a button that empties it while there is text. While typed in, its icon and a thin edge
/// take the accent colour, in place of the square focus ring.
private struct GlassSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(focused ? Color.brand : Color.secondary)
                .accessibilityHidden(true)
            TextField(M.t("Ara", "Search"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1)
                .focused($focused)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(M.t("Aramayı temizle", "Clear search"))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .glassCapsule()
        .overlay(Capsule().strokeBorder(Color.brand.opacity(focused ? 0.55 : 0), lineWidth: 1).allowsHitTesting(false))
        .animation(.soft, value: focused)
        .animation(.soft, value: text.isEmpty)
    }
}

private struct HiddenRow: View {
    let key: String
    let info: AppModel.HiddenInfo?
    let lookingUp: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Artwork(url: info?.thumbnail, cornerRadius: 5, circle: false, placeholder: "hand.thumbsdown")
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                if let info {
                    Text(info.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Text(detail(info))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if lookingUp {
                    // Until the name comes: grey bars, not the id.
                    Text(String(repeating: "x", count: 24))
                        .font(.system(size: 13))
                    Text(String(repeating: "x", count: 14))
                        .font(.system(size: 11))
                }
                else {
                    Text(M.t("Bulunamadı", "Not found"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text(key)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .redacted(reason: info == nil && lookingUp ? .placeholder : [])
            .animation(.soft, value: info)
            Spacer(minLength: 8)
            Button(M.t("Geri Al", "Bring Back")) { app.unhide(key: key) }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .transition(.softReveal)
    }

    private func detail(_ info: AppModel.HiddenInfo) -> String {
        var parts: [String] = []
        if !info.subtitle.isEmpty { parts.append(info.subtitle) }
        if info.date > .distantPast { parts.append(info.date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}
