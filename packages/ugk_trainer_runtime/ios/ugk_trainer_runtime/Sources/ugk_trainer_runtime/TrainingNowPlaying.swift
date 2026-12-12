import Flutter
import MediaPlayer
import UIKit

/// Publishes the Flutter engine's clock and commands. The existing voice
/// output owns playback and deactivates the audio session after its last cue.
final class TrainingNowPlaying {
  private struct Segment {
    let revision: Int64
    let title: String
    let subtitle: String
    let duration: TimeInterval
    let artworkKey: String
    var elapsed: TimeInterval
    var paused: Bool
    var anchor = ProcessInfo.processInfo.systemUptime

    init?(_ args: [String: Any]) {
      guard let revision = args["revision"] as? NSNumber,
            let title = args["title"] as? String,
            let subtitle = args["text"] as? String,
            let duration = args["durationMs"] as? NSNumber,
            let position = args["positionMs"] as? NSNumber,
            let paused = args["paused"] as? Bool else { return nil }
      self.revision = revision.int64Value
      self.title = title
      self.subtitle = subtitle
      self.duration = max(0, duration.doubleValue / 1000)
      self.elapsed = min(self.duration, max(0, position.doubleValue / 1000))
      self.paused = paused
      artworkKey = args["artworkKey"] as? String ?? ""
    }

    mutating func setPaused(_ value: Bool) {
      guard value != paused else { return }
      let now = ProcessInfo.processInfo.systemUptime
      if !paused { elapsed = min(duration, elapsed + now - anchor) }
      anchor = now
      paused = value
    }
  }

  private let channel: FlutterMethodChannel
  private let info = MPNowPlayingInfoCenter.default()
  private let commands = MPRemoteCommandCenter.shared()
  private var session: Int64?
  private var segment: Segment?
  private var artwork: MPMediaItemArtwork?
  private var targets: [(command: MPRemoteCommand, token: Any)] = []
  private var previousEnabled: [(command: MPRemoteCommand, enabled: Bool)] = []

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let session = (args["session"] as? NSNumber)?.int64Value
    let playback = (args["playback"] as? [String: Any]).flatMap(Segment.init)
    switch call.method {
    case "start":
      guard let session else { result(false); return }
      if let current = self.session, session < current { result(false); return }
      guard args["mediaPlayback"] as? Bool == true, let playback else {
        stop()
        result(true)
        return
      }
      if self.session != session {
        stop()
        self.session = session
        registerCommands(for: session)
      }
      update(playback)
      result(true)
    case "setPlaybackState":
      guard session != nil, session == self.session else { result(false); return }
      if let playback {
        update(playback)
      } else if let paused = args["paused"] as? Bool, segment?.paused != paused {
        segment?.setPaused(paused)
        publish()
      }
      result(true)
    case "setArtwork":
      guard session != nil, session == self.session,
            let key = args["artworkKey"] as? String, key == segment?.artworkKey,
            let data = args["artwork"] as? FlutterStandardTypedData,
            let image = UIImage(data: data.data) else { result(false); return }
      artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      publish()
      result(true)
    case "stop":
      if session != nil, session == self.session { stop() }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func update(_ playback: Segment) {
    if let segment, playback.revision <= segment.revision { return }
    if playback.artworkKey != segment?.artworkKey { artwork = nil }
    segment = playback
    publish()
  }

  private func publish() {
    guard let segment else { return }
    let elapsed = segment.paused
      ? segment.elapsed
      : min(segment.duration, segment.elapsed + ProcessInfo.processInfo.systemUptime - segment.anchor)
    var properties: [String: Any] = [
      MPMediaItemPropertyTitle: segment.title,
      MPMediaItemPropertyArtist: segment.subtitle,
      MPMediaItemPropertyPlaybackDuration: segment.duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      MPNowPlayingInfoPropertyPlaybackRate: segment.paused ? 0.0 : 1.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
    ]
    properties[MPMediaItemPropertyArtwork] = artwork
    info.nowPlayingInfo = properties
  }

  private func registerCommands(for session: Int64) {
    let supported = [
      (commands.playCommand, "resume"),
      (commands.pauseCommand, "pause"),
      (commands.togglePlayPauseCommand, "toggle"),
      (commands.nextTrackCommand, "next"),
      (commands.previousTrackCommand, "previous"),
    ]
    let unsupported: [MPRemoteCommand] = [
      commands.stopCommand,
      commands.enableLanguageOptionCommand, commands.disableLanguageOptionCommand,
      commands.changePlaybackRateCommand, commands.changeRepeatModeCommand,
      commands.changeShuffleModeCommand, commands.skipForwardCommand, commands.skipBackwardCommand,
      commands.seekForwardCommand, commands.seekBackwardCommand, commands.changePlaybackPositionCommand,
      commands.ratingCommand, commands.likeCommand, commands.dislikeCommand, commands.bookmarkCommand,
    ]
    previousEnabled = (supported.map { $0.0 } + unsupported).map { ($0, $0.isEnabled) }
    unsupported.forEach { $0.isEnabled = false }
    for (command, name) in supported {
      command.isEnabled = true
      let token = command.addTarget { [weak self] _ in
        guard self != nil else { return .noSuchContent }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.session == session else { return }
          self.channel.invokeMethod("mediaControl", arguments: ["session": session, "command": name])
        }
        return .success
      }
      targets.append((command, token))
    }
  }

  func stop() {
    guard session != nil else { return }
    session = nil
    for (command, token) in targets { command.removeTarget(token) }
    for (command, enabled) in previousEnabled { command.isEnabled = enabled }
    targets.removeAll()
    previousEnabled.removeAll()
    segment = nil
    artwork = nil
    info.nowPlayingInfo = nil
  }
}
