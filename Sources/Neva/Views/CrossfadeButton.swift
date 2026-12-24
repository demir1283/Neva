import SwiftUI

/// Crossfade in the player bar: opens its panel (the lengths, and off), like the sleep
/// timer's. While on, the glyph is in the accent colour with the length at its corner.
struct CrossfadeButton: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AudioSettings.crossfadeKey) private var seconds = 0
    @ViewState var hover = false
    @ViewState var open = false

    var body: some View {
        let on = seconds > 0
        Button {
            open.toggle()
        } label: {
            // The glyph alone, the size of the bar's other icons; while on, the length as
            // a small figure at its corner (like the "1" of repeat one).
            CrossfadeGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .frame(width: 15, height: 10)
                .overlay(alignment: .bottomTrailing) {
                    if on {
                        Text("\(seconds)")
                            .font(.system(size: 7.5, weight: .bold).monospacedDigit())
                            .contentTransition(.numericText())
                            .offset(x: 6, y: 6)
                            .transition(.opacity)
                    }
                }
                .foregroundStyle(on ? Color.brand : (hover ? Color.primary : Color.secondary))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { if hover != $0 { hover = $0 } }
        .help(on ? M.t("Şarkılar arası geçiş: \(seconds) sn", "Crossfade: \(seconds) s")
                 : M.t("Şarkılar arası geçiş kapalı", "Crossfade off"))
        .accessibilityLabel(M.t("Şarkılar arası geçiş", "Crossfade"))
        .accessibilityValue(on ? M.t("\(seconds) saniye", "\(seconds) seconds") : M.t("Kapalı", "Off"))
        .popover(isPresented: $open, arrowEdge: .top) {
            CrossfadePanel(seconds: $seconds, changed: { app.engine.crossfadeChanged() }) { open = false }
        }
    }

    /// Off → 3 → 6 → 9 → 12 → off.
    static func step(after seconds: Int) -> Int {
        let choices = AudioSettings.crossfadeChoices
        guard let i = choices.firstIndex(of: seconds) else { return choices[1] }
        return choices[(i + 1) % choices.count]
    }
}

/// The crossfade panel: what it does, the lengths (the chosen one checked), and Turn Off
/// while it is on.
private struct CrossfadePanel: View {
    @Binding var seconds: Int
    let changed: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                CrossfadeGlyph()
                    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .frame(width: 15, height: 10)
                    .foregroundStyle(Color.brand)
                Text(M.t("Şarkılar arası geçiş", "Crossfade"))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 8)
            Text(status)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            Divider().padding(.vertical, 4)
            ForEach(AudioSettings.crossfadeChoices.filter { $0 > 0 }, id: \.self) { s in
                OutputRow(symbol: "timer", title: M.t("\(s) saniye", "\(s) seconds"), detail: nil,
                          selected: seconds == s) { choose(s) }
            }
            if seconds > 0 {
                Divider().padding(.vertical, 4)
                OutputRow(symbol: "xmark.circle", title: M.t("Geçişi kapat", "Turn off crossfade"), detail: nil,
                          selected: false) { choose(0) }
            }
        }
        .padding(10)
        .frame(width: 260)
    }

    private var status: String {
        seconds > 0
            ? M.t("Şarkılar \(seconds) saniye iç içe geçiyor. Aynı albümün art arda gelen şarkıları ve setler arasında geçiş yapılmaz.",
                  "Songs overlap for \(seconds) seconds. Consecutive songs of the same album and sets play without it.")
            : M.t("Bir şarkı biterken sonraki yavaşça açılır. Aynı albümün art arda gelen şarkıları ve setler arasında geçiş yapılmaz.",
                  "As a song ends, the next fades in. Consecutive songs of the same album and sets play without it.")
    }

    private func choose(_ s: Int) {
        withAnimation(.soft) { seconds = s }
        changed()
        close()
    }
}

/// The crossfade sign: one curve falling as the other rises, crossing in the middle.
struct CrossfadeGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.maxY),
                   control1: CGPoint(x: r.midX, y: r.minY), control2: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY),
                   control1: CGPoint(x: r.midX, y: r.maxY), control2: CGPoint(x: r.midX, y: r.minY))
        return p
    }
}
