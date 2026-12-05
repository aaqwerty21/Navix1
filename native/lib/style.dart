import 'dart:convert';
import 'package:http/http.dart' as http;

/// Builds the map style the same way the web Navix does:
/// Arabic street names, optional 3D buildings, and a satellite hybrid mode.
class MapStyles {
  static final _cache = <String, Map<String, dynamic>>{};
  static const dark = 'https://tiles.openfreemap.org/styles/dark';
  static const light = 'https://tiles.openfreemap.org/styles/liberty';
  static const sat = 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';

  static Future<Map<String, dynamic>> _get(String url) async {
    final hit = _cache[url];
    if (hit != null) return jsonDecode(jsonEncode(hit)) as Map<String, dynamic>;
    final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    _cache[url] = j;
    return jsonDecode(jsonEncode(j)) as Map<String, dynamic>;
  }

  /// kind: 'dark' | 'light' | 'satellite'
  static Future<String> build(String kind, {bool threeD = false}) async {
    try {
      final st = await _get(kind == 'light' ? light : dark);
      final layers = (st['layers'] as List).cast<Map<String, dynamic>>();
      for (final l in layers) {
        final lay = (l['layout'] ??= <String, dynamic>{}) as Map<String, dynamic>;
        final paint = (l['paint'] ??= <String, dynamic>{}) as Map<String, dynamic>;
        final id = (l['id'] ?? '').toString();
        if (l['type'] == 'symbol' && lay['text-field'] != null && jsonEncode(lay['text-field']).contains('name')) {
          lay['text-field'] = ['coalesce', ['get', 'name:ar'], ['get', 'name']];
        }
        if (l['type'] == 'fill-extrusion') lay['visibility'] = threeD ? 'visible' : 'none';
        if (kind == 'satellite') {
          final t = l['type'];
          if (t == 'background' || t == 'fill' || t == 'raster' || t == 'hillshade') {
            lay['visibility'] = 'none';
          } else if (t == 'line') {
            if (RegExp('road|highway|street|transport|bridge|tunnel').hasMatch(id)) {
              final major = RegExp('motorway|trunk|primary|secondary|major').hasMatch(id);
              paint['line-color'] = RegExp('motorway|trunk').hasMatch(id) ? '#FFD36B' : (major ? '#FFF3C4' : '#FFFFFF');
              paint['line-opacity'] = major ? .75 : .45;
            } else if (RegExp('water|river|stream|canal').hasMatch(id)) {
              lay['visibility'] = 'none';
            }
          } else if (t == 'symbol' && lay['text-field'] != null) {
            paint['text-color'] = '#FFFFFF';
            paint['text-halo-color'] = 'rgba(0,0,0,0.85)';
            paint['text-halo-width'] = 1.6;
          }
        }
      }
      final sources = st['sources'] as Map<String, dynamic>;
      if (kind == 'satellite') {
        sources['nx-sat'] = {
          'type': 'raster',
          'tiles': [sat],
          'tileSize': 256,
          'maxzoom': 19,
          'attribution': 'Imagery © Esri, Maxar, Earthstar Geographics'
        };
        final first = layers.indexWhere((l) => l['type'] != 'background');
        layers.insert(first < 0 ? 0 : first, {'id': 'nx-sat', 'type': 'raster', 'source': 'nx-sat'});
      }
      final hasExt = layers.any((l) => l['type'] == 'fill-extrusion');
      final vec = sources.keys.firstWhere((k) => sources[k]['type'] == 'vector', orElse: () => '');
      if (!hasExt && vec.isNotEmpty) {
        layers.add({
          'id': 'nx-3d',
          'type': 'fill-extrusion',
          'source': vec,
          'source-layer': 'building',
          'minzoom': 14.5,
          'layout': {'visibility': threeD ? 'visible' : 'none'},
          'paint': {
            'fill-extrusion-color': kind == 'light' ? '#d9dee7' : (kind == 'satellite' ? '#e8e2d6' : '#1c2747'),
            'fill-extrusion-height': ['coalesce', ['get', 'render_height'], 12],
            'fill-extrusion-base': ['coalesce', ['get', 'render_min_height'], 0],
            'fill-extrusion-opacity': .85
          }
        });
      }
      st['layers'] = layers;
      return jsonEncode(st);
    } catch (_) {
      return kind == 'light' ? light : dark; // no internet yet: use the plain style
    }
  }
}
