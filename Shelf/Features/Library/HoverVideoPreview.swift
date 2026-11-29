import AVFoundation
import AppKit
import SwiftUI

/// Lightweight, single-instance muted video hover preview for masonry tiles (Eagle-style).
/// Only starts playing after a short hover delay (350ms) and tears down immediately on exit,
/// keeping idle CPU at 0% and memory footprint minimal.
struct VideoHoverPreviewOverlay: View {
    let asset: Asset
    let isHovering: Bool

    @State private var player: AVPlayer?
    @State private var loopObserver: NSObjectProtocol?
    @State private var readyToShow = false

    var body: some View {
        Group {
            if let player, readyToShow {
                MutedHoverPlayerView(player: player)
                    .allowsHitTesting(false)
                    .transition(.opacity.animation(.easeInOut(duration: 0.16)))
            }
        }
        .task(id: isHovering) {
            guard isHovering, asset.kind == .video else {
                teardown()
                return
            }
            // Wait 350ms so casual cursor passes never spin up a video decoder.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let bookmark = asset.bookmark
            let path = asset.originalPath
            let url = await Task.detached(priority: .userInitiated) {
                BookmarkStore.resolveURL(bookmark, fallbackPath: path)
            }.value
            guard !Task.isCancelled, let url else { return }
            startPlayback(url: url)
        }
        .onDisappear { teardown() }
    }

    private func startPlayback(url: URL) {
        guard player == nil else { return }
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.isMuted = true
        avPlayer.actionAtItemEnd = .none

        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak avPlayer] _ in
            avPlayer?.seek(to: .zero)
            avPlayer?.play()
        }

        player = avPlayer
        avPlayer.play()
        readyToShow = true
    }

    private func teardown() {
        readyToShow = false
        if let obs = loopObserver {
            NotificationCenter.default.removeObserver(obs)
            loopObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

private struct MutedHoverPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ view: PlayerLayerNSView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }
}

private final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
