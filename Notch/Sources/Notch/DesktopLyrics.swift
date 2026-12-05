import AppKit
import SwiftUI

final class DesktopPlaybackWindow: NSPanel {
    var isDragging = false
    var dragFinished: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class DesktopLyricsHost: NSHostingView<DesktopLyricsView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct DesktopDragGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {}

    final class Grip: NSView {
        private var mouseStart = CGPoint.zero
        private var windowStart = CGPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            mouseStart = NSEvent.mouseLocation
            windowStart = window?.frame.origin ?? .zero
        }

        override func mouseDragged(with event: NSEvent) {
            guard let panel = window as? DesktopPlaybackWindow else { return }
            panel.isDragging = true
            let mouse = NSEvent.mouseLocation
            panel.setFrameOrigin(CGPoint(x: windowStart.x + mouse.x - mouseStart.x,
                                         y: windowStart.y + mouse.y - mouseStart.y))
        }

        override func mouseUp(with event: NSEvent) {
            guard let panel = window as? DesktopPlaybackWindow, panel.isDragging else { return }
            panel.isDragging = false
            panel.dragFinished?()
        }
    }
}

struct DesktopLyricsView: View {
    @ObservedObject var state: NotchState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let track = state.playback {
            GeometryReader { geometry in
                let size = geometry.size
                if size.width.isFinite, size.height.isFinite, size.width > 48, size.height > 0 {
                    player(track, size: size)
                }
            }
            .foregroundStyle(.white)
            .overlay {
                RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.14))
                    .allowsHitTesting(false)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func player(_ track: NowPlayingTrack, size: CGSize) -> some View {
        let stacked = state.desktopPlaybackStacked || size.width < 560 || size.width < size.height * 0.9
        let contentHeight = max(114, size.height - (state.skipMessage.isEmpty ? 112 : 132))
        let artworkSize = stacked
            ? min(size.width - 48, contentHeight * 0.42)
            : min(size.width * 0.37, contentHeight * 0.88)
        let lyricHeight = max(54, contentHeight - (stacked ? artworkSize + 62 : 46))
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 24))
        return VStack(spacing: 8) {
            DesktopDragGrip()
                .overlay {
                    Capsule().fill(.white.opacity(0.4)).frame(width: 32, height: 4)
                        .allowsHitTesting(false)
                }
                .frame(height: 14)
                .help("Drag to move or snap beside a window")
                .accessibilityHidden(true)
            layout {
                cover(track, size: artworkSize)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.headline).lineLimit(1)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    PlaybackLyrics(track: track, timeline: state.timeline, accent: state.accent,
                                   mode: state.lyricsPlaybackMode,
                                   viewportHeight: lyricHeight, lyricFontSize: min(34, max(18, size.width / 31)))
                        .id(track.id)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: stacked)
            PlaybackPillTimeline(timeline: state.timeline, accent: state.accent)
                .frame(maxWidth: .infinity)
            PlaybackTransportControls(playing: track.playing,
                                      busy: state.skippingTrack || state.changingPlayback,
                                      accent: state.accent, skip: state.skipTrack, toggle: state.togglePlayback)
            if !state.skipMessage.isEmpty {
                Text(state.skipMessage).font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(width: size.width, height: size.height)
        .background { backdrop(track.artwork, size: size) }
    }

    private func cover(_ track: NowPlayingTrack, size: CGFloat) -> some View {
        Group {
            if let image = track.artwork {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 44, weight: .light))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.09))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel("Album artwork for \(track.title)")
    }

    private func backdrop(_ artwork: NSImage?, size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 24)
            .fill(.black)
            .overlay {
                if let artwork, !reduceTransparency {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .scaleEffect(1.16)
                        .blur(radius: 32, opaque: true)
                        .overlay(.black.opacity(0.76))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
