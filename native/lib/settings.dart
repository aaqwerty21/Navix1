import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'main.dart';
import 'style.dart';
import 'update.dart';

// =====================================================================
// Settings store (same options as the web Navix settings)
// =====================================================================
class Cfg extends ChangeNotifier {
  static final Cfg i = Cfg._();
  Cfg._();
  SharedPreferences? _p;
  final _v = <String, Object>{};

  static const defaults = <String, Object>{
    // general
    'units': 'km',
    // map
    'theme': 'dark', 'mapStyle': 'standard', 'autoNight': false, 'satSrc': 'esri', 'mbKey': '', 'quality': 'high', 'threeD': false, 'northUp': false,
    // voice
    'voiceMode': 'normal', 'volume': 1.0, 'rate': 'normal', 'chime': true, 'readAlerts': true, 'voiceName': '', 'inLang': 'iq', 'voiceReport': true,
    // navigation
    'routePref': 'fastest', 'avoidTolls': true, 'avoidHighways': false, 'avoidUnpaved': true, 'avoidUturn': false, 'autoReroute': true, 'showAlts': true,
    // vehicle
    'vShape': 'arrow', 'vColor': 0xFF2F7BFF, 'vSize': 'm', 'vHome': false, 'vType': 'private', 'fuel': 'petrol',
    // alerts
    'aCams': true, 'aAccidents': true, 'aHazards': true, 'aEmergency': true, 'aLights': true, 'speedWarn': '0',
    // safety
    'sos': false, 'crash': true, 'fatigue': true, 'contacts': '[]',
    // profile
    'style': 'safe', 'trips': 0, 'km': 0.0, 'overs': 0, 'recent': '[]', 'tripLog': '[]',
    // notifications
    'autoUpdate': true, 'nUpdates': true, 'nCar': true, 'nTips': true, 'nNews': false,
  };

  void load(SharedPreferences p) {
    _p = p;
    for (final k in defaults.keys) {
      final raw = p.get('c.$k');
      if (raw == null) continue;
      final d = defaults[k];
      if (d is double && raw is int) {
        _v[k] = raw.toDouble();
      } else if (d.runtimeType == raw.runtimeType || (d is int && raw is int)) {
        _v[k] = raw;
      }
    }
    // older versions kept a few settings under other names
    if (p.get('c.theme') == null && p.getString('mapKind') != null) {
      final mk = p.getString('mapKind')!;
      _v['theme'] = mk == 'light' ? 'light' : 'dark';
      if (mk == 'satellite') _v['mapStyle'] = 'satellite';
      if (p.getBool('threeD') == true) _v['threeD'] = true;
      if (p.getBool('voice') == false) _v['voiceMode'] = 'off';
    }
    kMiles = g<String>('units') == 'mi';
    notifyListeners();
  }

  T g<T>(String k) {
    final v = _v[k] ?? defaults[k];
    if (T == double && v is int) return v.toDouble() as T;
    return v as T;
  }

  bool b(String k) => g<bool>(k);
  String s(String k) => g<String>(k);

  void set(String k, Object v) {
    _v[k] = v;
    final p = _p, key = 'c.$k';
    if (p != null) {
      if (v is bool) {
        p.setBool(key, v);
      } else if (v is int) {
        p.setInt(key, v);
      } else if (v is double) {
        p.setDouble(key, v);
      } else {
        p.setString(key, '$v');
      }
    }
    if (k == 'units') kMiles = v == 'mi';
    notifyListeners();
  }

  List<Map<String, dynamic>> list(String k) {
    try {
      return [for (final x in jsonDecode(s(k)) as List) Map<String, dynamic>.from(x as Map)];
    } catch (_) {
      return [];
    }
  }

  void setList(String k, List<Map<String, dynamic>> v) => set(k, jsonEncode(v));

  bool get isNight {
    final h = DateTime.now().hour;
    return h >= 18 || h < 6;
  }

  /// The map actually shown: dark | light | satellite | night
  String get mapKind {
    final st = s('mapStyle');
    if (st == 'satellite') return 'satellite';
    if (st == 'night' || (b('autoNight') && isNight)) return 'night';
    final th = s('theme');
    if (th == 'light' || (th == 'auto' && !isNight)) return 'light';
    return 'dark';
  }

  /// The app's look follows the theme only. The map style (satellite, safe night) is separate.
  bool get darkUi {
    final th = s('theme');
    return th == 'dark' || (th == 'auto' && isNight);
  }
  bool get threeD => b('threeD') && s('quality') != 'smooth';
  String get mapboxKey => s('satSrc') == 'mapbox' ? s('mbKey').trim() : '';
  String get vehicleKey => '${s('vShape')}|${g<int>('vColor')}|${s('vSize')}';
}

Cfg get cfg => Cfg.i;

// =====================================================================
// Offline maps by governorate
// =====================================================================
class Gov {
  final String id, name;
  final List<double> bb; // west, south, east, north
  final int mb;
  const Gov(this.id, this.name, this.bb, this.mb);
  bool contains(LatLng p) => p.longitude >= bb[0] && p.longitude <= bb[2] && p.latitude >= bb[1] && p.latitude <= bb[3];
}

const kGovs = [
  Gov('baghdad', 'بغداد', [43.95, 32.80, 44.85, 33.75], 100),
  Gov('basra', 'البصرة', [46.30, 29.06, 48.65, 31.40], 370),
  Gov('nineveh', 'نينوى', [41.15, 35.20, 44.20, 37.10], 240),
  Gov('erbil', 'أربيل', [43.30, 35.55, 45.10, 37.35], 200),
  Gov('sulaymaniyah', 'السليمانية', [44.65, 34.65, 46.40, 36.55], 200),
  Gov('duhok', 'دهوك', [42.30, 36.55, 44.30, 37.40], 110),
  Gov('halabja', 'حلبجة', [45.70, 35.00, 46.25, 35.40], 10),
  Gov('kirkuk', 'كركوك', [43.30, 34.85, 45.10, 35.95], 80),
  Gov('saladin', 'صلاح الدين', [42.95, 33.35, 44.95, 35.35], 160),
  Gov('diyala', 'ديالى', [44.25, 33.15, 46.20, 35.10], 150),
  Gov('anbar', 'الأنبار', [38.79, 30.95, 44.05, 34.70], 390),
  Gov('babil', 'بابل', [44.00, 32.10, 45.15, 33.10], 50),
  Gov('karbala', 'كربلاء', [42.95, 32.15, 44.40, 32.95], 50),
  Gov('najaf', 'النجف', [42.10, 29.10, 44.85, 32.35], 220),
  Gov('wasit', 'واسط', [44.40, 31.75, 46.70, 33.50], 160),
  Gov('qadisiyah', 'الديوانية', [44.40, 31.25, 45.75, 32.45], 60),
  Gov('maysan', 'ميسان', [46.30, 31.00, 47.95, 32.85], 120),
  Gov('dhiqar', 'ذي قار', [45.50, 30.45, 47.35, 32.05], 150),
  Gov('muthanna', 'المثنى', [43.50, 29.05, 46.50, 31.70], 300),
];

class OfflineMaps extends ChangeNotifier {
  static final OfflineMaps i = OfflineMaps._();
  OfflineMaps._();
  final regions = <String, OfflineRegion>{};
  final progress = <String, double>{};
  final failed = <String>{};
  bool loaded = false;

  Future<void> refresh() async {
    try {
      final rs = await getListOfRegions();
      regions.clear();
      for (final r in rs) {
        final g = r.metadata['gov'];
        if (g is String) regions[g] = r;
      }
    } catch (_) {}
    loaded = true;
    notifyListeners();
  }

  int get totalMb => regions.keys.fold(0, (s, id) => s + (kGovs.where((g) => g.id == id).firstOrNull?.mb ?? 0));
  String get summary => regions.isEmpty ? 'غير منزّلة' : '${regions.length} · $totalMb MB';

  Future<void> download(Gov g) async {
    if (progress.containsKey(g.id)) return;
    failed.remove(g.id);
    progress[g.id] = 0;
    notifyListeners();
    try {
      await setOfflineTileCountLimit(400000);
      final now = DateTime.now();
      await downloadOfflineRegion(
        OfflineRegionDefinition(
          bounds: LatLngBounds(southwest: LatLng(g.bb[1], g.bb[0]), northeast: LatLng(g.bb[3], g.bb[2])),
          mapStyleUrl: MapStyles.dark,
          minZoom: 6,
          maxZoom: 14,
        ),
        metadata: {'gov': g.id, 'at': '${now.year}/${now.month}/${now.day}'},
        onEvent: (e) {
          if (e is InProgress) {
            progress[g.id] = e.progress;
            notifyListeners();
          } else if (e is Success) {
            progress.remove(g.id);
            refresh();
          } else {
            progress.remove(g.id);
            failed.add(g.id);
            notifyListeners();
          }
        },
      );
    } catch (_) {
      progress.remove(g.id);
      failed.add(g.id);
      notifyListeners();
    }
  }

  Future<void> delete(Gov g) async {
    final r = regions[g.id];
    if (r == null) return;
    try {
      await deleteOfflineRegion(r.id);
    } catch (_) {}
    await refresh();
  }
}

// =====================================================================
// Vehicle look: drawn top-down, pointing up
// =====================================================================
const kShapes = [
  ('arrow', 'سهم'),
  ('dot', 'نقطة'),
  ('car', 'سيارة'),
  ('jeep', 'جيب'),
  ('pickup', 'بيكب'),
  ('taxi', 'تاكسي'),
  ('sport', 'رياضية'),
  ('bike', 'دراجة'),
  ('truck', 'شاحنة'),
];
const kColors = [0xFF2F7BFF, 0xFFF3F4F6, 0xFF0F172A, 0xFF9CA3AF, 0xFFDC2626, 0xFFFACC15, 0xFF16A34A, 0xFF7C3AED, 0xFFEA580C];

class VehiclePainter extends CustomPainter {
  final String shape;
  final Color color;
  const VehiclePainter(this.shape, this.color);

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 100, size.height / 100);
    final dark = Color.lerp(color, Colors.black, .38)!;
    final white = Paint()..color = Colors.white;
    switch (shape) {
      case 'arrow':
        final p = Path()
          ..moveTo(50, 8)
          ..lineTo(84, 88)
          ..lineTo(50, 70)
          ..lineTo(16, 88)
          ..close();
        c.drawPath(p.shift(const Offset(0, 3)), Paint()..color = const Color(0x55000000));
        c.drawPath(
            p,
            Paint()
              ..color = Colors.white
              ..style = PaintingStyle.stroke
              ..strokeWidth = 9
              ..strokeJoin = StrokeJoin.round);
        c.drawPath(p, Paint()..color = color);
        break;
      case 'dot':
        final t = Path()
          ..moveTo(50, 4)
          ..lineTo(62, 26)
          ..lineTo(38, 26)
          ..close();
        c.drawPath(t, Paint()..color = color);
        c.drawCircle(const Offset(50, 56), 30, white);
        c.drawCircle(const Offset(50, 56), 22, Paint()..color = color);
        break;
      case 'bike':
        c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(45, 6, 10, 88), const Radius.circular(5)), Paint()..color = const Color(0xFF111827));
        c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(28, 22, 44, 6), const Radius.circular(3)), Paint()..color = const Color(0xFF111827));
        c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(40, 30, 20, 34), const Radius.circular(9)), Paint()..color = color);
        c.drawCircle(const Offset(50, 46), 9, white);
        c.drawCircle(const Offset(50, 46), 6, Paint()..color = Color.lerp(color, Colors.white, .4)!);
        break;
      default:
        _car(c, dark);
    }
    c.restore();
  }

  void _car(Canvas c, Color dark) {
    final body = shape == 'taxi' ? const Color(0xFFFACC15) : color;
    final (w, h) = switch (shape) { 'jeep' => (42.0, 70.0), 'pickup' => (40.0, 80.0), 'truck' => (44.0, 88.0), 'sport' => (40.0, 72.0), _ => (38.0, 70.0) };
    final top = 50 - h / 2, l = 50 - w / 2;
    final r = RRect.fromRectAndRadius(Rect.fromLTWH(l, top, w, h), Radius.circular(shape == 'truck' ? 6 : w * .3));
    c.drawRRect(r.shift(const Offset(0, 3)), Paint()..color = const Color(0x55000000));
    c.drawRRect(r.inflate(3.5), Paint()..color = Colors.white);
    c.drawRRect(r, Paint()..color = body);
    final glass = Paint()..color = const Color(0xFFDCE8FF);
    final roof = Paint()..color = Color.lerp(body, Colors.black, .35)!;
    final line = Paint()
      ..color = Color.lerp(body, Colors.black, .5)!
      ..strokeWidth = 2;
    if (shape == 'truck') {
      c.drawRect(Rect.fromLTWH(l + 4, top + 6, w - 8, 8), glass);
      c.drawRect(Rect.fromLTWH(l, top + 22, w, h - 22), Paint()..color = Color.lerp(body, Colors.white, .35)!);
      for (var y = top + 34; y < top + h - 6; y += 14) {
        c.drawLine(Offset(l + 2, y), Offset(l + w - 2, y), line);
      }
    } else {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w * .12, top + h * .17, w * .76, h * .15), const Radius.circular(4)), glass);
      if (shape == 'pickup') {
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w * .14, top + h * .34, w * .72, h * .16), const Radius.circular(4)), roof);
        final bed = Rect.fromLTWH(l + w * .12, top + h * .56, w * .76, h * .38);
        c.drawRect(bed, Paint()..color = Color.lerp(body, Colors.black, .2)!);
        for (var k = 1; k < 4; k++) {
          c.drawLine(Offset(bed.left, bed.top + bed.height * k / 4), Offset(bed.right, bed.top + bed.height * k / 4), line);
        }
      } else {
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w * .14, top + h * .36, w * .72, h * .32), const Radius.circular(5)), roof);
        if (shape == 'jeep') {
          for (var k = 1; k < 4; k++) {
            final x = l + w * .14 + w * .72 * k / 4;
            c.drawLine(Offset(x, top + h * .39), Offset(x, top + h * .65), Paint()
              ..color = Color.lerp(body, Colors.white, .5)!
              ..strokeWidth = 2);
          }
        }
        if (shape == 'taxi') {
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w * .26, top + h * .46, w * .48, h * .1), const Radius.circular(2)), Paint()..color = const Color(0xFF111827));
        }
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w * .16, top + h * .72, w * .68, h * .1), const Radius.circular(3)), Paint()..color = const Color(0xCCDCE8FF));
      }
      if (shape == 'sport') {
        final st = Paint()..color = Colors.white.withValues(alpha: .85);
        c.drawRect(Rect.fromLTWH(46, top + 2, 3, h - 4), st);
        c.drawRect(Rect.fromLTWH(51, top + 2, 3, h - 4), st);
      }
    }
    // lights
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + 3, top + 1, 8, 4), const Radius.circular(2)), Paint()..color = const Color(0xFFFDE68A));
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w - 11, top + 1, 8, 4), const Radius.circular(2)), Paint()..color = const Color(0xFFFDE68A));
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + 3, top + h - 5, 9, 4), const Radius.circular(2)), Paint()..color = const Color(0xFFEF4444));
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + w - 12, top + h - 5, 9, 4), const Radius.circular(2)), Paint()..color = const Color(0xFFEF4444));
  }

  @override
  bool shouldRepaint(covariant VehiclePainter old) => old.shape != shape || old.color != color;
}

/// PNG of the chosen vehicle for the map. Bigger size = more pixels (icon size stays fixed).
Future<Uint8List> vehiclePng() async {
  final px = switch (cfg.s('vSize')) { 's' => 72.0, 'l' => 132.0, _ => 100.0 };
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  if (cfg.s('vShape') == 'arrow' || cfg.s('vShape') == 'dot') {
    c.drawCircle(Offset(px / 2, px / 2), px * .48, Paint()..color = Color(cfg.g<int>('vColor')).withValues(alpha: .22));
  }
  VehiclePainter(cfg.s('vShape'), Color(cfg.g<int>('vColor'))).paint(c, Size(px, px));
  final img = await rec.endRecording().toImage(px.toInt(), px.toInt());
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

// =====================================================================
// Building blocks that look like the web settings pages
// =====================================================================
class Sx {
  final Pal pal;
  Sx(this.pal);
  Color get cardColor => pal.dark ? const Color(0xFF171C29) : Colors.white;
  Color get line => pal.dark ? const Color(0x1AFFFFFF) : const Color(0xFFE2E8F0);
  Color get track => pal.dark ? const Color(0xFF141B2E) : const Color(0xFFEEF2F7);
  Color get chip => pal.dark ? const Color(0xFF2A3556) : Colors.white;

  Widget label(String t) => Padding(padding: const EdgeInsets.fromLTRB(8, 22, 8, 10), child: Text(t, style: TextStyle(color: pal.muted, fontSize: 15, fontWeight: FontWeight.w600)));

  Widget card(List<Widget> rows) {
    final kids = <Widget>[];
    for (var k = 0; k < rows.length; k++) {
      if (k > 0) kids.add(Divider(height: 1, thickness: 1, color: line));
      kids.add(rows[k]);
    }
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: cardColor, borderRadius: BorderRadius.circular(22), border: Border.all(color: line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: kids),
    );
  }

  Widget _texts(String t, String? sub) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(t, style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w500)),
        if (sub != null) Padding(padding: const EdgeInsets.only(top: 3), child: Text(sub, style: TextStyle(color: pal.muted, fontSize: 14))),
      ]);

  Widget toggle(String t, String k, {String? sub, ValueChanged<bool>? after}) => InkWell(
        onTap: () {
          cfg.set(k, !cfg.b(k));
          after?.call(cfg.b(k));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(children: [
            Expanded(child: _texts(t, sub)),
            CupertinoSwitch(
              value: cfg.b(k),
              activeTrackColor: const Color(0xFF22C55E),
              onChanged: (v) {
                cfg.set(k, v);
                after?.call(v);
              },
            ),
          ]),
        ),
      );

  Widget check(String t, bool on, VoidCallback tap, {String? sub}) => InkWell(
        onTap: tap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(children: [
            Expanded(child: _texts(t, sub)),
            if (on) Icon(Icons.check, color: pal.accent, size: 26),
          ]),
        ),
      );

  Widget choice(String k, List<(String, String, String?)> opts, {ValueChanged<String>? after}) => card([
        for (final o in opts)
          check(o.$2, cfg.s(k) == o.$1, () {
            cfg.set(k, o.$1);
            after?.call(o.$1);
          }, sub: o.$3),
      ]);

  Widget seg(List<(String, String)> opts, String value, ValueChanged<String> on) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: track, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          for (final o in opts)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => on(o.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 46,
                  decoration: BoxDecoration(color: value == o.$1 ? chip : Colors.transparent, borderRadius: BorderRadius.circular(13)),
                  child: Center(
                      child: Text(o.$2,
                          style: TextStyle(fontSize: 16, color: value == o.$1 ? pal.text : pal.muted, fontWeight: value == o.$1 ? FontWeight.w800 : FontWeight.w500))),
                ),
              ),
            ),
        ]),
      );

  Widget segRow(String t, String k, List<(String, String)> opts, {String? note, ValueChanged<String>? after}) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (t.isNotEmpty) Text(t, style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w500)),
          if (t.isNotEmpty) const SizedBox(height: 12),
          seg(opts, cfg.s(k), (v) {
            cfg.set(k, v);
            after?.call(v);
          }),
          if (note != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(note, style: TextStyle(color: pal.muted, fontSize: 13.5))),
        ]),
      );

  Widget note(String t) => Padding(padding: const EdgeInsets.fromLTRB(18, 16, 18, 16), child: Text(t, style: TextStyle(color: pal.muted, fontSize: 14.5)));

  Widget action(String t, VoidCallback tap, {Color? color}) => InkWell(
        onTap: tap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Center(child: Text(t, style: TextStyle(color: color ?? pal.accent, fontSize: 18, fontWeight: FontWeight.w700))),
        ),
      );

  Widget nav(String emoji, Color bg, String t, String value, VoidCallback tap) => InkWell(
        onTap: tap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
                child: Center(child: Text(emoji, style: const TextStyle(fontSize: 22)))),
            const SizedBox(width: 14),
            Expanded(child: Text(t, style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w500))),
            Text(value, textDirection: TextDirection.rtl, style: TextStyle(color: pal.muted, fontSize: 15)),
            const SizedBox(width: 10),
            Icon(Icons.chevron_left, color: pal.muted, size: 20),
          ]),
        ),
      );
}

/// A settings page with the round back button and centred title.
class SPage extends StatelessWidget {
  final String title;
  final List<Widget> Function(Sx sx) build_;
  const SPage(this.title, this.build_, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([cfg, OfflineMaps.i]),
        builder: (context, _) {
          final pal = Pal(cfg.darkUi), sx = Sx(pal);
          return Scaffold(
            backgroundColor: pal.bg,
            body: SafeArea(
              bottom: false,
              child: Column(children: [
                SizedBox(
                  height: 76,
                  child: Stack(children: [
                    Center(child: Text(title, style: TextStyle(color: pal.text, fontSize: 21, fontWeight: FontWeight.w800))),
                    PositionedDirectional(
                      start: 14,
                      top: 12,
                      child: Material(
                        color: pal.dark ? const Color(0xFF1A2236) : const Color(0xFFE2E8F0),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => Navigator.of(context).maybePop(),
                          child: SizedBox(width: 50, height: 50, child: Icon(Icons.chevron_right, color: pal.text, semanticLabel: 'رجوع')),
                        ),
                      ),
                    ),
                  ]),
                ),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(14, 4, 14, MediaQuery.of(context).padding.bottom + 30),
                    children: build_(sx),
                  ),
                ),
              ]),
            ),
          );
        },
      );
}

void _go(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

const _routeLabels = {'fastest': 'الأسرع', 'shortest': 'الأقصر', 'safest': 'الأكثر أماناً'};
const _voiceLabels = {'normal': 'عادي', 'less': 'أقل كلام', 'alerts': 'التنبيهات فقط', 'off': 'إيقاف'};
const _styleLabels = {'fast': 'سريع', 'safe': 'آمن', 'comfort': 'مريح', 'eco': 'اقتصادي'};
const _typeLabels = {'private': 'سيارة خاصة', 'taxi': 'تاكسي', 'truck': 'شاحنة', 'moto': 'دراجة نارية'};
String _kindLabel() => {'dark': 'داكن', 'light': 'فاتح', 'satellite': 'قمر صناعي', 'night': 'ليل آمن'}[cfg.mapKind] ?? '';

void setDrivingStyle(String v) {
  cfg.set('style', v);
  cfg.set('routePref', switch (v) { 'safe' => 'safest', 'eco' => 'shortest', _ => 'fastest' });
}

// =====================================================================
// Settings index
// =====================================================================
class SettingsPage extends StatelessWidget {
  final ShellState shell;
  const SettingsPage(this.shell, {super.key});

  @override
  Widget build(BuildContext context) => SPage('الإعدادات', (sx) {
        int on(List<String> ks) => ks.where(cfg.b).length;
        return [
          sx.card([
            sx.nav('⚙️', const Color(0xFF64748B), 'عام', 'العربية · ${cfg.s('units') == 'mi' ? 'ميل' : 'كم'}', () => _go(context, const GeneralPage())),
            sx.nav('🗺️', const Color(0xFF16A34A), 'عرض الخريطة', '${cfg.threeD ? '3D' : '2D'} · ${_kindLabel()}', () => _go(context, const MapViewPage())),
            sx.nav('📥', const Color(0xFF059669), 'خرائط بدون إنترنت', OfflineMaps.i.summary, () => _go(context, OfflinePage(shell))),
            sx.nav('🔊', const Color(0xFF0284C7), 'الأصوات والإرشاد', _voiceLabels[cfg.s('voiceMode')] ?? '', () => _go(context, VoicePage(shell))),
          ]),
          sx.label('تفضيلات القيادة'),
          sx.card([
            sx.nav('🧭', const Color(0xFF2563EB), 'الملاحة والمسارات', _routeLabels[cfg.s('routePref')] ?? '', () => _go(context, const NavPrefsPage())),
            sx.nav('🚘', const Color(0xFF2563EB), 'شكل المركبة', kShapes.firstWhere((x) => x.$1 == cfg.s('vShape'), orElse: () => kShapes.first).$2,
                () => _go(context, const VehicleLookPage())),
            sx.nav('🚗', const Color(0xFF0D9488), 'تفاصيل المركبة', _typeLabels[cfg.s('vType')] ?? '', () => _go(context, const VehicleDetailsPage())),
            sx.nav('⚠️', const Color(0xFFEA580C), 'التنبيهات والتحذيرات', '${on(['aCams', 'aAccidents', 'aHazards', 'aEmergency', 'aLights'])}/5',
                () => _go(context, const AlertsPage())),
            sx.nav('🛡️', const Color(0xFFDC2626), 'السلامة', '${on(['sos', 'crash', 'fatigue'])}/3', () => _go(context, const SafetyPage())),
            sx.nav('⚡', const Color(0xFF7C3AED), 'أسلوب القيادة', _styleLabels[cfg.s('style')] ?? '', () => _go(context, const StylePage())),
          ]),
          sx.label('الحساب'),
          sx.card([
            FutureBuilder<LocationPermission>(
              future: Geolocator.checkPermission(),
              builder: (_, s) {
                final ok = s.data == LocationPermission.always || s.data == LocationPermission.whileInUse;
                return sx.nav('🔒', const Color(0xFF475569), 'الخصوصية والصلاحيات', s.hasData ? (ok ? 'مسموح' : 'غير مسموح') : '', () => _go(context, const PrivacyPage()));
              },
            ),
            sx.nav('🔔', const Color(0xFFDB2777), 'الإشعارات', '${on(['nUpdates', 'nCar', 'nTips', 'nNews'])}/4', () => _go(context, const NotificationsPage())),
            sx.action('المساعدة والإبلاغ عن مشكلة', () => showHelp(context, shell)),
            sx.nav('ℹ️', const Color(0xFF4F46E5), 'حول Navix', 'v$kVersion', () => _go(context, AboutPage(shell))),
          ]),
        ];
      });
}

// =====================================================================
// Pages
// =====================================================================
class GeneralPage extends StatelessWidget {
  const GeneralPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('عام', (sx) => [
        sx.label('اللغة'),
        sx.card([sx.check('العربية', true, () {}, sub: 'لغة التطبيق والإرشاد الصوتي')]),
        sx.label('الوحدات'),
        sx.card([sx.segRow('', 'units', const [('km', 'كيلومتر'), ('mi', 'ميل')])]),
        sx.label('التحديثات'),
        sx.card([sx.toggle('التحديث التلقائي', 'autoUpdate', sub: 'ينزّل النسخة الجديدة وحده ويفتح التثبيت')]),
      ]);
}

class _MapPreview extends CustomPainter {
  final bool dark, sat, night;
  const _MapPreview(this.dark, this.sat, this.night);
  @override
  void paint(Canvas c, Size s) {
    final bg = sat ? const Color(0xFF3B4A2F) : (dark ? const Color(0xFF1A2038) : const Color(0xFFE8ECF2));
    c.drawRect(Offset.zero & s, Paint()..color = bg);
    final block = Paint()..color = sat ? const Color(0xFF55603F) : (dark ? const Color(0xFF232B47) : const Color(0xFFD5DBE5));
    for (var x = -20.0; x < s.width; x += 150) {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 10, 120, 30), const Radius.circular(6)), block);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x + 30, s.height * .62, 110, 60), const Radius.circular(6)), block);
    }
    final road = Paint()
      ..color = night ? const Color(0xFFF5C46B) : (dark ? const Color(0xFF2E3858) : Colors.white)
      ..strokeWidth = 22;
    c.drawLine(Offset(0, s.height * .4), Offset(s.width, s.height * .4), road);
    c.drawLine(Offset(s.width * .3, s.height), Offset(s.width * .36, s.height * .4), road);
    final glow = Paint()
      ..color = const Color(0x5500E5FF)
      ..strokeWidth = 22
      ..strokeCap = StrokeCap.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
    final route = Paint()
      ..color = const Color(0xFF00E5FF)
      ..strokeWidth = 11
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final p = Path()
      ..moveTo(s.width * .3, s.height + 10)
      ..lineTo(s.width * .36, s.height * .4)
      ..lineTo(s.width + 10, s.height * .4);
    c.drawPath(p, glow..style = PaintingStyle.stroke);
    c.drawPath(p, route);
    // speed sign
    c.drawCircle(Offset(s.width * .09, s.height * .2), 24, Paint()..color = const Color(0xFFDC2626));
    c.drawCircle(Offset(s.width * .09, s.height * .2), 17, Paint()..color = Colors.white);
    final tp = TextPainter(text: const TextSpan(text: '70', style: TextStyle(color: Color(0xFF111111), fontWeight: FontWeight.w900, fontSize: 16)), textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(c, Offset(s.width * .09 - tp.width / 2, s.height * .2 - tp.height / 2));
    // lights
    for (final x in [s.width * .42, s.width * .86]) {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, s.height * .52, 22, 48), const Radius.circular(7)), Paint()..color = const Color(0xFF111827));
      for (final (col, dy) in [(const Color(0xFFEF4444), 10.0), (const Color(0xFFF59E0B), 24.0), (const Color(0xFF22C55E), 38.0)]) {
        c.drawCircle(Offset(x + 11, s.height * .52 + dy), 5, Paint()..color = col);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MapPreview o) => o.dark != dark || o.sat != sat || o.night != night;
}

class MapViewPage extends StatefulWidget {
  const MapViewPage({super.key});
  @override
  State<MapViewPage> createState() => _MapViewPageState();
}

class _MapViewPageState extends State<MapViewPage> {
  late final key = TextEditingController(text: cfg.s('mbKey'));
  @override
  void dispose() {
    key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SPage('عرض الخريطة', (sx) {
        final k = cfg.mapKind;
        return [
          ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: SizedBox(
              height: 170,
              child: Stack(children: [
                Positioned.fill(child: CustomPaint(painter: _MapPreview(k != 'light', k == 'satellite', k == 'night'))),
                PositionedDirectional(
                  top: 10,
                  start: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: const Color(0xE60F1526), borderRadius: BorderRadius.circular(12)),
                    child: Text('${cfg.threeD ? '3D' : '2D'} · ${_kindLabel()}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ),
          ),
          sx.label('المظهر'),
          sx.card([
            sx.segRow('الثيم', 'theme', const [('dark', 'داكن'), ('auto', 'تلقائي'), ('light', 'فاتح')]),
            sx.segRow('نمط الخريطة', 'mapStyle', const [('standard', 'قياسي'), ('satellite', 'قمر صناعي'), ('night', 'ليل آمن')]),
            sx.toggle('الليل الآمن تلقائياً', 'autoNight', sub: 'بعد الغروب تتحول الخريطة لنمط الليل الآمن'),
          ]),
          sx.label('صور القمر الصناعي'),
          sx.card([
            sx.note('Esri مجاني وما يحتاج شي، بس صوره بالعراق قديمة بأماكن كثيرة. Mapbox صوره أحدث وأوضح، ويحتاج مفتاح مجاني.'),
            sx.segRow('', 'satSrc', const [('esri', 'Esri'), ('mapbox', 'Mapbox')]),
            if (cfg.s('satSrc') == 'mapbox')
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: key,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(color: sx.pal.text),
                      decoration: InputDecoration(
                          hintText: 'pk.…', filled: true, fillColor: sx.track, border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      final v = key.text.trim();
                      if (v.isNotEmpty && !v.startsWith('pk.')) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('المفتاح لازم يبدي بـ pk.')));
                        return;
                      }
                      cfg.set('mbKey', v);
                      FocusScope.of(context).unfocus();
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('انحفظ المفتاح ✓')));
                    },
                    child: const Text('حفظ'),
                  ),
                ]),
              ),
          ]),
          sx.label('الأداء'),
          sx.card([
            sx.segRow('جودة الخريطة', 'quality', const [('smooth', 'سلسة'), ('balanced', 'متوازنة'), ('high', 'عالية')],
                note: '«سلسة» أسرع على الأجهزة الضعيفة والتابلت: تطفي البنايات المجسمة. «عالية» أوضح بس أثقل.'),
          ]),
          sx.label('طريقة عرض الخريطة'),
          sx.card([
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('المنظور', style: TextStyle(color: sx.pal.text, fontSize: 17, fontWeight: FontWeight.w500)),
                const SizedBox(height: 12),
                sx.seg(const [('2d', '2D مسطحة'), ('3d', '3D مجسمة')], cfg.b('threeD') ? '3d' : '2d', (v) => cfg.set('threeD', v == '3d')),
              ]),
            ),
            sx.toggle('الشمال دائماً للأعلى', 'northUp', sub: 'بدل ما تدور الخريطة باتجاه سيرك'),
          ]),
        ];
      });
}

class OfflinePage extends StatefulWidget {
  final ShellState shell;
  const OfflinePage(this.shell, {super.key});
  @override
  State<OfflinePage> createState() => _OfflinePageState();
}

class _OfflinePageState extends State<OfflinePage> {
  @override
  void initState() {
    super.initState();
    OfflineMaps.i.refresh();
  }

  @override
  Widget build(BuildContext context) => SPage('خرائط بدون إنترنت', (sx) {
        final om = OfflineMaps.i, me = widget.shell.me;
        final govs = [...kGovs];
        int rank(Gov g) => om.regions.containsKey(g.id) ? 0 : (me != null && g.contains(me) ? 1 : 2);
        govs.sort((a, b) => rank(a).compareTo(rank(b)));
        Widget pill(String t, Color c, VoidCallback? tap) => Material(
              color: sx.pal.dark ? const Color(0xFF101A30) : const Color(0xFFEEF2F7),
              shape: StadiumBorder(side: BorderSide(color: sx.line)),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: tap,
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10), child: Text(t, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 15))),
              ),
            );
        return [
          sx.card([
            sx.note('نزّل محافظة كاملة حتى تشتغل الخريطة بيها بدون إنترنت. الخريطة هم تنحفظ وحدها للأماكن اللي تمر بيها.'),
            for (final g in govs)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        if (om.regions.containsKey(g.id)) const Text('✅ '),
                        Text(g.name, style: TextStyle(color: sx.pal.text, fontSize: 18, fontWeight: FontWeight.w800)),
                        if (me != null && g.contains(me))
                          Container(
                            margin: const EdgeInsetsDirectional.only(start: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(color: sx.pal.accent.withValues(alpha: .15), borderRadius: BorderRadius.circular(10)),
                            child: Text('محافظتك', style: TextStyle(color: sx.pal.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                          ),
                      ]),
                      Text(
                          om.regions.containsKey(g.id)
                              ? '${g.mb} MB · ${om.regions[g.id]!.metadata['at'] ?? ''}'
                              : (om.failed.contains(g.id) ? 'فشل التنزيل، جرّب مرة ثانية' : 'تقريباً ${g.mb} MB'),
                          style: TextStyle(color: om.failed.contains(g.id) ? const Color(0xFFEF4444) : sx.pal.muted, fontSize: 14)),
                    ]),
                  ),
                  if (om.progress.containsKey(g.id))
                    Column(children: [
                      SizedBox(width: 34, height: 34, child: CircularProgressIndicator(value: (om.progress[g.id]! / 100).clamp(0.0, 1.0), strokeWidth: 3.5)),
                      const SizedBox(height: 4),
                      Text('${om.progress[g.id]!.round()}%', style: TextStyle(color: sx.pal.muted, fontSize: 12)),
                    ])
                  else if (om.regions.containsKey(g.id))
                    pill('حذف', const Color(0xFFEF4444), () => om.delete(g))
                  else
                    pill('📥 تنزيل', sx.pal.accent, om.progress.isNotEmpty ? null : () => om.download(g)),
                ]),
              ),
          ]),
        ];
      });
}

class VoicePage extends StatefulWidget {
  final ShellState shell;
  const VoicePage(this.shell, {super.key});
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  List<String> voices = [];
  @override
  void initState() {
    super.initState();
    widget.shell.speaker.arabicVoices().then((v) {
      if (mounted) setState(() => voices = v);
    });
  }

  @override
  Widget build(BuildContext context) => SPage('الأصوات والإرشاد', (sx) {
        final cur = cfg.s('voiceName');
        return [
          sx.label('الصوت الحالي'),
          sx.card([
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('الصوت المستخدم: ${cur.isEmpty ? 'صوت الجهاز (العربية)' : cur.split('|').first}', style: TextStyle(color: sx.pal.muted, fontSize: 14)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(color: sx.track, borderRadius: BorderRadius.circular(14), border: Border.all(color: sx.line)),
                  child: DropdownButton<String>(
                    value: voices.contains(cur) ? cur : '',
                    isExpanded: true,
                    underline: const SizedBox(),
                    dropdownColor: sx.cardColor,
                    style: TextStyle(color: sx.pal.text, fontSize: 16),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('اختيار تلقائي (أفضل صوت عربي)')),
                      for (final v in voices) DropdownMenuItem(value: v, child: Text('${v.split('|').first} (${v.split('|').last})', overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => cfg.set('voiceName', v ?? ''),
                  ),
                ),
                if (voices.isEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('ما لگيت أصوات عربية إضافية بجهازك', style: TextStyle(color: sx.pal.muted, fontSize: 12.5))),
              ]),
            ),
          ]),
          sx.label('الإرشادات الصوتية'),
          sx.choice('voiceMode', const [
            ('normal', 'عادي', 'كل التعليمات والتنبيهات'),
            ('less', 'أقل كلام', 'التعليمات القريبة من المنعطف فقط'),
            ('alerts', 'التنبيهات فقط', 'بدون تعليمات المنعطفات'),
            ('off', 'إيقاف', 'نغمات فقط بدون كلام'),
          ]),
          sx.label('الصوت'),
          sx.card([
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 6),
              child: Column(children: [
                Row(children: [
                  Expanded(child: Text('حجم صوت التوجيه', style: TextStyle(color: sx.pal.text, fontSize: 17))),
                  Text('${(cfg.g<double>('volume') * 100).round()}%', textDirection: TextDirection.ltr, style: TextStyle(color: sx.pal.text, fontSize: 16)),
                ]),
                Slider(
                  value: cfg.g<double>('volume'),
                  min: .2,
                  max: 1,
                  divisions: 8,
                  activeColor: const Color(0xFF00E5FF),
                  onChanged: (v) => cfg.set('volume', v),
                ),
              ]),
            ),
            sx.segRow('سرعة الكلام', 'rate', const [('slow', 'بطيء'), ('normal', 'عادي'), ('fast', 'سريع')]),
            sx.toggle('نغمة قبل التنبيهات', 'chime'),
            sx.toggle('قراءة التنبيهات بالصوت', 'readAlerts'),
            sx.action('جرّب الصوت', () => widget.shell.speaker.say('بعد مئتين متر، انعطف يميناً', urgent: true, force: true)),
          ]),
          sx.label('الأوامر الصوتية'),
          sx.card([
            sx.segRow('لغة الإدخال الصوتي', 'inLang', const [('iq', 'عراقي'), ('fus', 'فصحى'), ('en', 'English')]),
            sx.toggle('التبليغ الصوتي', 'voiceReport', sub: 'دوس أيقونة التبليغ وگول نوع البلاغ'),
          ]),
        ];
      });
}

class NavPrefsPage extends StatelessWidget {
  const NavPrefsPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('الملاحة والمسارات', (sx) => [
        sx.label('نوع المسار المفضل'),
        sx.choice('routePref', const [
          ('fastest', 'الأسرع', 'أقل وقت حسب الزحمة الحالية'),
          ('shortest', 'الأقصر', 'أقل مسافة وأقل وقود'),
          ('safest', 'الأكثر أماناً', 'طرق مضاءة وتقاطعات أقل'),
        ]),
        sx.label('تجنب'),
        sx.card([
          sx.toggle('تجنب الرسوم', 'avoidTolls'),
          sx.toggle('تجنب الطرق السريعة', 'avoidHighways'),
          sx.toggle('تجنب الطرق الترابية', 'avoidUnpaved'),
          sx.toggle('تجنب الاستدارة (U-turn)', 'avoidUturn'),
        ]),
        const SizedBox(height: 22),
        sx.card([
          sx.toggle('إعادة التوجيه التلقائي', 'autoReroute', sub: 'تغيير المسار تلقائياً من تطلع عنه'),
          sx.toggle('عرض مسارات بديلة', 'showAlts', sub: 'إظهار 3 مسارات قبل بدء الرحلة'),
        ]),
      ]);
}

class VehicleLookPage extends StatelessWidget {
  const VehicleLookPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('شكل المركبة', (sx) {
        final col = Color(cfg.g<int>('vColor')), shape = cfg.s('vShape');
        final big = switch (cfg.s('vSize')) { 's' => 74.0, 'l' => 124.0, _ => 98.0 };
        return [
          sx.card([
            Container(
              height: 210,
              decoration: const BoxDecoration(gradient: RadialGradient(colors: [Color(0xFF16254A), Color(0xFF0A0F1E)], radius: 1.1, center: Alignment(0, .6))),
              child: Stack(alignment: Alignment.center, children: [
                Container(
                    width: 116,
                    decoration: BoxDecoration(
                        color: const Color(0xFF1E2230), border: Border.symmetric(vertical: BorderSide(color: Colors.white.withValues(alpha: .25), width: 2)))),
                Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  for (var k = 0; k < 4; k++) Container(width: 4, height: 18, color: Colors.white.withValues(alpha: .8)),
                ]),
                Container(width: 140, height: 140, decoration: BoxDecoration(shape: BoxShape.circle, color: col.withValues(alpha: .18))),
                SizedBox(width: big, height: big, child: CustomPaint(painter: VehiclePainter(shape, col))),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('الشكل', style: TextStyle(color: sx.pal.text, fontSize: 17)),
                const SizedBox(height: 12),
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.15,
                  children: [
                    for (final (id, name) in kShapes)
                      Material(
                        color: shape == id ? sx.pal.accent.withValues(alpha: .10) : (sx.pal.dark ? const Color(0xFF232836) : const Color(0xFFEEF2F7)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18), side: BorderSide(color: shape == id ? sx.pal.accent : Colors.transparent, width: 2)),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => cfg.set('vShape', id),
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            SizedBox(width: 50, height: 50, child: CustomPaint(painter: VehiclePainter(id, col))),
                            const SizedBox(height: 6),
                            Text(name, style: TextStyle(color: sx.pal.text, fontWeight: FontWeight.w700)),
                          ]),
                        ),
                      ),
                  ],
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('اللون', style: TextStyle(color: sx.pal.text, fontSize: 17)),
                const SizedBox(height: 12),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  for (final c in kColors)
                    GestureDetector(
                      onTap: () => cfg.set('vColor', c),
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(c),
                          border: Border.all(color: cfg.g<int>('vColor') == c ? sx.pal.accent : Colors.white24, width: cfg.g<int>('vColor') == c ? 3.5 : 1.5),
                        ),
                      ),
                    ),
                ]),
              ]),
            ),
            sx.segRow('الحجم', 'vSize', const [('s', 'صغير'), ('m', 'وسط'), ('l', 'كبير')]),
            sx.toggle('المركبة بالشاشة الرئيسية', 'vHome', sub: 'تبين مركبتك بدل النقطة الزرقاء'),
          ]),
        ];
      });
}

class VehicleDetailsPage extends StatelessWidget {
  const VehicleDetailsPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('تفاصيل المركبة', (sx) => [
        sx.label('نوع المركبة'),
        sx.choice('vType', const [('private', 'سيارة خاصة', null), ('taxi', 'تاكسي', null), ('truck', 'شاحنة', null), ('moto', 'دراجة نارية', null)]),
        sx.label('الوقود'),
        sx.card([sx.segRow('', 'fuel', const [('petrol', 'بنزين'), ('diesel', 'ديزل'), ('gas', 'غاز'), ('ev', 'كهرباء')])]),
      ]);
}

class AlertsPage extends StatelessWidget {
  const AlertsPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('التنبيهات والتحذيرات', (sx) => [
        sx.label('على الطريق'),
        sx.card([
          sx.toggle('كاميرات السرعة', 'aCams'),
          sx.toggle('الحوادث', 'aAccidents'),
          sx.toggle('الحفر والمخاطر', 'aHazards'),
          sx.toggle('مركبات الطوارئ', 'aEmergency'),
          sx.toggle('الإشارات الضوئية', 'aLights', sub: 'تبين الإشارات على المسار'),
        ]),
        sx.label('تحذير السرعة'),
        sx.choice('speedWarn', const [('0', 'عند تجاوز الحد', null), ('5', 'عند تجاوز الحد بـ 5', null), ('10', 'عند تجاوز الحد بـ 10', null), ('off', 'إيقاف', null)]),
      ]);
}

class SafetyPage extends StatelessWidget {
  const SafetyPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('السلامة', (sx) => [
        sx.card([
          sx.toggle('SOS تلقائي عند الحوادث', 'sos', sub: 'مطفأ افتراضياً · يسأل "هل أنت بخير؟" أولاً'),
          sx.toggle('كشف الحوادث', 'crash', sub: 'يستخدم حساسات الموبايل لكشف الاصطدام القوي'),
          sx.toggle('تنبيه التعب', 'fatigue', sub: 'تذكير بالاستراحة بعد ساعتين قيادة'),
        ]),
        const SizedBox(height: 22),
        sx.card([sx.action('جهات اتصال الطوارئ', () => _go(context, const ContactsPage()))]),
      ]);
}

class ContactsPage extends StatelessWidget {
  const ContactsPage({super.key});

  Future<void> _add(BuildContext context) async {
    final name = TextEditingController(), phone = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('جهة اتصال جديدة'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'الاسم')),
          TextField(controller: phone, keyboardType: TextInputType.phone, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'رقم الموبايل')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('إضافة'))],
      ),
    );
    final ph = phone.text.replaceAll(RegExp(r'[^0-9+]'), '');
    if (ok == true && ph.length >= 6) {
      cfg.setList('contacts', [...cfg.list('contacts'), {'name': name.text.trim().isEmpty ? ph : name.text.trim(), 'phone': ph}]);
    }
  }

  @override
  Widget build(BuildContext context) => SPage('جهات اتصال الطوارئ', (sx) {
        final cs = cfg.list('contacts');
        return [
          sx.card([
            sx.note('إذا صار حادث ومردّيت على سؤال "هل أنت بخير؟"، Navix يفتحلك رسالة جاهزة بموقعك لهذني الأرقام.'),
            for (var k = 0; k < cs.length; k++)
              ListTile(
                title: Text('${cs[k]['name']}', style: TextStyle(color: sx.pal.text, fontWeight: FontWeight.w700)),
                subtitle: Text('${cs[k]['phone']}', textDirection: TextDirection.ltr, textAlign: TextAlign.right, style: TextStyle(color: sx.pal.muted)),
                trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: Color(0xFFEF4444)),
                    onPressed: () => cfg.setList('contacts', [...cs]..removeAt(k))),
              ),
            sx.action('+ إضافة جهة اتصال', () => _add(context)),
          ]),
        ];
      });
}

class StylePage extends StatelessWidget {
  const StylePage({super.key});
  @override
  Widget build(BuildContext context) => SPage('أسلوب القيادة', (sx) => [
        sx.card([
          for (final (id, t, sub) in const [
            ('fast', '⚡ سريع', 'يختار أسرع طريق'),
            ('safe', '🛡️ آمن', 'طرق أوضح وتقاطعات أقل'),
            ('comfort', '🛋️ مريح', 'بدون لف ودوران كثير'),
            ('eco', '🌿 اقتصادي', 'أقل مسافة وأقل وقود'),
          ])
            sx.check(t, cfg.s('style') == id, () => setDrivingStyle(id), sub: sub),
        ]),
      ]);
}

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key});
  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> with WidgetsBindingObserver {
  LocationPermission? perm;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final p = await Geolocator.checkPermission();
    if (mounted) setState(() => perm = p);
  }

  @override
  Widget build(BuildContext context) => SPage('الخصوصية والصلاحيات', (sx) {
        final ok = perm == LocationPermission.always || perm == LocationPermission.whileInUse;
        return [
          sx.card([
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              title: Text('📍 الموقع', style: TextStyle(color: sx.pal.text, fontSize: 17)),
              subtitle: Text(ok ? 'مسموح · ضروري للتوجيه' : 'غير مسموح · التوجيه ما يشتغل بدونه', style: TextStyle(color: ok ? const Color(0xFF22C55E) : const Color(0xFFEF4444))),
            ),
            sx.action('فتح صلاحيات التطبيق', () => Geolocator.openAppSettings()),
          ]),
          const SizedBox(height: 22),
          sx.card([
            sx.note('موقعك وإعداداتك ورحلاتك تنحفظ بجهازك بس. Navix ما يرسل موقعك لأي أحد، إلا خدمات الخرائط والمسارات حتى تحسب الطريق.'),
            sx.action('مسح سجل الرحلات والأماكن', () {
              cfg.setList('tripLog', []);
              cfg.setList('recent', []);
              cfg.set('trips', 0);
              cfg.set('km', 0.0);
              cfg.set('overs', 0);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('انمسح السجل ✓')));
            }, color: const Color(0xFFEF4444)),
          ]),
        ];
      });
}

class NotificationsPage extends StatelessWidget {
  const NotificationsPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('الإشعارات', (sx) => [
        sx.card([
          sx.toggle('التحديثات الجديدة', 'nUpdates', sub: 'خبرني من تنزل نسخة جديدة'),
          sx.toggle('تذكير مكان سيارتي', 'nCar', sub: 'بعد ما توصل يذكرك تحفظ الموقف'),
          sx.toggle('نصائح القيادة', 'nTips'),
          sx.toggle('أخبار Navix', 'nNews'),
        ]),
      ]);
}

class AboutPage extends StatelessWidget {
  final ShellState shell;
  const AboutPage(this.shell, {super.key});
  @override
  Widget build(BuildContext context) => SPage('حول Navix', (sx) => [
        const SizedBox(height: 10),
        Center(
          child: ShaderMask(
            shaderCallback: (r) => const LinearGradient(colors: [Color(0xFF2F7BFF), Color(0xFF8B5CF6), Color(0xFF00E5FF)]).createShader(r),
            child: const Text('Navix', style: TextStyle(fontSize: 44, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 1)),
          ),
        ),
        Center(child: Text('Drive Smarter. Live Safer.', style: TextStyle(color: sx.pal.muted))),
        const SizedBox(height: 18),
        ListenableBuilder(
          listenable: Updater.i,
          builder: (_, __) => sx.card([
            sx.nav('📱', const Color(0xFF4F46E5), 'النسخة', 'v$kVersion${kBuild > 0 ? ' ($kBuild)' : ''}', () {}),
            if (Updater.i.apkPath != null && Updater.i.hasUpdate)
              sx.action('ثبّت تحديث ${Updater.i.remoteVersion}', Updater.i.install)
            else
              sx.action(Updater.i.progress != null ? 'جارٍ التنزيل ${(Updater.i.progress! * 100).round()}%' : 'تحقق من التحديث', () => Updater.i.check(shell, manual: true)),
            if (Updater.i.status.isNotEmpty) sx.note(Updater.i.status),
          ]),
        ),
        const SizedBox(height: 14),
        sx.card([
          sx.nav('👤', const Color(0xFF2563EB), 'من تطوير', 'HUSSEIN ALI', () {}),
          sx.nav('✈️', const Color(0xFF0284C7), 'تليكرام', '@G6_vip', () => shell.openTelegram()),
          sx.nav('📄', const Color(0xFF475569), 'التراخيص', '', () => showLicensePage(context: context, applicationName: 'Navix', applicationVersion: kVersion)),
        ]),
        const SizedBox(height: 18),
        Center(child: Text('الخرائط © OpenStreetMap · OpenFreeMap · OSRM', style: TextStyle(color: sx.pal.muted, fontSize: 12))),
        Center(child: Text('© 2026 جميع الحقوق محفوظة', style: TextStyle(color: sx.pal.muted, fontSize: 12))),
      ]);
}

class SavedPlacesPage extends StatelessWidget {
  final ShellState shell;
  const SavedPlacesPage(this.shell, {super.key});
  @override
  Widget build(BuildContext context) => SPage('الأماكن المحفوظة', (sx) {
        final rec = cfg.list('recent');
        void go(Place p) {
          Navigator.of(context).popUntil((r) => r.isFirst);
          shell.planTo(p);
        }

        return [
          sx.card([
            sx.nav('🚗', const Color(0xFF7C3AED), 'سيارتي', shell.carSpot == null ? 'غير محفوظة' : 'روح لها', () {
              if (shell.carSpot != null) go(Place('سيارتي', '', shell.carSpot!));
            }),
          ]),
          sx.label('آخر الوجهات'),
          if (rec.isEmpty) sx.card([sx.note('بعد ما تروح لمكان، يطلع هنا حتى ترجعله بسرعة.')]),
          if (rec.isNotEmpty)
            sx.card([
              for (final r in rec)
                sx.nav('📍', const Color(0xFF334155), '${r['name']}', '', () => go(Place('${r['name']}', '${r['sub'] ?? ''}', LatLng((r['lat'] as num).toDouble(), (r['lng'] as num).toDouble())))),
            ]),
        ];
      });
}

class TripsPage extends StatelessWidget {
  const TripsPage({super.key});
  @override
  Widget build(BuildContext context) => SPage('سجل الرحلات', (sx) {
        final log = cfg.list('tripLog').reversed.toList();
        return [
          if (log.isEmpty) sx.card([sx.note('ما عندك رحلات بعد. كل رحلة حقيقية تكملها تنسجل هنا.')]),
          if (log.isNotEmpty)
            sx.card([
              for (final t in log)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                  title: Text('${t['to']}', style: TextStyle(color: sx.pal.text, fontWeight: FontWeight.w700)),
                  subtitle: Text('${t['d']} · ${distText(((t['m'] as num?) ?? 0).toDouble())} · ${t['min']} د', style: TextStyle(color: sx.pal.muted)),
                ),
            ]),
        ];
      });
}

void showHelp(BuildContext context, ShellState shell) {
  final pal = Pal(cfg.darkUi), sx = Sx(pal);
  showModalBottomSheet(
    context: context,
    backgroundColor: sx.cardColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Text('المساعدة والإبلاغ', style: TextStyle(color: pal.text, fontSize: 19, fontWeight: FontWeight.w800))),
          const SizedBox(height: 10),
          sx.nav('🐞', const Color(0x33EF4444), 'بلّغ عن مشكلة', '', () => shell.openTelegram('🐞 مشكلة — Navix $kVersion\n\n')),
          sx.nav('💡', const Color(0x33F59E0B), 'اقترح فكرة', '', () => shell.openTelegram('💡 اقتراح — Navix $kVersion\n\n')),
          sx.nav('📍', const Color(0x33EF4444), 'مكان غلط', '', () => shell.openTelegram('📍 مكان غلط بالخريطة — Navix $kVersion\n\n')),
          sx.nav('✈️', const Color(0x330284C7), 'كلّم المطوّر', '@G6_vip', () => shell.openTelegram()),
        ]),
      ),
    ),
  );
}

String _num(double v) => v >= 100 ? v.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',') : v.toStringAsFixed(1);

// =====================================================================
// Profile tab (same layout as the web "حسابي")
// =====================================================================
class ProfilePage extends StatelessWidget {
  final ShellState shell;
  const ProfilePage({super.key, required this.shell});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: cfg,
        builder: (context, _) {
          final pal = Pal(cfg.darkUi), sx = Sx(pal), pad = MediaQuery.of(context).padding;
          final trips = cfg.g<int>('trips'), km = cfg.g<double>('km');
          final score = trips == 0 ? 100 : (100 - (cfg.g<int>('overs') * 30 / trips)).clamp(40, 100).round();
          Widget stat(String v, String l) => Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(color: sx.cardColor, borderRadius: BorderRadius.circular(20), border: Border.all(color: sx.line)),
                  child: Column(children: [
                    Text(v, style: TextStyle(color: pal.text, fontSize: 22, fontWeight: FontWeight.w800)),
                    Text(l, style: TextStyle(color: pal.muted, fontSize: 13)),
                  ]),
                ),
              );
          Widget row(String e, String t, VoidCallback tap, {String? sub, String? side}) => InkWell(
                onTap: tap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  child: Row(children: [
                    Text(e, style: const TextStyle(fontSize: 20)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t, style: TextStyle(color: pal.text, fontSize: 17)),
                        if (sub != null) Text(sub, style: TextStyle(color: pal.muted, fontSize: 13)),
                      ]),
                    ),
                    if (side != null) Text(side, textDirection: TextDirection.ltr, style: TextStyle(color: pal.muted, fontSize: 13)),
                    Icon(Icons.chevron_left, color: pal.muted, size: 18),
                  ]),
                ),
              );
          return Container(
            color: pal.bg,
            child: ListView(padding: EdgeInsets.fromLTRB(16, pad.top + 20, 16, pad.bottom + 130), children: [
              Row(children: [
                Container(
                  width: 66,
                  height: 66,
                  decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [Color(0xFF2F7BFF), Color(0xFF8B5CF6)])),
                  child: const Center(child: Text('N', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Colors.white))),
                ),
                const SizedBox(width: 14),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('سائق Navix', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: pal.text)),
                  Text('عضو منذ 2026', style: TextStyle(color: pal.muted, fontSize: 14)),
                ]),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                stat('$trips', 'رحلة'),
                const SizedBox(width: 8),
                stat(_num(cfg.s('units') == 'mi' ? km * 0.621371 : km), cfg.s('units') == 'mi' ? 'ميل' : 'كم'),
                const SizedBox(width: 8),
                stat('$score', 'الأمان'),
              ]),
              Padding(padding: const EdgeInsets.fromLTRB(4, 24, 4, 12), child: Text('أسلوب القيادة', style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700))),
              Row(children: [
                for (final (id, e, t) in const [('fast', '⚡', 'سريع'), ('safe', '🛡️', 'آمن'), ('comfort', '🛋️', 'مريح'), ('eco', '🌿', 'اقتصادي')]) ...[
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        setDrivingStyle(id);
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(SnackBar(content: Text('صار أسلوب القيادة: $t'), behavior: SnackBarBehavior.floating));
                      },
                      child: Container(
                        height: 76,
                        decoration: BoxDecoration(
                          color: cfg.s('style') == id ? pal.accent.withValues(alpha: .12) : sx.track,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: cfg.s('style') == id ? pal.accent : Colors.transparent, width: 2),
                        ),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Text(e, style: const TextStyle(fontSize: 22)),
                          Text(t, style: TextStyle(color: cfg.s('style') == id ? pal.accent : pal.text, fontWeight: cfg.s('style') == id ? FontWeight.w800 : FontWeight.w500)),
                        ]),
                      ),
                    ),
                  ),
                  if (id != 'eco') const SizedBox(width: 8),
                ],
              ]),
              const SizedBox(height: 18),
              sx.card([
                row('⚙️', 'الإعدادات', () => _go(context, SettingsPage(shell))),
                row('📍', 'الأماكن المحفوظة', () => _go(context, SavedPlacesPage(shell))),
                row('🕘', 'سجل الرحلات', () => _go(context, const TripsPage())),
                row('🔒', 'الخصوصية والصلاحيات', () => _go(context, const PrivacyPage())),
              ]),
              Padding(padding: const EdgeInsets.fromLTRB(4, 24, 4, 12), child: Text('الدعم والملاحظات', style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700))),
              sx.card([
                row('🐞', 'بلّغ عن مشكلة', () => shell.openTelegram('🐞 مشكلة — Navix $kVersion\n\n'), sub: 'شي ما يشتغل صح'),
                row('💡', 'اقترح فكرة', () => shell.openTelegram('💡 اقتراح — Navix $kVersion\n\n'), sub: 'شي تحب نضيفه'),
                row('📍', 'مكان غلط', () => shell.openTelegram('📍 مكان غلط بالخريطة — Navix $kVersion\n\n'), sub: 'شارع أو مكان بالخريطة غلط'),
                row('✈️', 'كلّم المطوّر', () => shell.openTelegram(), side: '@G6_vip'),
              ]),
              const SizedBox(height: 22),
              Center(child: Text('Navix v$kVersion · من تطوير HUSSEIN ALI', style: TextStyle(color: pal.muted, fontSize: 13))),
              Center(child: Text('© 2026 جميع الحقوق محفوظة', style: TextStyle(color: pal.muted, fontSize: 13))),
            ]),
          );
        },
      );
}
