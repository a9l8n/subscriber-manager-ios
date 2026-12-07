import 'package:audioplayers/audioplayers.dart';

/// أصوات مميزة لتأكيد العمليات: تجديد/تمديد، واصل (قبض)، دين.
class Sfx {
  Sfx._();
  static final AudioPlayer _player = AudioPlayer();

  static Future<void> renew() => _play('renew');
  static Future<void> paid() => _play('paid');
  static Future<void> debt() => _play('debt');

  static Future<void> _play(String name) async {
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/$name.wav'), volume: 1.0);
    } catch (_) {}
  }
}
