import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'geo.dart';

const ua = {'User-Agent': 'NavixNative/3.0 (github.com/aaqwerty21/Navix1)'};

class Place {
  final String name, sub;
  final LatLng ll;
  Place(this.name, this.sub, this.ll);
}

Future<List<Place>> searchPlaces(String q, LatLng near) async {
  final u = Uri.parse('https://photon.komoot.io/api/?q=${Uri.encodeComponent(q)}&lat=${near.latitude}&lon=${near.longitude}&limit=10&lang=default');
  final r = await http.get(u, headers: ua).timeout(const Duration(seconds: 12));
  final j = jsonDecode(utf8.decode(r.bodyBytes));
  final out = <Place>[];
  for (final f in (j['features'] as List? ?? [])) {
    final p = f['properties'] ?? {}, c = f['geometry']?['coordinates'];
    if (c == null) continue;
    final name = (p['name'] ?? p['street'] ?? '').toString();
    if (name.isEmpty) continue;
    final sub = [p['street'], p['district'], p['city'] ?? p['county']].where((x) => x != null && x.toString().isNotEmpty && x != name).take(2).join('، ');
    out.add(Place(name, sub, LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())));
  }
  return out;
}

class NavStep {
  final String type, modifier, name;
  final int? exit;
  final double along, dist;
  final LatLng at;
  NavStep(this.type, this.modifier, this.name, this.exit, this.along, this.dist, this.at);
}

class RouteInfo {
  final RouteLine line;
  final double seconds, meters;
  final List<NavStep> steps;
  RouteInfo(this.line, this.seconds, this.meters, this.steps);
}

/// [exclude]: road classes to avoid ('toll', 'motorway'). If the server can't avoid them,
/// it falls back to a normal route rather than failing.
Future<List<RouteInfo>> fetchRoutes(LatLng a, LatLng b, {bool alts = true, double? bearing, List<String> exclude = const [], bool noUturn = false}) async {
  final path = '${a.longitude},${a.latitude};${b.longitude},${b.latitude}';
  final base = 'overview=full&geometries=geojson&steps=true&alternatives=${alts ? 3 : 'false'}${bearing != null ? '&bearings=${bearing.round()},60;&radiuses=60;unlimited' : ''}${noUturn ? '&continue_straight=true' : ''}';
  final tries = <String>[
    if (exclude.isNotEmpty) '$base&exclude=${exclude.join(',')}',
    if (exclude.length > 1) '$base&exclude=${exclude.first}',
    base,
  ];
  Object? last;
  for (final q in tries) {
    for (final host in ['https://router.project-osrm.org/route/v1/driving', 'https://routing.openstreetmap.de/routed-car/route/v1/driving']) {
      try {
        final r = await http.get(Uri.parse('$host/$path?$q'), headers: ua).timeout(const Duration(seconds: 15));
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        if (j['code'] != 'Ok') throw Exception(j['code']);
        return [for (final rt in j['routes']) _parse(rt)];
      } catch (e) {
        last = e;
      }
    }
  }
  throw Exception('route: $last');
}

RouteInfo _parse(Map rt) {
  final coords = [for (final c in rt['geometry']['coordinates']) LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())];
  final line = RouteLine(coords);
  final steps = <NavStep>[];
  var along = 0.0;
  for (final leg in rt['legs']) {
    for (final s in leg['steps']) {
      final m = s['maneuver'];
      final loc = m['location'];
      final at = LatLng((loc[1] as num).toDouble(), (loc[0] as num).toDouble());
      final proj = line.project(at, hint: along).$1;
      steps.add(NavStep(m['type'] ?? '', m['modifier'] ?? '', (s['name'] ?? '').toString(), m['exit'], proj, (s['distance'] as num).toDouble(), at));
      along = proj;
    }
  }
  return RouteInfo(line, (rt['duration'] as num).toDouble(), (rt['distance'] as num).toDouble(), steps);
}

/// Arabic turn instruction.
String stepText(NavStep s, {bool short = false}) {
  final onto = s.name.isNotEmpty && !short ? ' إلى ${s.name}' : '';
  switch (s.type) {
    case 'arrive':
      return 'وصلت إلى وجهتك';
    case 'depart':
      return 'انطلق${s.name.isNotEmpty ? ' على ${s.name}' : ''}';
    case 'roundabout':
    case 'rotary':
      return 'بالدوّار خذ المخرج ${s.exit ?? 1}$onto';
  }
  switch (s.modifier) {
    case 'right':
      return 'انعطف يميناً$onto';
    case 'left':
      return 'انعطف يساراً$onto';
    case 'slight right':
      return 'ابقَ على اليمين$onto';
    case 'slight left':
      return 'ابقَ على اليسار$onto';
    case 'sharp right':
      return 'انعطف بحدة يميناً$onto';
    case 'sharp left':
      return 'انعطف بحدة يساراً$onto';
    case 'uturn':
      return 'استدر للخلف';
    default:
      return 'استمر$onto';
  }
}

String stepIcon(NavStep s) {
  if (s.type == 'arrive') return '🏁';
  if (s.type == 'roundabout' || s.type == 'rotary') return '⟳';
  if (s.modifier.contains('right')) return '↱';
  if (s.modifier.contains('left')) return '↰';
  if (s.modifier == 'uturn') return '↶';
  return '↑';
}

/// Set from the settings: show distances in miles and feet.
bool kMiles = false;

String distText(double m) {
  if (kMiles) {
    final mi = m / 1609.344;
    if (mi >= 0.2) return '${mi.toStringAsFixed(mi >= 10 ? 0 : 1)} ميل';
    return '${(m * 3.28084 / 50).round() * 50} قدم';
  }
  if (m >= 1000) return '${(m / 1000).toStringAsFixed(m >= 10000 ? 0 : 1)} كم';
  return '${(m / 10).round() * 10} م';
}

/// Nearby places of one kind (fuel, parking) around [near].
Future<List<Place>> nearby(String osmTag, LatLng near) async {
  final u = Uri.parse('https://photon.komoot.io/api/?q=${Uri.encodeComponent(osmTag.split(':').last)}&osm_tag=$osmTag&lat=${near.latitude}&lon=${near.longitude}&limit=15&lang=default&location_bias_scale=0.9&zoom=14');
  final r = await http.get(u, headers: ua).timeout(const Duration(seconds: 12));
  final j = jsonDecode(utf8.decode(r.bodyBytes));
  final out = <Place>[];
  for (final f in (j['features'] as List? ?? [])) {
    final p = f['properties'] ?? {}, c = f['geometry']?['coordinates'];
    if (c == null) continue;
    final ll = LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble());
    final name = (p['name'] ?? (osmTag.endsWith('fuel') ? 'محطة وقود' : 'موقف سيارات')).toString();
    out.add(Place(name, [p['street'], p['district'] ?? p['city']].where((x) => x != null).join('، '), ll));
  }
  out.sort((a, b) => hav(near, a.ll).compareTo(hav(near, b.ll)));
  return out;
}

class RoadPoi {
  final String kind; // cam | light
  final LatLng ll;
  final double along;
  final int? limit;
  RoadPoi(this.kind, this.ll, this.along, this.limit);
}

/// Speed cameras and traffic lights along a route (from OpenStreetMap).
Future<List<RoadPoi>> routePois(RouteInfo r) async {
  double s = 90, w = 180, n = -90, e = -180;
  for (final p in r.line.pts) {
    if (p.latitude < s) s = p.latitude;
    if (p.latitude > n) n = p.latitude;
    if (p.longitude < w) w = p.longitude;
    if (p.longitude > e) e = p.longitude;
  }
  final q = '[out:json][timeout:20];node($s,$w,$n,$e)[highway~"^(speed_camera|traffic_signals)\$"];out 400;';
  final res = await http.post(Uri.parse('https://overpass-api.de/api/interpreter'), body: {'data': q}, headers: ua).timeout(const Duration(seconds: 25));
  final j = jsonDecode(utf8.decode(res.bodyBytes));
  final out = <RoadPoi>[];
  for (final el in (j['elements'] as List? ?? [])) {
    final ll = LatLng((el['lat'] as num).toDouble(), (el['lon'] as num).toDouble());
    final pr = r.line.project(ll);
    if (pr.$2 > 25) continue;
    final t = el['tags'] ?? {};
    out.add(RoadPoi(t['highway'] == 'speed_camera' ? 'cam' : 'light', ll, pr.$1, int.tryParse('${t['maxspeed'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), ''))));
  }
  out.sort((a, b) => a.along.compareTo(b.along));
  return out;
}

/// Speed limit of the road near a point, from OpenStreetMap (km/h), or null.
Future<int?> speedLimitAt(LatLng p) async {
  final q = '[out:json][timeout:10];way(around:25,${p.latitude},${p.longitude})[highway][maxspeed];out tags 3;';
  final res = await http.post(Uri.parse('https://overpass-api.de/api/interpreter'), body: {'data': q}, headers: ua).timeout(const Duration(seconds: 12));
  final j = jsonDecode(utf8.decode(res.bodyBytes));
  for (final el in (j['elements'] as List? ?? [])) {
    final v = int.tryParse('${el['tags']?['maxspeed'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), ''));
    if (v != null) return v;
  }
  return null;
}

/// Typical limit by road type when the map has none.
int defaultLimit(String roadName) => 50;
