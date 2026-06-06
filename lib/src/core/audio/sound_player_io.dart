import 'package:audioplayers/audioplayers.dart';

import 'sound_player.dart';

/// Mobile/desktop [SoundPlayer] backed by `audioplayers`.
class _IoSoundPlayer implements SoundPlayer {
  _IoSoundPlayer(String id) : _player = AudioPlayer(playerId: id);

  final AudioPlayer _player;

  @override
  Future<void> play(String assetPath, {bool loop = false}) async {
    await _player
        .setReleaseMode(loop ? ReleaseMode.loop : ReleaseMode.release);
    await _player.setVolume(1.0);
    await _player.stop();
    await _player.play(AssetSource(assetPath));
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}

SoundPlayer createSoundPlayer(String id) => _IoSoundPlayer(id);
