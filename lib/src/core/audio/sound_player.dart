export 'sound_player_io.dart'
    if (dart.library.html) 'sound_player_web.dart' show createSoundPlayer;

/// Cross-platform alert-sound player.
///
/// Web uses a native `HTMLAudioElement` because the `audioplayers` web backend
/// throws `MissingPluginException` on its global event channel, which breaks
/// `play()`. Mobile/desktop keep using `audioplayers`. Construct one with the
/// platform factory [createSoundPlayer] (exported above per platform).
abstract class SoundPlayer {
  /// Play [assetPath] — a path relative to `assets/` (e.g. `sounds/foo.wav`,
  /// the same form `audioplayers` `AssetSource` expects). When [loop] is true
  /// it repeats until [stop]. Plays at full volume. Stops any current playback
  /// first. May throw on web if no user gesture has unlocked audio yet.
  Future<void> play(String assetPath, {bool loop = false});

  /// Stop and reset playback.
  Future<void> stop();

  /// Release resources.
  Future<void> dispose();
}
