import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Speaks one sentence at a time. A new sentence never cuts the current one,
/// except an urgent one, which clears the queue. Old queued sentences are dropped.
///
/// kind: 'far' (early turn notice), 'turn', 'alert', 'info'.
/// mode: 'normal' (everything), 'less' (no early notices or chatter),
/// 'alerts' (warnings only), 'off' (no speech; a tone for warnings).
class Speaker {
  final _tts = FlutterTts();
  final _q = <(String, DateTime)>[];
  bool _busy = false;
  String mode = 'normal';
  bool chime = true, readAlerts = true;
  double _volume = 1, _rate = .5;
  String _voice = '';

  bool get enabled => mode != 'off';
  set enabled(bool v) => mode = v ? (mode == 'off' ? 'normal' : mode) : 'off';

  Future<void> init() async {
    try {
      await _tts.setLanguage('ar-SA');
      await _tts.setSpeechRate(_rate);
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}
  }

  Future<void> configure({required String mode, required double volume, required String rate, required bool chime, required bool readAlerts, required String voice}) async {
    this.mode = mode;
    this.chime = chime;
    this.readAlerts = readAlerts;
    final r = rate == 'slow' ? .38 : (rate == 'fast' ? .62 : .5);
    try {
      if (volume != _volume) await _tts.setVolume(volume);
      if (r != _rate) await _tts.setSpeechRate(r);
      if (voice != _voice) {
        if (voice.isEmpty) {
          await _tts.setLanguage('ar-SA');
        } else {
          final parts = voice.split('|');
          await _tts.setVoice({'name': parts.first, 'locale': parts.length > 1 ? parts[1] : 'ar-SA'});
        }
      }
    } catch (_) {}
    _volume = volume;
    _rate = r;
    _voice = voice;
  }

  /// Arabic voices on this phone, as 'name|locale'.
  Future<List<String>> arabicVoices() async {
    try {
      final vs = await _tts.getVoices;
      final out = <String>[];
      for (final v in (vs as List? ?? [])) {
        final m = Map<String, dynamic>.from(v as Map);
        final loc = '${m['locale'] ?? ''}';
        if (loc.toLowerCase().startsWith('ar')) out.add('${m['name']}|$loc');
      }
      out.sort();
      return out;
    } catch (_) {
      return [];
    }
  }

  void _tone() {
    if (!chime) return;
    SystemSound.play(SystemSoundType.alert);
    HapticFeedback.mediumImpact();
  }

  Future<void> say(String text, {bool urgent = false, String kind = 'turn', bool force = false}) async {
    if (!force) {
      if (kind == 'alert') {
        _tone();
        if (mode == 'off' || !readAlerts) return;
      } else {
        if (mode == 'off' || mode == 'alerts') return;
        if (mode == 'less' && (kind == 'far' || kind == 'info')) return;
      }
    }
    if (urgent) {
      _q.clear();
      if (_busy) {
        try {
          await _tts.stop();
        } catch (_) {}
        _busy = false;
      }
    }
    _q.add((text, DateTime.now()));
    if (!_busy) _pump();
  }

  Future<void> _pump() async {
    _busy = true;
    while (_q.isNotEmpty) {
      final (text, at) = _q.removeAt(0);
      if (DateTime.now().difference(at).inSeconds > 6) continue; // too old to be useful
      try {
        await _tts.speak(text).timeout(Duration(seconds: 4 + text.length ~/ 8));
      } catch (_) {}
      if (!_busy) return; // stopped by an urgent sentence
    }
    _busy = false;
  }

  Future<void> stop() async {
    _q.clear();
    _busy = false;
    try {
      await _tts.stop();
    } catch (_) {}
  }
}
