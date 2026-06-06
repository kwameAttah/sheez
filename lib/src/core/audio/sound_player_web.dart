import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'sound_player.dart';

/// Web [SoundPlayer] backed by a native `HTMLAudioElement`. Flutter web serves
/// bundled assets under `assets/<asset-key>`, and the asset key already starts
/// with `assets/` (from the pubspec path), so the URL is `assets/assets/...` —
/// the same path `audioplayers` computes internally.
class _WebSoundPlayer implements SoundPlayer {
  web.HTMLAudioElement? _audio;

  @override
  Future<void> play(String assetPath, {bool loop = false}) async {
    await stop();
    final audio = web.HTMLAudioElement()
      ..src = 'assets/assets/$assetPath'
      ..loop = loop
      ..volume = 1.0;
    _audio = audio;
    // Rejects if autoplay is blocked (no user gesture yet) — surfaced to the
    // caller, which decides how to handle it.
    await audio.play().toDart;
  }

  @override
  Future<void> stop() async {
    final audio = _audio;
    if (audio != null) {
      audio.pause();
      audio.currentTime = 0;
      _audio = null;
    }
  }

  @override
  Future<void> dispose() => stop();
}

SoundPlayer createSoundPlayer(String id) => _WebSoundPlayer();
