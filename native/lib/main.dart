import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'geo.dart';
import 'settings.dart';
import 'style.dart';
import 'update.dart';
import 'voice.dart';

// ---------------- look (same colours as the web Navix) ----------------
class Pal {
  final bool dark;
  const Pal(this.dark);
  Color get bg => dark ? const Color(0xFF070B16) : const Color(0xFFF4F6FA);
  Color get surface => dark ? const Color(0xFF0F1526) : Colors.white;
  Color get raised => dark ? const Color(0xFF161E33) : const Color(0xFFEEF2F7);
  Color get glass => dark ? const Color(0x12FFFFFF) : Colors.white;
  Color get glassB => dark ? const Color(0x24FFFFFF) : const Color(0xFFE2E8F0);
  Color get text => dark ? const Color(0xFFF3F6FF) : const Color(0xFF0F172A);
  Color get muted => dark ? const Color(0xFFA6B0C6) : const Color(0xFF475569);
  Color get accent => dark ? const Color(0xFF00E5FF) : const Color(0xFF1D4ED8);
  static const blue = Color(0xFF2F7BFF);
  static const purple = Color(0xFF8B5CF6);
  static const green = Color(0xFF22C55E);
  String get style => dark ? 'https://tiles.openfreemap.org/styles/dark' : 'https://tiles.openfreemap.org/styles/liberty';
}

const kBaghdad = LatLng(33.3152, 44.3661);
const kVersion = '3.6';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent));
  runApp(const NavixApp());
}

class NavixApp extends StatelessWidget {
  const NavixApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: cfg,
      builder: (context, _) {
        SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
            statusBarColor: Colors.transparent, statusBarIconBrightness: cfg.darkUi ? Brightness.light : Brightness.dark));
        return MaterialApp(
        title: 'Navix',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
        theme: cfg.darkUi
            ? ThemeData(useMaterial3: true, brightness: Brightness.dark, colorScheme: const ColorScheme.dark(primary: Color(0xFF00E5FF), secondary: Pal.blue))
            : ThemeData(useMaterial3: true, brightness: Brightness.light, colorScheme: const ColorScheme.light(primary: Color(0xFF1D4ED8), secondary: Pal.blue)),
        home: const Shell(),
      );
      });
}

enum Mode { browse, explore, preview, drive }

/// Live numbers for the driving screen; the map itself is never rebuilt for these.
class DriveHud {
  final double toTurn, remM, remS, speed;
  final NavStep? step, next;
  final bool following, rerouting;
  final int? limit;
  final RoadPoi? cam;
  final double camDist;
  const DriveHud(
      {this.toTurn = 0, this.remM = 0, this.remS = 0, this.speed = 0, this.step, this.next, this.following = true, this.rerouting = false, this.limit, this.cam, this.camDist = 0});
  DriveHud copy({bool? following}) => DriveHud(
      toTurn: toTurn, remM: remM, remS: remS, speed: speed, step: step, next: next, following: following ?? this.following, rerouting: rerouting, limit: limit, cam: cam, camDist: camDist);
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => ShellState();
}

class ShellState extends State<Shell> with WidgetsBindingObserver {
  MapLibreMapController? map;
  bool styleReady = false;
  bool dark = true;
  int tab = 0;
  Mode mode = Mode.browse;
  LatLng? me;
  double? myCourse;
  double mySpeed = 0;
  StreamSubscription<Position>? posSub;
  final speaker = Speaker();
  SharedPreferences? prefs;

  // preview
  Place? dest;
  List<RouteInfo> routes = [];
  int sel = 0;
  bool loading = false;

  // drive
  RouteInfo? route;
  bool sim = false;
  double along = 0;
  final said = <String>{};
  DateTime offSince = DateTime.fromMillisecondsSinceEpoch(0), lastReroute = DateTime.fromMillisecondsSinceEpoch(0);
  bool rerouting = false, following = true, showPuck = true, camBusy = false, carBusy = false;
  String mapKind = 'dark';
  bool threeD = false;
  String? styleStr;
  MapLibreMapController? homeMap;
  List<RoadPoi> pois = [];
  int? limit;
  DateTime limitAt = DateTime.fromMillisecondsSinceEpoch(0), speedWarnAt = DateTime.fromMillisecondsSinceEpoch(0);
  LatLng? limitLL;
  final camSaid = <int>{};
  LatLng? carSpot;
  Timer? simTimer;
  double lineAt = -99;
  final hud = ValueNotifier(const DriveHud());
  // smooth car + camera (real GPS and simulation)
  Timer? loopTimer;
  double dispAlong = 0, gpsAlong = 0, gpsOff = 0, gpsSpd = 0, drivenM = 0;
  DateTime gpsAt = DateTime.now(), driveStart = DateTime.now();
  LatLng? gpsLL, dispLL, lastLL;
  double dispBearing = 0;
  int fatigueSaid = 0, oversThisTrip = 0;
  StreamSubscription<UserAccelerometerEvent>? accSub;
  bool crashOpen = false;
  String _vehKey = '', _styleKey = '';
  Timer? clock;
  bool homeStyleReady = false;
  DateTime hudAt = DateTime.fromMillisecondsSinceEpoch(0);

  Pal get pal => Pal(dark);

  @override
  void initState() {
    super.initState();
    speaker.init();
    SharedPreferences.getInstance().then((p) {
      prefs = p;
      cfg.load(p);
      if (!mounted) return;
      final cs = p.getStringList('carSpot');
      if (cs != null && cs.length == 2) carSpot = LatLng(double.parse(cs[0]), double.parse(cs[1]));
      cfg.addListener(_applyCfg);
      _applyCfg();
    });
    OfflineMaps.i.refresh();
    // the automatic theme / safe night follow the clock
    clock = Timer.periodic(const Duration(minutes: 5), (_) => _applyCfg());
    WidgetsBinding.instance.addObserver(this);
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) Updater.i.check(this);
    });
    _initLocation();
  }

  Future<void> _initLocation() async {
    try {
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
      debugPrint('location $e');
    }
  }

  /// Applies the settings: map look, voice, vehicle icon.
  void _applyCfg() {
    if (!mounted || prefs == null) return;
    final k = cfg.mapKind, t = cfg.threeD, sk = '$k|$t|${cfg.mapboxKey}';
    speaker.configure(
        mode: cfg.s('voiceMode'), volume: cfg.g<double>('volume'), rate: cfg.s('rate'), chime: cfg.b('chime'), readAlerts: cfg.b('readAlerts'), voice: cfg.s('voiceName'));
    setState(() {
      mapKind = k;
      threeD = t;
      dark = cfg.darkUi;
    });
    if (sk != _styleKey) {
      _styleKey = sk;
      _loadStyle();
    }
    if (cfg.vehicleKey != _vehKey) {
      _vehKey = cfg.vehicleKey;
      _refreshVehicle();
    }
    _updateHomeVehicle();
    map?.setGeoJsonSource('nx-pois', _pois()).catchError((_) {});
    hud.value = hud.value.copy();
  }

  Future<void> _refreshVehicle() async {
    try {
      final png = await vehiclePng();
      if (styleReady) await map?.addImage('nx-car', png);
      if (homeStyleReady) await homeMap?.addImage('nx-car', png);
    } catch (_) {}
  }

  Future<void> _onHomeStyle() async {
    homeStyleReady = true;
    final m = homeMap;
    if (m != null) {
      try {
        await m.addImage('nx-car', await vehiclePng());
        await m.addGeoJsonSource('nx-me', _point(null, 0));
        await m.addSymbolLayer(
            'nx-me',
            'nx-me-icon',
            const SymbolLayerProperties(
                iconImage: 'nx-car', iconSize: 0.7, iconRotate: ['get', 'b'], iconRotationAlignment: 'map', iconPitchAlignment: 'map', iconAllowOverlap: true, iconIgnorePlacement: true));
      } catch (_) {}
      _updateHomeVehicle();
    }
    debugPrint('NAVIX_NATIVE_READY');
  }

  void _updateHomeVehicle() {
    if (!homeStyleReady) return;
    homeMap?.setGeoJsonSource('nx-me', _point(cfg.b('vHome') ? me : null, myCourse ?? 0)).catchError((_) {});
  }

  Future<void> _loadStyle() async {
    final s = await MapStyles.build(mapKind, threeD: threeD, mapboxKey: cfg.mapboxKey);
    if (!mounted) return;
    setState(() {
      styleStr = s;
      styleReady = false;
    });
  }

  void setThreeD(bool v) => cfg.set('threeD', v);

  void saveCarSpot() {
    final p = me;
    if (p == null) {
      _toast('ما بيه موقع بعد');
      return;
    }
    setState(() => carSpot = p);
    prefs?.setStringList('carSpot', [p.latitude.toString(), p.longitude.toString()]);
    _toast('🚗 انحفظ مكان سيارتك');
  }

  void _onPos(Position p) {
    final first = me == null;
    me = LatLng(p.latitude, p.longitude);
    mySpeed = p.speed >= 0 ? p.speed : 0;
    myCourse = p.heading >= 0 && p.speed > 2 ? p.heading : null;
    if (first) {
      homeMap?.animateCamera(CameraUpdate.newLatLngZoom(me!, 14.8));
      if (mode == Mode.explore) map?.animateCamera(CameraUpdate.newLatLngZoom(me!, 15.5));
    }
    _updateHomeVehicle();
    final r = route;
    if (mode == Mode.drive && !sim && r != null) {
      final pr = r.line.project(me!, hint: gpsAlong);
      gpsAlong = pr.$1;
      gpsOff = pr.$2;
      gpsSpd = mySpeed;
      gpsAt = DateTime.now();
      gpsLL = me;
      if (lastLL != null && mySpeed > 1) drivenM += hav(lastLL!, me!);
      lastLL = me;
      _drive(me!, mySpeed, myCourse);
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m, textAlign: TextAlign.center), behavior: SnackBarBehavior.floating));
  }

  // ---------------- map layers ----------------
  Map<String, dynamic> _lines(List<List<LatLng>> ls) => {
        'type': 'FeatureCollection',
        'features': [
          for (final l in ls)
            {
              'type': 'Feature',
              'properties': <String, dynamic>{},
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  for (final p in l) [p.longitude, p.latitude]
                ]
              }
            }
        ]
      };
  Map<String, dynamic> _point(LatLng? p, double b) => {
        'type': 'FeatureCollection',
        'features': [
          if (p != null)
            {
              'type': 'Feature',
              'properties': {'b': b},
              'geometry': {
                'type': 'Point',
                'coordinates': [p.longitude, p.latitude]
              }
            }
        ]
      };

  Map<String, dynamic> _pois() => {
        'type': 'FeatureCollection',
        'features': [
          for (final p in (mode == Mode.drive ? pois : const <RoadPoi>[]))
            if (p.kind == 'cam' ? cfg.b('aCams') : cfg.b('aLights'))
            {
              'type': 'Feature',
              'properties': {'icon': p.kind == 'cam' ? 'nx-cam' : 'nx-light'},
              'geometry': {
                'type': 'Point',
                'coordinates': [p.ll.longitude, p.ll.latitude]
              }
            }
        ]
      };

  Future<Uint8List> _poiIcon(String kind) async {
    const s = 96.0;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    final r = RRect.fromRectAndRadius(kind == 'cam' ? const Rect.fromLTWH(10, 22, 76, 54) : const Rect.fromLTWH(30, 4, 36, 88), const Radius.circular(14));
    c.drawRRect(r, Paint()..color = const Color(0xFF111827));
    c.drawRRect(
        r,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5);
    if (kind == 'cam') {
      c.drawCircle(const Offset(48, 49), 15, Paint()..color = const Color(0xFF60A5FA));
      c.drawCircle(const Offset(73, 34), 5, Paint()..color = const Color(0xFFEF4444));
    } else {
      for (final (col, y) in [(const Color(0xFFEF4444), 22.0), (const Color(0xFFF59E0B), 48.0), (const Color(0xFF22C55E), 74.0)]) {
        c.drawCircle(Offset(48, y), 10, Paint()..color = col);
      }
    }
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  Future<void> _onStyle() async {
    styleReady = true;
    final m = map;
    if (m == null) return;
    try {
      await m.addImage('nx-car', await vehiclePng());
      await m.addGeoJsonSource('nx-alts', _lines([]));
      await m.addLineLayer('nx-alts', 'nx-alts-line', const LineLayerProperties(lineColor: '#7C8AA8', lineWidth: 7.0, lineOpacity: 0.8, lineCap: 'round', lineJoin: 'round'));
      await m.addGeoJsonSource('nx-route', _lines([]));
      await m.addLineLayer('nx-route', 'nx-route-casing', const LineLayerProperties(lineColor: '#0A2F66', lineWidth: 13.0, lineCap: 'round', lineJoin: 'round'));
      await m.addLineLayer('nx-route', 'nx-route-line', const LineLayerProperties(lineColor: '#2F9BFF', lineWidth: 8.5, lineCap: 'round', lineJoin: 'round'));
      await m.addImage('nx-cam', await _poiIcon('cam'));
      await m.addImage('nx-light', await _poiIcon('light'));
      await m.addGeoJsonSource('nx-pois', _pois());
      await m.addSymbolLayer('nx-pois', 'nx-pois-icons',
          const SymbolLayerProperties(iconImage: ['get', 'icon'], iconSize: 0.55, iconAllowOverlap: true, iconIgnorePlacement: true));
      await m.addGeoJsonSource('nx-car', _point(null, 0));
      await m.addSymbolLayer(
          'nx-car',
          'nx-car-icon',
          const SymbolLayerProperties(
              iconImage: 'nx-car', iconSize: 0.7, iconRotate: ['get', 'b'], iconRotationAlignment: 'map', iconPitchAlignment: 'map', iconAllowOverlap: true, iconIgnorePlacement: true));
    } catch (e) {
      debugPrint('layers $e');
    }
    await _drawRoutes();
    if (mode == Mode.preview) await _fit();
    if (mode == Mode.explore && me != null) await m.animateCamera(CameraUpdate.newLatLngZoom(me!, 15.5));
    debugPrint('NAVIX_NATIVE_READY');
  }

  Future<void> _drawRoutes() async {
    final m = map;
    if (m == null || !styleReady) return;
    try {
      await m.setGeoJsonSource('nx-alts', _lines(mode == Mode.preview ? [for (var i = 0; i < routes.length; i++) if (i != sel) routes[i].line.pts] : []));
      final main = mode == Mode.drive && route != null ? route!.line.from(along) : (mode == Mode.preview && routes.isNotEmpty ? routes[sel].line.pts : <LatLng>[]);
      await m.setGeoJsonSource('nx-route', _lines(main.length > 1 ? [main] : []));
    } catch (_) {}
  }

  Future<void> _fit() async {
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
    await m.animateCamera(CameraUpdate.newLatLngBounds(LatLngBounds(southwest: LatLng(s, w), northeast: LatLng(n, e)), left: 40, right: 40, top: 110, bottom: h * 0.45));
  }

  // ---------------- search and routes ----------------
  Future<void> openSearch({String? kind}) async {
    final place = await showModalBottomSheet<Place>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => SearchSheet(near: me ?? kBaghdad, pal: pal, kind: kind),
    );
    if (place != null) await planTo(place);
  }

  Future<void> planTo(Place p) async {
    setState(() {
      dest = p;
      routes = [];
      loading = true;
      mode = Mode.preview;
      tab = 0;
    });
    try {
      final rs = await _routesTo(me ?? kBaghdad, p.ll, alts: cfg.b('showAlts'));
      if (!mounted) return;
      final rec = cfg.list('recent')..removeWhere((x) => x['name'] == p.name);
      if (p.name != 'سيارتي') {
        cfg.setList('recent', [
          {'name': p.name, 'sub': p.sub, 'lat': p.ll.latitude, 'lng': p.ll.longitude},
          ...rec
        ].take(15).toList());
      }
      setState(() {
        routes = rs;
        sel = 0;
      });
      await _drawRoutes();
      await _fit();
    } catch (_) {
      _toast('ما گدرت أحسب المسار. تأكد من الإنترنت');
      if (mounted) setState(() => mode = Mode.browse);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  /// Routes with the driver's settings: what to avoid and which route comes first.
  Future<List<RouteInfo>> _routesTo(LatLng a, LatLng b, {bool alts = true, double? bearing}) async {
    final rs = await fetchRoutes(a, b,
        alts: alts,
        bearing: bearing,
        exclude: [if (cfg.b('avoidTolls')) 'toll', if (cfg.b('avoidHighways')) 'motorway'],
        noUturn: cfg.b('avoidUturn') || cfg.s('style') == 'comfort');
    int turns(RouteInfo r) => r.steps.where((s) => s.type != 'depart' && s.type != 'arrive' && s.modifier != 'straight').length;
    switch (cfg.s('routePref')) {
      case 'shortest':
        rs.sort((x, y) => x.meters.compareTo(y.meters));
      case 'safest':
        rs.sort((x, y) => (turns(x) * 25 + x.seconds).compareTo(turns(y) * 25 + y.seconds));
    }
    return rs;
  }

  void select(int i) {
    setState(() => sel = i);
    _drawRoutes();
  }

  void closePreview() {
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
    final r = routes[sel];
    route = r;
    along = 0;
    said.clear();
    lineAt = -99;
    sim = simulate || me == null;
    following = true;
    hud.value = const DriveHud();
    setState(() {
      mode = Mode.drive;
      showPuck = false; // our own vehicle icon is drawn instead
    });
    WakelockPlus.enable();
    pois = [];
    camSaid.clear();
    limit = null;
    limitLL = null;
    drivenM = 0;
    oversThisTrip = 0;
    fatigueSaid = 0;
    driveStart = DateTime.now();
    lastLL = me;
    gpsAlong = 0;
    gpsOff = 0;
    gpsSpd = mySpeed;
    gpsAt = DateTime.now();
    gpsLL = me;
    dispAlong = 0;
    dispLL = null;
    routePois(r).then((ps) {
      if (route != r) return;
      pois = ps;
      map?.setGeoJsonSource('nx-pois', _pois());
    }).catchError((_) {});
    await map?.updateMyLocationTrackingMode(MyLocationTrackingMode.none);
    await _drawRoutes();
    final first = r.steps.firstWhere((s) => s.type != 'depart', orElse: () => r.steps.last);
    speaker.say('لنبدأ. بعد ${distText(first.along)}، ${stepText(first)}', urgent: true, kind: 'info');
    if (!sim && cfg.b('crash')) _watchCrash();
    dispBearing = brg(r.line.at(0), r.line.at(20));
    var v = 0.0, d = 0.0;
    var last = DateTime.now();
    loopTimer?.cancel();
    // one smooth 30 fps loop moves the vehicle and the camera, for real driving and the simulation
    loopTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final rt = route;
      if (rt == null || mode != Mode.drive) return;
      final now = DateTime.now(), dt = now.difference(last).inMicroseconds / 1e6;
      last = now;
      LatLng p;
      double target;
      if (sim) {
        v = math.min(v + 3 * dt, 13.9);
        d = math.min(rt.line.length, d + v * dt * 2); // twice real speed
        dispAlong = d;
        p = rt.line.at(d);
        target = brg(p, rt.line.at(math.min(rt.line.length, d + 18)));
      } else {
        final g = gpsLL;
        if (g == null) return;
        if (gpsOff > 30) {
          // away from the route: follow the real position
          final from = dispLL ?? g, f = math.min(1.0, dt * 4);
          p = LatLng(from.latitude + (g.latitude - from.latitude) * f, from.longitude + (g.longitude - from.longitude) * f);
          target = myCourse ?? dispBearing;
        } else {
          // on the route: glide along it between GPS fixes
          final pred = gpsAlong + gpsSpd * math.min(2.0, now.difference(gpsAt).inMilliseconds / 1000);
          if ((pred - dispAlong).abs() > 80) dispAlong = pred;
          dispAlong += (pred - dispAlong) * math.min(1.0, dt * 3);
          dispAlong = dispAlong.clamp(0.0, rt.line.length);
          p = rt.line.at(dispAlong);
          final ahead = rt.line.at(math.min(rt.line.length, dispAlong + 18));
          target = hav(p, ahead) > 2 ? brg(p, ahead) : dispBearing;
        }
      }
      dispLL = p;
      dispBearing = (dispBearing + angDiff(dispBearing, target) * math.min(1.0, dt * 4) + 360) % 360;
      // never queue map commands: skip a frame if the previous one is still being drawn
      if (!carBusy) {
        carBusy = true;
        map?.setGeoJsonSource('nx-car', _point(p, dispBearing)).whenComplete(() => carBusy = false);
      }
      if (following && !camBusy) {
        camBusy = true;
        map
            ?.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(target: p, zoom: 17, bearing: cfg.b('northUp') ? 0 : dispBearing, tilt: threeD ? 55 : 0)))
            .whenComplete(() => camBusy = false);
      }
      if (sim) _drive(p, v, dispBearing, simAlong: d);
    });
    if (!sim) _drive(me!, mySpeed, myCourse);
  }

  /// A hard hit while moving → ask "are you OK?" before anything else.
  void _watchCrash() {
    accSub?.cancel();
    try {
      accSub = userAccelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen((e) {
        final g = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
        if (g > 35 && gpsSpd * 3.6 > 20 && !crashOpen && mode == Mode.drive) _crashDialog();
      });
    } catch (_) {}
  }

  Future<void> _crashDialog() async {
    crashOpen = true;
    speaker.say('هل أنت بخير؟', urgent: true, force: true);
    var left = 30;
    Timer? t;
    final help = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        t ??= Timer.periodic(const Duration(seconds: 1), (_) {
          left--;
          if (left <= 0) {
            t?.cancel();
            if (Navigator.of(c).canPop()) Navigator.of(c).pop(true);
          } else {
            setD(() {});
          }
        });
        return AlertDialog(
          title: const Text('هل أنت بخير؟'),
          content: Text('حسّينا بصدمة قوية.${cfg.b('sos') ? ' إذا ما رديت خلال $left ثانية، نجهزلك رسالة طوارئ بموقعك.' : ''}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('أحتاج مساعدة', style: TextStyle(color: Color(0xFFEF4444)))),
            FilledButton(onPressed: () => Navigator.pop(c, false), child: const Text('أنا بخير')),
          ],
        );
      }),
    );
    t?.cancel();
    crashOpen = false;
    if (help == true && (cfg.b('sos') || left > 0)) _sendSos();
  }

  Future<void> _sendSos() async {
    final cs = cfg.list('contacts');
    final p = me;
    final where = p != null ? 'https://maps.google.com/?q=${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}' : '';
    if (cs.isEmpty) {
      _toast('ضيف جهات اتصال طوارئ من الإعدادات › السلامة');
      return;
    }
    final body = Uri.encodeComponent('🚨 صار عندي حادث وأحتاج مساعدة. موقعي: $where');
    try {
      await launchUrl(Uri.parse('sms:${cs.map((c) => c['phone']).join(',')}?body=$body'), mode: LaunchMode.externalApplication);
    } catch (_) {
      _toast('ما گدرت أفتح الرسائل');
    }
  }

  void _drive(LatLng p, double spd, double? course, {double? simAlong}) {
    final r = route;
    if (r == null || mode != Mode.drive) return;
    final pr = simAlong != null ? (simAlong, 0.0) : r.line.project(p, hint: along);
    along = pr.$1;
    final off = pr.$2;

    var k = r.steps.indexWhere((s) => s.along > along + 3 && s.type != 'depart');
    if (k < 0) k = r.steps.length - 1;
    final st = r.steps[k], next = k + 1 < r.steps.length ? r.steps[k + 1] : null;
    final toTurn = st.along - along;
    if (st.type == 'arrive' && toTurn < 25) {
      speaker.say('وصلت إلى وجهتك', urgent: true, kind: 'info');
      stopDrive(arrived: true);
      return;
    }
    // voice: one sentence at a time, never two for the same turn too close together
    if (toTurn < 420 && toTurn > 220 && !said.contains('$k:far')) {
      said.add('$k:far');
      speaker.say('بعد ${distText(toTurn)}، ${stepText(st)}', kind: 'far');
    } else if (toTurn <= 170 && toTurn > 60 && !said.contains('$k:near')) {
      said.addAll(['$k:near', '$k:far']);
      speaker.say('بعد ${distText(toTurn)}، ${stepText(st, short: true)}');
    } else if (toTurn <= 35 && !said.contains('$k:now')) {
      said.addAll(['$k:now', '$k:near', '$k:far']);
      final then = next != null && next.along - st.along < 120 && next.type != 'arrive' ? '، وبعدها ${stepText(next, short: true)}' : '';
      speaker.say('${stepText(st, short: true)} الآن$then', urgent: true);
    }
    // off route
    if (!sim && off > 40 && cfg.b('autoReroute')) {
      if (offSince.millisecondsSinceEpoch == 0) offSince = DateTime.now();
      if (DateTime.now().difference(offSince).inMilliseconds > 2500 && !rerouting && DateTime.now().difference(lastReroute).inSeconds > 8) _reroute(p, course);
    } else {
      offSince = DateTime.fromMillisecondsSinceEpoch(0);
    }
    if ((along - lineAt).abs() > 12) {
      lineAt = along;
      _drawRoutes();
    }
    // speed cameras ahead
    RoadPoi? cam;
    var camDist = 0.0;
    for (var i = 0; i < pois.length; i++) {
      final c = pois[i];
      if (!cfg.b('aCams')) break;
      if (c.kind != 'cam' || c.along < along - 5) continue;
      if (c.along - along > 600) break;
      cam = c;
      camDist = c.along - along;
      if (camDist < 450 && !camSaid.contains(i)) {
        camSaid.add(i);
        final lim = c.limit ?? limit;
        speaker.say('انتبه، كاميرا سرعة بعد ${distText(camDist)}${lim != null ? '، الحد $lim' : ''}', kind: 'alert');
      }
      break;
    }
    // speed limit of the current road (checked now and then)
    final t0 = DateTime.now();
    if (t0.difference(limitAt).inSeconds > 20 && (limitLL == null || hav(limitLL!, p) > 150)) {
      limitAt = t0;
      limitLL = p;
      speedLimitAt(p).then((v) {
        if (v != null) limit = v;
      }).catchError((_) {});
    }
    final kmh = spd * 3.6;
    final warn = cfg.s('speedWarn');
    if (warn != 'off' && limit != null && kmh > limit! + (int.tryParse(warn) ?? 0) + 1 && t0.difference(speedWarnAt).inSeconds > 45) {
      speedWarnAt = t0;
      if (!sim) oversThisTrip++;
      speaker.say('انتبه، تجاوزت السرعة المسموحة', kind: 'alert');
    }
    // tiredness: a reminder every two hours of driving
    if (cfg.b('fatigue') && !sim) {
      final hrs = t0.difference(driveStart).inMinutes ~/ 120;
      if (hrs > fatigueSaid) {
        fatigueSaid = hrs;
        speaker.say('صار لك ساعتين تسوق، خذ استراحة قصيرة', kind: 'alert');
        _toast('☕ صار لك ساعتين تسوق، خذ استراحة');
      }
    }
    final now = DateTime.now();
    if (now.difference(hudAt).inMilliseconds > 250) {
      hudAt = now;
      final remM = math.max(0.0, r.line.length - along);
      hud.value = DriveHud(
          toTurn: math.max(0, toTurn),
          remM: remM,
          remS: r.meters > 0 ? r.seconds * remM / r.meters : 0,
          speed: spd,
          step: st,
          next: next,
          following: following,
          rerouting: rerouting,
          limit: limit,
          cam: cam,
          camDist: camDist);
    }
  }

  Future<void> _reroute(LatLng p, double? course) async {
    if (dest == null) return;
    rerouting = true;
    lastReroute = DateTime.now();
    speaker.say('خرجت عن المسار، جارٍ حساب مسار جديد', urgent: true, kind: 'info');
    try {
      final rs = await _routesTo(p, dest!.ll, alts: false, bearing: course);
      route = rs.first;
      routes = rs;
      sel = 0;
      along = 0;
      gpsAlong = 0;
      dispAlong = 0;
      gpsOff = 0;
      said.clear();
      lineAt = -99;
      await _drawRoutes();
      speaker.say('تم تحديث المسار', kind: 'info');
    } catch (_) {
      lastReroute = DateTime.now().subtract(const Duration(seconds: 5));
    } finally {
      rerouting = false;
    }
  }

  void stopDrive({bool arrived = false}) {
    simTimer?.cancel();
    simTimer = null;
    loopTimer?.cancel();
    loopTimer = null;
    accSub?.cancel();
    accSub = null;
    if (!sim && drivenM > 300) {
      final n = DateTime.now();
      cfg.set('trips', cfg.g<int>('trips') + 1);
      cfg.set('km', cfg.g<double>('km') + drivenM / 1000);
      cfg.set('overs', cfg.g<int>('overs') + oversThisTrip);
      cfg.setList('tripLog', [
        ...cfg.list('tripLog'),
        {'d': '${n.year}/${n.month}/${n.day}', 'to': dest?.name ?? '', 'm': drivenM.round(), 'min': n.difference(driveStart).inMinutes}
      ].reversed.take(100).toList().reversed.toList());
    }
    WakelockPlus.disable();
    map?.setGeoJsonSource('nx-car', _point(null, 0));
    pois = [];
    map?.setGeoJsonSource('nx-pois', _pois());
    map?.updateMyLocationTrackingMode(MyLocationTrackingMode.none);
    setState(() {
      showPuck = true;
      mode = Mode.browse;
      route = null;
      routes = [];
      dest = null;
    });
    _drawRoutes();
    if (arrived) _toast(cfg.b('nCar') ? '🏁 وصلت! احفظ مكان سيارتك من "سيارتي"' : '🏁 وصلت إلى وجهتك');
    recenter();
  }

  void recenter() {
    following = true;
    if (mode == Mode.drive && route != null) {
      hud.value = hud.value.copy(following: true);
      return;
    }
    map?.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(target: me ?? kBaghdad, zoom: 15.5, bearing: 0, tilt: 0)));
  }

  void _stopFollowing() {
    if (mode != Mode.drive || !following) return;
    following = false;
    hud.value = hud.value.copy(following: false);
  }

  void setVoice(bool v) {
    cfg.set('voiceMode', v ? 'normal' : 'off');
    if (!v) speaker.stop();
  }

  Future<void> openTelegram([String? text]) async {
    final q = text != null ? Uri.encodeComponent(text) : null;
    final app = Uri.parse('tg://resolve?domain=G6_vip${q != null ? '&text=$q' : ''}');
    final web = Uri.parse('https://t.me/G6_vip${q != null ? '?text=$q' : ''}');
    try {
      if (await launchUrl(app, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    try {
      await launchUrl(web, mode: LaunchMode.externalApplication);
    } catch (_) {
      _toast('ما گدرت أفتح تليكرام');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) Updater.i.check(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    posSub?.cancel();
    simTimer?.cancel();
    loopTimer?.cancel();
    accSub?.cancel();
    clock?.cancel();
    cfg.removeListener(_applyCfg);
    super.dispose();
  }

  // ---------------- UI ----------------
  Widget _map({required bool home, required EdgeInsets pad}) {
    final style = styleStr ?? (mapKind == 'light' ? MapStyles.light : MapStyles.dark);
    return MapLibreMap(
      key: ValueKey('${home ? 'h' : 'f'}${style.hashCode}'),
      styleString: style,
      initialCameraPosition: CameraPosition(target: me ?? kBaghdad, zoom: home ? 14.8 : 15.5, tilt: threeD ? 50 : 0),
      onMapCreated: (c) {
        if (home) {
          homeMap = c;
          homeStyleReady = false;
        } else {
          map = c;
          styleReady = false;
        }
      },
      onStyleLoadedCallback: home ? _onHomeStyle : _onStyle,
      myLocationEnabled: home ? !cfg.b('vHome') : showPuck,
      myLocationRenderMode: MyLocationRenderMode.gps,
      compassEnabled: !home,
      compassViewPosition: CompassViewPosition.topLeft,
      compassViewMargins: math.Point(18, pad.top + 160),
      attributionButtonPosition: AttributionButtonPosition.bottomLeft,
      attributionButtonMargins: const math.Point(6, 6),
      logoEnabled: false,
      tiltGesturesEnabled: !home,
      onCameraTrackingDismissed: home ? null : _stopFollowing,
      onMapClick: home
          ? null
          : (pt, ll) {
              if (mode == Mode.drive && sim) _stopFollowing();
              if (mode != Mode.preview || routes.length < 2) return;
              var best = sel, bd = double.infinity;
              for (var i = 0; i < routes.length; i++) {
                final d = routes[i].line.project(ll).$2;
                if (d < bd) {
                  bd = d;
                  best = i;
                }
              }
              if (bd < 150) select(best);
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    final full = mode != Mode.browse;
    return PopScope(
      canPop: mode == Mode.browse && tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (mode == Mode.drive) {
          stopDrive();
        } else if (mode == Mode.preview) {
          closePreview();
        } else if (mode == Mode.explore) {
          setState(() => mode = Mode.browse);
        } else if (tab != 0) {
          setState(() => tab = 0);
        }
      },
      child: Scaffold(
        backgroundColor: pal.bg,
        body: Stack(children: [
          if (full)
            RepaintBoundary(
              child: Listener(
                // a finger on the map while driving = the driver wants to look around
                onPointerMove: (e) {
                  if (mode == Mode.drive && e.delta.distance > 2) _stopFollowing();
                },
                child: _map(home: false, pad: pad),
              ),
            ),
          if (mode == Mode.browse && tab == 0) Positioned.fill(child: _homePage(pad)),
          if (mode == Mode.explore) ..._explore(pad),
          if (mode == Mode.preview) ..._preview(pad),
          if (mode == Mode.drive) _driveUi(pad),
          if (mode == Mode.browse && tab == 1) Positioned.fill(child: ProfilePage(shell: this)),
          if (mode == Mode.browse) Positioned(left: 0, right: 0, bottom: 0, child: _bottomBar(pad)),
        ]),
      ),
    );
  }

  BoxDecoration _glass({double r = 20}) => BoxDecoration(
        color: pal.surface.withValues(alpha: .94),
        borderRadius: BorderRadius.circular(r),
        border: Border.all(color: pal.glassB),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))],
      );

  Widget _brand(double size) => ShaderMask(
        shaderCallback: (r) => const LinearGradient(colors: [Pal.blue, Pal.purple, Color(0xFF00E5FF)], stops: [0, .55, 1]).createShader(r),
        child: Text('Navix', textDirection: TextDirection.ltr, style: TextStyle(fontSize: size, fontWeight: FontWeight.w900, letterSpacing: 1, color: Colors.white)),
      );

  Widget _circleBtn(IconData ic, VoidCallback onTap, {String? label}) => Material(
        color: pal.surface.withValues(alpha: .95),
        shape: CircleBorder(side: BorderSide(color: pal.glassB)),
        elevation: 4,
        child: InkWell(customBorder: const CircleBorder(), onTap: onTap, child: SizedBox(width: 50, height: 50, child: Icon(ic, color: pal.text, semanticLabel: label))),
      );

  Widget _homePage(EdgeInsets pad) {
    final h = DateTime.now().hour;
    final w = MediaQuery.of(context).size.width;
    final actions = <(IconData, String, Color, VoidCallback)>[
      (Icons.navigation_outlined, 'ملاحة', Pal.blue, () => openSearch()),
      (Icons.view_in_ar_outlined, 'AR Drive', Pal.purple, () => _toast('الواقع المعزز ينضاف للنسخة الأصلية بالمرحلة الجاية')),
      (Icons.local_gas_station_outlined, 'وقود', const Color(0xFFEA580C), () => openSearch(kind: 'amenity:fuel')),
      (Icons.local_parking, 'مواقف', Pal.green, () => openSearch(kind: 'amenity:parking')),
    ];
    Widget mapBtn(IconData ic, VoidCallback f, String label) => Material(
          color: pal.surface,
          shape: CircleBorder(side: BorderSide(color: pal.glassB)),
          child: InkWell(customBorder: const CircleBorder(), onTap: f, child: SizedBox(width: 42, height: 42, child: Icon(ic, size: 20, color: pal.text, semanticLabel: label))),
        );
    return Container(
      color: pal.bg,
      child: ListView(padding: EdgeInsets.fromLTRB(16, pad.top + 14, 16, pad.bottom + 120), children: [
        Row(children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _brand(34),
            Text(h < 12 ? 'صباح الخير، جاهز للانطلاق؟' : 'مساء الخير، جاهز للانطلاق؟', style: TextStyle(color: pal.muted, fontSize: 15)),
          ]),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: pal.glass, borderRadius: BorderRadius.circular(16), border: Border.all(color: pal.glassB)),
            child: Text('☀️ 24°', textDirection: TextDirection.ltr, style: TextStyle(color: pal.text, fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 14),
        InkWell(
          onTap: openSearch,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(color: pal.glass, borderRadius: BorderRadius.circular(20), border: Border.all(color: pal.glassB)),
            child: Row(children: [
              Icon(Icons.search, color: pal.muted),
              const SizedBox(width: 10),
              Text('إلى أين؟', style: TextStyle(color: pal.muted, fontSize: 17)),
              const Spacer(),
              Container(width: 40, height: 40, decoration: BoxDecoration(color: Pal.blue.withValues(alpha: .15), shape: BoxShape.circle), child: const Icon(Icons.mic_none, color: Pal.blue, size: 20)),
            ]),
          ),
        ),
        UpdateBanner(pal: pal),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            height: w > 600 ? 460 : 260,
            child: Stack(children: [
              Positioned.fill(child: _map(home: true, pad: pad)),
              Positioned(
                top: 10,
                right: 10,
                child: Container(
                  decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: pal.glassB)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final (lbl, v) in [('2D', false), ('3D', true)])
                      InkWell(
                        onTap: () => setThreeD(v),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(color: threeD == v ? pal.accent : Colors.transparent, borderRadius: BorderRadius.circular(10)),
                          child: Text(lbl, style: TextStyle(fontWeight: FontWeight.w800, color: threeD == v ? const Color(0xFF04111A) : pal.text)),
                        ),
                      ),
                  ]),
                ),
              ),
              Positioned(top: 10, left: 10, child: mapBtn(Icons.open_in_full, () => setState(() => mode = Mode.explore), 'full map')),
              Positioned(bottom: 10, left: 10, child: mapBtn(Icons.my_location, () => homeMap?.animateCamera(CameraUpdate.newLatLngZoom(me ?? kBaghdad, 15)), 'my location')),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        Row(children: [
          for (final a in actions)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: InkWell(
                  onTap: a.$4,
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    height: 84,
                    decoration: BoxDecoration(color: pal.glass, borderRadius: BorderRadius.circular(20), border: Border.all(color: pal.glassB)),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(a.$1, color: a.$3, size: 28),
                      const SizedBox(height: 6),
                      Text(a.$2, style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 18),
        Text('سيارتي', style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        InkWell(
          onTap: () {
            final c = carSpot;
            if (c != null) {
              planTo(Place('سيارتي', '', c));
            } else {
              saveCarSpot();
            }
          },
          onLongPress: saveCarSpot,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: pal.glass, borderRadius: BorderRadius.circular(20), border: Border.all(color: pal.glassB)),
            child: Row(children: [
              Container(width: 44, height: 44, decoration: BoxDecoration(color: Pal.purple.withValues(alpha: .15), borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.directions_car, color: Pal.purple)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(carSpot == null ? 'احفظ مكان سيارتك' : 'روح لسيارتك', style: TextStyle(color: pal.text, fontWeight: FontWeight.w700)),
                  Text(carSpot == null ? 'اضغط حتى يتحفظ مكانك الحالي' : 'اضغط مطولاً حتى تحفظ مكان جديد', style: TextStyle(color: pal.muted, fontSize: 12)),
                ]),
              ),
              Icon(Icons.chevron_left, color: pal.muted),
            ]),
          ),
        ),
      ]),
    );
  }

  List<Widget> _explore(EdgeInsets pad) => [
        Positioned(top: pad.top + 12, right: 14, child: _circleBtn(Icons.close, () => setState(() => mode = Mode.browse), label: 'close')),
        Positioned(bottom: pad.bottom + 100, left: 14, child: _circleBtn(Icons.my_location, recenter, label: 'my location')),
        Positioned(
          left: 14,
          right: 14,
          bottom: pad.bottom + 20,
          child: InkWell(
            onTap: openSearch,
            borderRadius: BorderRadius.circular(30),
            child: Container(
              height: 60,
              decoration: _glass(r: 30),
              child: Row(children: [
                const SizedBox(width: 18),
                Icon(Icons.search, color: pal.accent),
                const SizedBox(width: 10),
                Text('إلى أين؟', style: TextStyle(color: pal.muted, fontSize: 17)),
              ]),
            ),
          ),
        ),
      ];

  Widget _bottomBar(EdgeInsets pad) {
    Widget item(int i, IconData ic, String label) => Expanded(
          child: InkWell(
            onTap: () => setState(() => tab = i),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(ic, color: tab == i ? pal.accent : pal.muted),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tab == i ? pal.accent : pal.muted)),
            ]),
          ),
        );
    return SizedBox(
      height: 92 + pad.bottom,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(
          top: 14,
          child: Container(
            decoration: BoxDecoration(color: pal.surface, border: Border(top: BorderSide(color: pal.glassB))),
            padding: EdgeInsets.only(bottom: pad.bottom + 6, top: 8),
            child: Row(children: [item(0, Icons.home_outlined, 'الرئيسية'), const SizedBox(width: 90), item(1, Icons.person_outline, 'حسابي')]),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Center(
            child: GestureDetector(
              onTap: () => openSearch(),
              child: Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(colors: [Pal.blue, Color(0xFF00E5FF)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                  border: Border.all(color: pal.bg, width: 6),
                  boxShadow: const [BoxShadow(color: Color(0x592F7BFF), blurRadius: 24, offset: Offset(0, 8))],
                ),
                child: const Center(child: Text('GO', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Colors.white))),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  List<Widget> _preview(EdgeInsets pad) => [
        Positioned(top: pad.top + 12, right: 14, child: _circleBtn(Icons.close, closePreview, label: 'close')),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(16, 10, 16, pad.bottom + 14),
            decoration: BoxDecoration(color: pal.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(26)), border: Border(top: BorderSide(color: pal.glassB))),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: pal.glassB, borderRadius: BorderRadius.circular(3)))),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: Text('📍 ${dest?.name ?? ''}', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: pal.text), maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (routes.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(color: Pal.green.withValues(alpha: .15), borderRadius: BorderRadius.circular(10)),
                    child: Text('${routes.length} مسارات', style: const TextStyle(color: Pal.green, fontWeight: FontWeight.w700, fontSize: 12)),
                  ),
              ]),
              const SizedBox(height: 12),
              if (loading) const Padding(padding: EdgeInsets.all(22), child: Center(child: CircularProgressIndicator())),
              for (var i = 0; i < routes.length; i++) _routeCard(i),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: Pal.blue, foregroundColor: Colors.white, minimumSize: const Size.fromHeight(56), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
                    onPressed: routes.isEmpty ? null : () => startDrive(),
                    child: const Text('ابدأ الرحلة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        foregroundColor: pal.text, minimumSize: const Size.fromHeight(56), side: BorderSide(color: pal.glassB), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
                    onPressed: routes.isEmpty ? null : () => startDrive(simulate: true),
                    child: const Text('محاكاة'),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ];

  Widget _routeCard(int i) {
    final r = routes[i], on = i == sel;
    final turns = r.steps.where((s) => s.type != 'depart' && s.type != 'arrive' && s.modifier != 'straight').length;
    final ix = i.clamp(0, 2);
    final label = [const {'shortest': 'الأقصر', 'safest': 'الأكثر أماناً'}[cfg.s('routePref')] ?? 'الأسرع', 'بديل', 'بديل'][ix];
    final color = [Pal.green, const Color(0xFFF59E0B), pal.muted][ix];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () => select(i),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: on ? pal.accent.withValues(alpha: .10) : pal.glass,
            border: Border.all(color: on ? pal.accent : pal.glassB, width: on ? 2 : 1),
          ),
          child: Row(children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: color.withValues(alpha: .15), borderRadius: BorderRadius.circular(8)),
                child: Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: 6),
              Text('${distText(r.meters)} · $turns منعطفات', style: TextStyle(color: pal.muted, fontSize: 13)),
            ]),
            const Spacer(),
            Text('${(r.seconds / 60).round()}', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: pal.text)),
            Text(' د', style: TextStyle(fontSize: 16, color: pal.muted)),
          ]),
        ),
      ),
    );
  }

  Widget _driveUi(EdgeInsets pad) => Positioned.fill(
        child: ValueListenableBuilder<DriveHud>(
          valueListenable: hud,
          builder: (_, h, __) {
            final st = h.step;
            final eta = DateTime.now().add(Duration(seconds: h.remS.round()));
            return Stack(children: [
              if (st != null)
                Positioned(
                  top: pad.top + 10,
                  left: 12,
                  right: 12,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [Color(0xFF2F7BFF), Color(0xFF1E5FE0)]),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 20, offset: Offset(0, 8))],
                      ),
                      child: Row(children: [
                        SizedBox(width: 58, child: Text(stepIcon(st), textAlign: TextAlign.center, style: const TextStyle(fontSize: 46, color: Colors.white, fontWeight: FontWeight.w900, height: 1))),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(distText(h.toTurn), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: Colors.white, height: 1.1)),
                            Text(stepText(st), style: const TextStyle(fontSize: 16, color: Colors.white), maxLines: 2, overflow: TextOverflow.ellipsis),
                          ]),
                        ),
                        IconButton(onPressed: () => setVoice(!speaker.enabled), icon: Icon(speaker.enabled ? Icons.volume_up : Icons.volume_off, color: Colors.white)),
                      ]),
                    ),
                    if (h.next != null && h.next!.along - st.along < 300 && h.next!.type != 'arrive')
                      Container(
                        margin: const EdgeInsets.only(top: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(color: const Color(0xFF1846A8), borderRadius: BorderRadius.circular(14)),
                        child: Text('ثم ${stepIcon(h.next!)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                      ),
                  ]),
                ),
              if (h.rerouting) Positioned(top: pad.top + 140, left: 0, right: 0, child: const Center(child: Chip(label: Text('جارٍ حساب مسار جديد…')))),
              if (h.cam != null && h.camDist < 450)
                Positioned(
                  top: pad.top + 150,
                  left: 12,
                  right: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: const Color(0xF2F59E0B), borderRadius: BorderRadius.circular(16)),
                    child: Row(children: [
                      const Text('📷', style: TextStyle(fontSize: 22)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text('كاميرا سرعة بعد ${distText(h.camDist)}${(h.cam!.limit ?? h.limit) != null ? ' · الحد ${h.cam!.limit ?? h.limit}' : ''}',
                              style: const TextStyle(color: Color(0xFF111111), fontWeight: FontWeight.w800, fontSize: 15))),
                    ]),
                  ),
                ),
              if (h.limit != null)
                Positioned(
                  left: 14,
                  bottom: pad.bottom + 196,
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white, border: Border.all(color: h.speed * 3.6 > h.limit! + 5 ? const Color(0xFFFF0000) : const Color(0xFFDC2626), width: 7)),
                    child: Center(child: Text('${h.limit}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF111111)))),
                  ),
                ),
              Positioned(
                left: 14,
                bottom: pad.bottom + 110,
                child: Container(
                  width: 74,
                  height: 74,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: pal.surface, border: Border.all(color: pal.glassB, width: 2), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 12)]),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text('${(h.speed * (kMiles ? 2.23694 : 3.6)).round()}', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: pal.text, height: 1)),
                    Text(kMiles ? 'mph' : 'km/h', style: TextStyle(fontSize: 11, color: pal.muted)),
                  ]),
                ),
              ),
              if (!h.following)
                Positioned(
                  bottom: pad.bottom + 118,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: Pal.blue, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14)),
                      onPressed: recenter,
                      icon: const Icon(Icons.navigation),
                      label: const Text('رجوع للمسار', style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: EdgeInsets.fromLTRB(20, 14, 16, pad.bottom + 14),
                  decoration: BoxDecoration(color: pal.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(24)), border: Border(top: BorderSide(color: pal.glassB))),
                  child: Row(children: [
                    Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text('${eta.hour.toString().padLeft(2, '0')}:${eta.minute.toString().padLeft(2, '0')}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Pal.green)),
                      Text('${(h.remS / 60).round()} د · ${distText(h.remM)}', style: TextStyle(color: pal.muted)),
                    ]),
                    const Spacer(),
                    FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: const Color(0x33EF4444), foregroundColor: const Color(0xFFFF6B6B), minimumSize: const Size(104, 52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                      onPressed: () => stopDrive(),
                      child: const Text('إنهاء', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                    ),
                  ]),
                ),
              ),
            ]);
          },
        ),
      );
}

// ---------------- search ----------------
class SearchSheet extends StatefulWidget {
  final LatLng near;
  final Pal pal;
  final String? kind;
  const SearchSheet({super.key, required this.near, required this.pal, this.kind});
  @override
  State<SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<SearchSheet> {
  final ctl = TextEditingController();
  Timer? deb;
  List<Place> res = [];
  bool busy = false;
  String? err;

  @override
  void initState() {
    super.initState();
    final k = widget.kind;
    if (k != null) _load(() => nearby(k, widget.near));
  }

  Future<void> _load(Future<List<Place>> Function() f) async {
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final r = await f();
      if (mounted) setState(() => res = r);
    } catch (_) {
      if (mounted) setState(() => err = 'ما گدرت أبحث، تأكد من الإنترنت');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _changed(String q) {
    deb?.cancel();
    if (q.trim().length < 2) return;
    deb = Timer(const Duration(milliseconds: 400), () => _load(() => searchPlaces(q.trim(), widget.near)));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.pal;
    final k = widget.kind;
    final icon = k == null ? Icons.place : (k.endsWith('fuel') ? Icons.local_gas_station : Icons.local_parking);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: Column(children: [
          const SizedBox(height: 10),
          Container(width: 44, height: 5, decoration: BoxDecoration(color: p.glassB, borderRadius: BorderRadius.circular(3))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: ctl,
              autofocus: k == null,
              onChanged: _changed,
              style: TextStyle(color: p.text),
              decoration: InputDecoration(
                hintText: k == null ? 'إلى أين؟' : (k.endsWith('fuel') ? 'محطات الوقود القريبة' : 'المواقف القريبة'),
                hintStyle: TextStyle(color: p.muted),
                prefixIcon: Icon(Icons.search, color: p.muted),
                suffixIcon: busy ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))) : null,
                filled: true,
                fillColor: p.raised,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide(color: p.glassB)),
              ),
            ),
          ),
          if (err != null) Text(err!, style: const TextStyle(color: Colors.orangeAccent)),
          Expanded(
            child: ListView.separated(
              itemCount: res.length,
              separatorBuilder: (_, __) => Divider(height: 1, color: p.glassB),
              itemBuilder: (_, i) {
                final pl = res[i];
                return ListTile(
                  leading: CircleAvatar(backgroundColor: Pal.blue.withValues(alpha: .15), child: Icon(icon, color: Pal.blue)),
                  title: Text(pl.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontWeight: FontWeight.w700)),
                  subtitle: Text([if (pl.sub.isNotEmpty) pl.sub, distText(hav(widget.near, pl.ll))].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted)),
                  onTap: () => Navigator.pop(context, pl),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}

// ---------------- profile, settings, support ----------------
