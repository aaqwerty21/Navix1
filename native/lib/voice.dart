import 'dart:async';
import 'package:flutter_tts/flutter_tts.dart';

/// Speaks one sentence at a time. A new sentence never cuts the current one,
/// except an urgent one, which clears the queue. Old queued sentences are dropped.
class Speaker {
  final _tts = FlutterTts();
  final _q = <(String, DateTime)>[];
  bool _busy = false;
  bool enabled = true;

  Future<void> init() async {
    try {
      await _tts.setLanguage('ar-SA');
      await _tts.setSpeechRate(0.5);
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}
  }

  Future<void> say(String text, {bool urgent = false}) async {
    if (!enabled) return;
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
