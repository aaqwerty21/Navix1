import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'geo.dart';

const kBg = Color(0xFF070B16);
const kAccent = Color(0xFF00E5FF);
const kBlue = Color(0xFF2F7BFF);
const kStyleDark = 'https://tiles.openfreemap.org/styles/dark';
const kStyleLight = 'https://tiles.openfreemap.org/styles/liberty';
const kBaghdad = LatLng(33.3152, 44.3661);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent, statusBarIconBrightness: Brightness.light));
  runApp(const NavixApp());
}

class NavixApp extends StatelessWidget {
  const NavixApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Navix',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kBg,
        colorScheme: const ColorScheme.dark(primary: kAccent, secondary: kBlue, surface: Color(0xFF111827)),
        useMaterial3: true,
      ),
      home: const MapPage(),
    );
  }
}

enum Mode { browse, preview, drive }

class MapPage extends StatefulWidget {
  const MapPage({super.key});
  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  MapLibreMapController? map;
  bool styleReady = false;
  bool dark = true;
  Mode mode = Mode.browse;
  LatLng? me;
  double? myHeading, mySpeed;
  StreamSubscription<Position>? posSub;
  bool following = true;

  Place? dest;
  List<RouteInfo> routes = [];
  int sel = 0;
  bool loading = false;

  // drive state
  RouteInfo? R;
  double along = 0, off = 0, head = 0, speed = 0;
  int stepIdx = 0;
  final said = <String>{};
  DateTime offSince = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime lastReroute = DateTime.fromMillisecondsSinceEpoch(0);
  bool rerouting = false;
  Timer? simTimer;
  bool sim = false;
  double lineDrawnAt = -99;

  final tts = FlutterTts();

  @override
  void initState() {
    super.initState();
    _initTts();
    _initLocation();
    SharedPreferences.getInstance().then((p) => setState(() => dark = p.getBool('dark') ?? true));
  }

  Future<void> _initTts() async {
    try {
      await tts.setLanguage('ar-SA');
      await tts.setSpeechRate(0.5);
      await tts.awaitSpeakCompletion(false);
    } catch (_) {}
  }

  Future<void> say(String t, {bool urgent = false}) async {
    try {
      if (urgent) await tts.stop();
      await tts.speak(t);
    } catch (_) {}
  }

  Future<void> _initLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _toast('شغّل الموقع (GPS) من إعدادات الجهاز');
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        _toast('اسمح لـ Navix باستخدام الموقع حتى يشتغل التوجيه');
        return;
      }
      posSub = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 2)).listen(_onPos);
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) _onPos(last);
    } catch (e) {
      debugPrint('location error $e');
    }
  }

  void _onPos(Position p) {
    final first = me == null;
    me = LatLng(p.latitude, p.longitude);
    myHeading = p.heading >= 0 ? p.heading : null;
    mySpeed = p.speed >= 0 ? p.speed : null;
    if (first && mode == Mode.browse) map?.animateCamera(CameraUpdate.newLatLngZoom(me!, 15));
    if (mode == Mode.drive && !sim) _driveUpdate(me!, p.speed, p.heading >= 0 && p.speed > 2 ? p.heading : null);
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m, textAlign: TextAlign.center), behavior: SnackBarBehavior.floating));
  }

  // ---------------- map layers ----------------
  Map<String, dynamic> _fc(List<List<LatLng>> lines) => {
        'type': 'FeatureCollection',
        'features': [
          for (var i = 0; i < lines.length; i++)
            {
              'type': 'Feature',
              'properties': {'i': i},
              'geometry': {
                'type': 'LineString',
                'coordinates': [for (final p in lines[i]) [p.longitude, p.latitude]]
              }
            }
        ]
      };

  Future<void> _ensureLayers() async {
    final m = map;
    if (m == null || !styleReady) return;
    try {
      await m.addGeoJsonSource('nx-alts', _fc([]));
      await m.addLineLayer('nx-alts', 'nx-alts-line', const LineLayerProperties(lineColor: '#6B7A99', lineWidth: 7.0, lineOpacity: 0.85, lineCap: 'round', lineJoin: 'round'));
      await m.addGeoJsonSource('nx-route', _fc([]));
      await m.addLineLayer('nx-route', 'nx-route-casing', const LineLayerProperties(lineColor: '#0B3A66', lineWidth: 12.0, lineCap: 'round', lineJoin: 'round'));
      await m.addLineLayer('nx-route', 'nx-route-line', const LineLayerProperties(lineColor: '#00B8FF', lineWidth: 8.0, lineCap: 'round', lineJoin: 'round'));
    } catch (_) {}
  }

  Future<void> _drawRoutes() async {
    final m = map;
    if (m == null || !styleReady) return;
    final alts = <List<LatLng>>[];
    for (var i = 0; i < routes.length; i++) {
      if (i != sel) alts.add(routes[i].line.pts);
    }
    await m.setGeoJsonSource('nx-alts', _fc(mode == Mode.preview ? alts : []));
    final main = mode == Mode.drive && R != null ? R!.line.from(along) : (routes.isNotEmpty ? routes[sel].line.pts : <LatLng>[]);
    await m.setGeoJsonSource('nx-route', _fc(main.length > 1 ? [main] : []));
  }

  Future<void> _fitRoutes() async {
    final m = map;
    if (m == null || routes.isEmpty) return;
    double s = 90, w = 180, n = -90, e = -180;
    for (final r in routes) {
      for (final p in r.line.pts) {
        s = math.min(s, p.latitude);
        n = math.max(n, p.latitude);
        w = math.min(w, p.longitude);
        e = math.max(e, p.longitude);
      }
    }
    final h = MediaQuery.of(context).size.height;
    await m.animateCamera(CameraUpdate.newLatLngBounds(LatLngBounds(southwest: LatLng(s, w), northeast: LatLng(n, e)), left: 50, right: 50, top: 120, bottom: h * 0.42));
  }

  // ---------------- search / routes ----------------
  Future<void> openSearch() async {
    final place = await showModalBottomSheet<Place>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0E1424),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => SearchSheet(near: me ?? kBaghdad),
    );
    if (place != null) await planTo(place);
  }

  Future<void> planTo(Place p) async {
    final from = me ?? kBaghdad;
    setState(() {
      dest = p;
      loading = true;
      mode = Mode.preview;
      following = false;
    });
    try {
      final rs = await fetchRoutes(from, p.ll);
      setState(() {
        routes = rs;
        sel = 0;
      });
      await _drawRoutes();
      await _fitRoutes();
    } catch (e) {
      _toast('ما گدرت أحسب المسار. تأكد من الإنترنت');
      setState(() => mode = Mode.browse);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void selectRoute(int i) {
    setState(() => sel = i);
    _drawRoutes();
  }

  void cancelPreview() {
    setState(() {
      mode = Mode.browse;
      routes = [];
      dest = null;
    });
    _drawRoutes();
    recenter();
  }

  // ---------------- driving ----------------
  Future<void> startDrive({bool simulate = false}) async {
    if (routes.isEmpty) return;
    R = routes[sel];
    along = 0;
    off = 0;
    stepIdx = 0;
    said.clear();
    sim = simulate || me == null;
    lineDrawnAt = -99;
    setState(() {
      mode = Mode.drive;
      following = true;
    });
    WakelockPlus.enable();
    await _drawRoutes();
    final first = R!.steps.length > 1 ? R!.steps[1] : R!.steps.first;
    say('لنبدأ. ${R!.steps.first.name.isNotEmpty ? 'توجّه إلى ${R!.steps.first.name}. ' : ''}بعد ${distText(first.along)}، ${stepText(first)}', urgent: true);
    if (sim) {
      var v = 0.0;
      simTimer = Timer.periodic(const Duration(milliseconds: 100), (t) {
        if (R == null) return;
        v = math.min(v + 0.6, 13.9); // up to 50 km/h
        final d = math.min(R!.line.length, along + v * 0.1 * 3);
        final p = R!.line.at(d), q = R!.line.at(math.min(R!.line.length, d + 8));
        _driveUpdate(p, v, brg(p, q), simAlong: d);
      });
    } else if (me != null) {
      _driveUpdate(me!, mySpeed ?? 0, myHeading);
    }
  }

  void _driveUpdate(LatLng p, double spd, double? course, {double? simAlong}) {
    final r = R;
    if (r == null || mode != Mode.drive) return;
    final pr = simAlong != null ? (simAlong, 0.0) : r.line.project(p, hint: along);
    along = pr.$1;
    off = pr.$2;
    speed = spd;
    final snapped = off < 30 ? r.line.at(along) : p;
    final routeHead = brg(r.line.at(math.max(0, along - 5)), r.line.at(math.min(r.line.length, along + 15)));
    head = off < 30 ? routeHead : (course ?? head);

    // next manoeuvre
    var k = r.steps.indexWhere((s) => s.along > along + 3 && s.type != 'depart');
    if (k < 0) k = r.steps.length - 1;
    stepIdx = k;
    final st = r.steps[k], toTurn = st.along - along;
    final key = '$k';
    if (st.type == 'arrive' && toTurn < 25) {
      say('وصلت إلى وجهتك', urgent: true);
      stopDrive(arrived: true);
      return;
    }
    if (toTurn < 420 && toTurn > 250 && !said.contains('$key:400')) {
      said.add('$key:400');
      say('بعد ${distText(toTurn)}، ${stepText(st)}');
    } else if (toTurn <= 160 && toTurn > 50 && !said.contains('$key:150')) {
      said.add('$key:150');
      say('بعد ${distText(toTurn)}، ${stepText(st, short: true)}');
    } else if (toTurn <= 40 && !said.contains('$key:now')) {
      said.add('$key:now');
      say('${stepText(st, short: true)} الآن', urgent: true);
    }

    // off route -> new route
    if (!sim && off > 40) {
      if (offSince.millisecondsSinceEpoch == 0) offSince = DateTime.now();
      if (DateTime.now().difference(offSince).inMilliseconds > 2500 && !rerouting && DateTime.now().difference(lastReroute).inSeconds > 8) {
        _reroute(p, course);
      }
    } else {
      offSince = DateTime.fromMillisecondsSinceEpoch(0);
    }

    // camera follows the car
    if (following) {
      final zoom = 17.2 - math.min(1.0, spd / 22) * 1.3;
      map?.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(target: snapped, zoom: zoom, bearing: head, tilt: 50)));
    }
    if ((along - lineDrawnAt).abs() > 8) {
      lineDrawnAt = along;
      _drawRoutes();
    }
    if (mounted) setState(() {});
  }

  Future<void> _reroute(LatLng p, double? course) async {
    if (dest == null) return;
    rerouting = true;
    lastReroute = DateTime.now();
    say('خرجت عن المسار، جارٍ حساب مسار جديد', urgent: true);
    try {
      final rs = await fetchRoutes(p, dest!.ll, alts: false, bearing: course);
      R = rs.first;
      routes = rs;
      sel = 0;
      along = 0;
      said.clear();
      lineDrawnAt = -99;
      await _drawRoutes();
      say('تم تحديث المسار');
    } catch (_) {
      lastReroute = DateTime.now().subtract(const Duration(seconds: 5));
    } finally {
      rerouting = false;
    }
  }

  void stopDrive({bool arrived = false}) {
    simTimer?.cancel();
    simTimer = null;
    WakelockPlus.disable();
    setState(() {
      mode = Mode.browse;
      R = null;
      routes = [];
      dest = null;
    });
    _drawRoutes();
    if (arrived) _toast('🏁 وصلت إلى وجهتك');
    recenter();
  }

  void recenter() {
    following = true;
    final p = me ?? kBaghdad;
    if (mode == Mode.drive && R != null) {
      map?.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(target: R!.line.at(along), zoom: 17, bearing: head, tilt: 50)));
    } else {
      map?.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(target: p, zoom: 15.5, bearing: 0, tilt: 0)));
    }
    setState(() {});
  }

  Future<void> toggleTheme() async {
    setState(() {
      dark = !dark;
      styleReady = false;
    });
    (await SharedPreferences.getInstance()).setBool('dark', dark);
  }

  @override
  void dispose() {
    posSub?.cancel();
    simTimer?.cancel();
    super.dispose();
  }

  // ---------------- UI ----------------
  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    return PopScope(
      canPop: mode == Mode.browse,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (mode == Mode.drive) {
          stopDrive();
        } else if (mode == Mode.preview) {
          cancelPreview();
        }
      },
      child: Scaffold(
        body: Stack(children: [
          MapLibreMap(
            key: ValueKey(dark),
            styleString: dark ? kStyleDark : kStyleLight,
            initialCameraPosition: CameraPosition(target: me ?? kBaghdad, zoom: 14),
            onMapCreated: (c) => map = c,
            onStyleLoadedCallback: () async {
              styleReady = true;
              await _ensureLayers();
              await _drawRoutes();
              debugPrint('NAVIX_NATIVE_READY');
            },
            myLocationEnabled: true,
            myLocationRenderMode: mode == Mode.drive ? MyLocationRenderMode.gps : MyLocationRenderMode.compass,
            trackCameraPosition: true,
            compassEnabled: true,
            compassViewPosition: CompassViewPosition.topLeft,
            compassViewMargins: math.Point(16, pad.top + 80),
            attributionButtonPosition: AttributionButtonPosition.bottomLeft,
            attributionButtonMargins: const math.Point(8, 8),
            logoEnabled: false,
            onCameraMoveStarted: () {},
            onCameraTrackingDismissed: () => setState(() => following = false),
            onMapClick: (pt, ll) {
              if (mode != Mode.preview || routes.length < 2) return;
              var best = sel, bd = double.infinity;
              for (var i = 0; i < routes.length; i++) {
                final d = routes[i].line.project(ll).$2;
                if (d < bd) {
                  bd = d;
                  best = i;
                }
              }
              if (bd < 120) selectRoute(best);
            },
          ),
          if (mode == Mode.browse) ..._browseUi(pad),
          if (mode == Mode.preview) ..._previewUi(pad),
          if (mode == Mode.drive) ..._driveUi(pad),
        ]),
      ),
    );
  }

  Widget _round(IconData ic, VoidCallback onTap, {String? tip}) => Material(
        color: const Color(0xEE111827),
        shape: const CircleBorder(side: BorderSide(color: Color(0x33FFFFFF))),
        child: InkWell(customBorder: const CircleBorder(), onTap: onTap, child: SizedBox(width: 52, height: 52, child: Icon(ic, color: Colors.white, semanticLabel: tip))),
      );

  List<Widget> _browseUi(EdgeInsets pad) => [
        Positioned(
          top: pad.top + 12,
          right: 16,
          left: 16,
          child: Row(children: [
            const Text('Navix', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Colors.white, shadows: [Shadow(blurRadius: 8, color: Colors.black)])),
            const Spacer(),
            _round(dark ? Icons.light_mode : Icons.dark_mode, toggleTheme, tip: 'theme'),
          ]),
        ),
        Positioned(bottom: pad.bottom + 100, left: 16, child: _round(Icons.my_location, recenter, tip: 'my location')),
        Positioned(
          left: 16,
          right: 16,
          bottom: pad.bottom + 20,
          child: Material(
            color: const Color(0xF2111827),
            borderRadius: BorderRadius.circular(30),
            child: InkWell(
              borderRadius: BorderRadius.circular(30),
              onTap: openSearch,
              child: const SizedBox(
                height: 62,
                child: Row(children: [
                  SizedBox(width: 20),
                  Icon(Icons.search, color: kAccent),
                  SizedBox(width: 12),
                  Text('إلى أين؟', style: TextStyle(fontSize: 18, color: Colors.white70)),
                ]),
              ),
            ),
          ),
        ),
      ];

  List<Widget> _previewUi(EdgeInsets pad) => [
        Positioned(top: pad.top + 12, right: 16, child: _round(Icons.close, cancelPreview, tip: 'close')),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(16, 14, 16, pad.bottom + 16),
            decoration: const BoxDecoration(color: Color(0xF20E1424), borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('📍 ${dest?.name ?? ''}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 10),
              if (loading) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
              for (var i = 0; i < routes.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    onTap: () => selectRoute(i),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: i == sel ? const Color(0x2200E5FF) : const Color(0x11FFFFFF),
                          border: Border.all(color: i == sel ? kAccent : const Color(0x22FFFFFF), width: i == sel ? 2 : 1)),
                      child: Row(children: [
                        Text('${(routes[i].seconds / 60).round()} د', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
                        const SizedBox(width: 12),
                        Text(distText(routes[i].meters), style: const TextStyle(color: Colors.white70)),
                        const Spacer(),
                        Text(i == 0 ? 'الأسرع' : 'بديل ${i}', style: TextStyle(color: i == 0 ? const Color(0xFF22C55E) : Colors.white54, fontWeight: FontWeight.w700)),
                      ]),
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue, minimumSize: const Size.fromHeight(56)),
                    onPressed: routes.isEmpty ? null : () => startDrive(),
                    child: const Text('ابدأ الرحلة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: routes.isEmpty ? null : () => startDrive(simulate: true),
                    child: const Text('محاكاة'),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ];

  List<Widget> _driveUi(EdgeInsets pad) {
    final r = R;
    if (r == null) return [];
    final st = r.steps[stepIdx.clamp(0, r.steps.length - 1)];
    final toTurn = math.max(0.0, st.along - along);
    final remM = math.max(0.0, r.line.length - along);
    final remS = r.meters > 0 ? r.seconds * remM / r.meters : 0;
    final eta = DateTime.now().add(Duration(seconds: remS.round()));
    return [
      Positioned(
        top: pad.top + 10,
        left: 12,
        right: 12,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(color: kBlue, borderRadius: BorderRadius.circular(22), boxShadow: const [BoxShadow(blurRadius: 16, color: Colors.black54)]),
          child: Row(children: [
            Text(stepIcon(st), style: const TextStyle(fontSize: 44, color: Colors.white, fontWeight: FontWeight.w900)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(distText(toTurn), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: Colors.white)),
                Text(stepText(st), style: const TextStyle(fontSize: 16, color: Colors.white), maxLines: 2, overflow: TextOverflow.ellipsis),
              ]),
            ),
          ]),
        ),
      ),
      if (rerouting)
        Positioned(top: pad.top + 120, left: 0, right: 0, child: const Center(child: Chip(label: Text('جارٍ حساب مسار جديد…')))),
      Positioned(
        left: 16,
        bottom: pad.bottom + 120,
        child: Container(
          width: 72,
          height: 72,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xEE111827)),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text('${(speed * 3.6).round()}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
            const Text('km/h', style: TextStyle(fontSize: 11, color: Colors.white60)),
          ]),
        ),
      ),
      if (!following) Positioned(right: 16, bottom: pad.bottom + 130, child: FilledButton.icon(onPressed: recenter, icon: const Icon(Icons.navigation), label: const Text('رجوع للمسار'))),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: Container(
          padding: EdgeInsets.fromLTRB(20, 14, 20, pad.bottom + 14),
          decoration: const BoxDecoration(color: Color(0xF20E1424), borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
          child: Row(children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('${eta.hour.toString().padLeft(2, '0')}:${eta.minute.toString().padLeft(2, '0')}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Color(0xFF22C55E))),
              Text('${(remS / 60).round()} د · ${distText(remM)}', style: const TextStyle(color: Colors.white70)),
            ]),
            const Spacer(),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF3B1218), foregroundColor: const Color(0xFFFF6B6B), minimumSize: const Size(96, 52)),
              onPressed: () => stopDrive(),
              child: const Text('إنهاء', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
      ),
    ];
  }
}

class SearchSheet extends StatefulWidget {
  final LatLng near;
  const SearchSheet({super.key, required this.near});
  @override
  State<SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<SearchSheet> {
  final ctl = TextEditingController();
  Timer? deb;
  List<Place> res = [];
  bool busy = false;
  String? err;

  void _changed(String q) {
    deb?.cancel();
    if (q.trim().length < 2) {
      setState(() => res = []);
      return;
    }
    deb = Timer(const Duration(milliseconds: 400), () async {
      setState(() {
        busy = true;
        err = null;
      });
      try {
        final r = await searchPlaces(q.trim(), widget.near);
        if (mounted && ctl.text == q) setState(() => res = r);
      } catch (_) {
        if (mounted) setState(() => err = 'ما گدرت أبحث، تأكد من الإنترنت');
      } finally {
        if (mounted) setState(() => busy = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(children: [
          const SizedBox(height: 10),
          Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(3))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: ctl,
              autofocus: true,
              onChanged: _changed,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'ابحث عن مكان أو شارع',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: busy ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))) : null,
                filled: true,
                fillColor: const Color(0x14FFFFFF),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
              ),
            ),
          ),
          if (err != null) Text(err!, style: const TextStyle(color: Colors.orangeAccent)),
          Expanded(
            child: ListView.separated(
              itemCount: res.length,
              separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0x14FFFFFF)),
              itemBuilder: (_, i) {
                final p = res[i];
                final d = hav(widget.near, p.ll);
                return ListTile(
                  leading: const Icon(Icons.place, color: kAccent),
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text([if (p.sub.isNotEmpty) p.sub, distText(d)].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(context, p),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}
