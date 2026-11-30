//  NowPlaying.swift
//  잠금화면·CarPlay 재생 정보와 리모트 명령 (CarPlay entitlement 는 쓰지 않는다).
//  이전/다음 트랙 = 엔진 바꾸기.

import Foundation
import MediaPlayer

final class NowPlayingCenter {

    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?

    private var wired = false

    func wire() {
        guard !wired else { return }
        wired = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            self?.onPlay?(); return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.onPause?(); return .success
        }
        c.stopCommand.addTarget { [weak self] _ in
            self?.onPause?(); return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.onToggle(); return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            self?.onNext?(); return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            self?.onPrev?(); return .success
        }
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.stopCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.nextTrackCommand.isEnabled = true
        c.previousTrackCommand.isEnabled = true
    }

    private var playing = false

    private func onToggle() {
        if playing { onPause?() } else { onPlay?() }
    }

    func update(title: String, subtitle: String, playing: Bool) {
        self.playing = playing
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        info[MPMediaItemPropertyAlbumTitle] = "엔진 사운드"
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
