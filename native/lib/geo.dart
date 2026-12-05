import 'dart:math' as math;
import 'package:maplibre_gl/maplibre_gl.dart';

const _r = 6371000.0;
double rad(double d) => d * math.pi / 180;
double deg(double r) => r * 180 / math.pi;

/// Distance in metres between two points.
double hav(LatLng a, LatLng b) {
  final dLat = rad(b.latitude - a.latitude), dLon = rad(b.longitude - a.longitude);
  final h = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(a.latitude)) * math.cos(rad(b.latitude)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * _r * math.asin(math.min(1, math.sqrt(h.toDouble())));
}

/// Bearing in degrees (0 = north, clockwise).
double brg(LatLng a, LatLng b) {
  final y = math.sin(rad(b.longitude - a.longitude)) * math.cos(rad(b.latitude));
  final x = math.cos(rad(a.latitude)) * math.sin(rad(b.latitude)) - math.sin(rad(a.latitude)) * math.cos(rad(b.latitude)) * math.cos(rad(b.longitude - a.longitude));
  return (deg(math.atan2(y, x)) + 360) % 360;
}

double angDiff(double a, double b) => ((b - a + 540) % 360) - 180;

/// A polyline with cumulative distances, for projecting a position onto the route.
class RouteLine {
  final List<LatLng> pts;
  final List<double> cum;
  RouteLine(this.pts) : cum = _cum(pts);
  static List<double> _cum(List<LatLng> p) {
    final c = <double>[0];
    for (var i = 1; i < p.length; i++) {
      c.add(c.last + hav(p[i - 1], p[i]));
    }
    return c;
  }

  double get length => cum.isEmpty ? 0 : cum.last;

  LatLng at(double d) {
    if (d <= 0) return pts.first;
    if (d >= length) return pts.last;
    var i = 1;
    while (i < cum.length && cum[i] < d) {
      i++;
    }
    final seg = cum[i] - cum[i - 1];
    final t = seg <= 0 ? 0.0 : (d - cum[i - 1]) / seg;
    final a = pts[i - 1], b = pts[i];
    return LatLng(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t);
  }

  /// Nearest point on the line: (distance along, distance off). Searches near [hint] first.
  (double, double) project(LatLng p, {double? hint}) {
    final kx = 111320 * math.cos(rad(p.latitude)), ky = 110540.0;
    var bestAlong = 0.0, bestOff = double.infinity;
    var from = 1, to = pts.length;
    if (hint != null) {
      var i = 1;
      while (i < cum.length && cum[i] < hint - 300) {
        i++;
      }
      from = i;
      var j = i;
      while (j < cum.length && cum[j] < hint + 600) {
        j++;
      }
      to = math.min(pts.length, j + 1);
    }
    for (var i = from; i < to; i++) {
      final a = pts[i - 1], b = pts[i];
      final ax = (a.longitude - p.longitude) * kx, ay = (a.latitude - p.latitude) * ky;
      final bx = (b.longitude - p.longitude) * kx, by = (b.latitude - p.latitude) * ky;
      final dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
      var t = l2 == 0 ? 0.0 : -(ax * dx + ay * dy) / l2;
      t = t.clamp(0.0, 1.0);
      final px = ax + dx * t, py = ay + dy * t, off = math.sqrt(px * px + py * py);
      if (off < bestOff) {
        bestOff = off;
        bestAlong = cum[i - 1] + (cum[i] - cum[i - 1]) * t;
      }
    }
    if (hint != null && bestOff > 80) return project(p);
    return (bestAlong, bestOff);
  }

  List<LatLng> from(double d) {
    final out = <LatLng>[at(d)];
    for (var i = 0; i < pts.length; i++) {
      if (cum[i] > d) out.add(pts[i]);
    }
    if (out.length < 2) out.add(pts.last);
    return out;
  }
}
