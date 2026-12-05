import AppKit
import SwiftUI

/// Song info, artwork and playback controls drawn inside the ring.
struct CenterView: View {
    @ObservedObject var model: NowPlayingModel

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            content(d: d)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(.easeInOut(duration: 0.25), value: model.hovering)
        .animation(.easeInOut(duration: 0.4), value: model.hasTrack)
    }

    @ViewBuilder
    private func content(d: CGFloat) -> some View {
        let showText = model.infoVisible
        let showControls = model.controlsVisible
        let art = model.artVisible ? model.artwork : nil
        let anything = model.hasTrack && (showText || showControls || art != nil)

        ZStack {
            if anything {
                if let art {
                    Image(nsImage: art)
                        .resizable()
                        .scaledToFill()
                        .frame(width: d, height: d)
                        .clipShape(Circle())
                        .opacity(showText || showControls ? 0.55 : 0.9)
                        .transition(.opacity)
                }
                if showText || showControls {
                    Circle().fill(.black.opacity(art == nil ? 0.35 : 0.3))
                }
                VStack(spacing: d * 0.035) {
                    if showText {
                        Text(model.title)
                            .font(.system(size: d * 0.085, weight: .semibold))
                            .lineLimit(1)
                        Text(model.artist)
                            .font(.system(size: d * 0.065))
                            .opacity(0.75)
                            .lineLimit(1)
                    }
                    if showControls {
                        controls(d: d)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 3)
                .frame(width: d * 0.74)
            } else if let problem = model.problem, model.wantsAnything {
                Text(problem)
                    .font(.system(size: max(9, d * 0.055)))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: d * 0.8)
            }
        }
        .frame(width: d, height: d)
        .contentShape(Circle())
        .modifier(WindowDrag())
    }

    @ViewBuilder
    private func controls(d: CGFloat) -> some View {
        VStack(spacing: d * 0.03) {
            HStack(spacing: d * 0.09) {
                button("backward.fill", size: d * 0.075, action: model.previous)
                button(model.isPlaying ? "pause.fill" : "play.fill", size: d * 0.12, action: model.playPause)
                button("forward.fill", size: d * 0.075, action: model.next)
            }
            progress(d: d)
        }
    }

    private func button(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: size * 1.5, height: size * 1.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func progress(d: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let pos = model.currentPosition(at: ctx.date)
            let frac = model.duration > 0 ? pos / model.duration : 0
            VStack(spacing: d * 0.012) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: g.size.width * frac)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { loc in
                        model.seek(to: max(0, min(1, loc.x / g.size.width)) * model.duration)
                    }
                }
                .frame(height: max(3, d * 0.018))
                HStack {
                    Text(Self.time(pos))
                    Spacer()
                    Text("-" + Self.time(max(0, model.duration - pos)))
                }
                .font(.system(size: max(8, d * 0.045)).monospacedDigit())
                .opacity(0.7)
            }
            .frame(width: d * 0.6)
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Lets the center area drag the window too (macOS 15+); on 14 drag by the ring itself.
private struct WindowDrag: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.gesture(WindowDragGesture())
        } else {
            content
        }
    }
}

final class CenterHostingView: NSHostingView<CenterView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Pass clicks through to the ring (for dragging) when nothing is shown in the middle.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let m = rootView.model
        guard m.hasTrack, m.infoVisible || m.controlsVisible || (m.artVisible && m.artwork != nil) else { return nil }
        return super.hitTest(point)
    }
}
