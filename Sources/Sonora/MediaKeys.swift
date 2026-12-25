import AppKit
import MediaPlayer

/// Клавиши воспроизведения, наушники и Пункт управления macOS.
enum MediaKeys {
    enum Command { case toggle, play, pause, next, previous, seek(Double) }

    static func listen(_ send: @escaping (Command) -> Void) {
        let c = MPRemoteCommandCenter.shared()
        for (target, command) in [(c.togglePlayPauseCommand, Command.toggle), (c.playCommand, .play), (c.pauseCommand, .pause), (c.nextTrackCommand, .next), (c.previousTrackCommand, .previous)] {
            target.addTarget { _ in
                DispatchQueue.main.async { send(command) }
                return .success
            }
        }
        c.changePlaybackPositionCommand.addTarget { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            DispatchQueue.main.async { send(.seek(e.positionTime)) }
            return .success
        }
    }

    static func show(_ track: (title: String, artist: String, duration: Double, position: Double, speed: Double, cover: NSImage?)?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: t.position,
            MPNowPlayingInfoPropertyPlaybackRate: t.speed,
        ]
        if t.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = t.duration } else { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        if !t.artist.isEmpty { info[MPMediaItemPropertyArtist] = t.artist }
        if let cover = t.cover { info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover } }
        center.nowPlayingInfo = info
        center.playbackState = t.speed > 0 ? .playing : .paused
    }
}
