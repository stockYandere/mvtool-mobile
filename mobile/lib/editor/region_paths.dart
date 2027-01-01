import 'package:flutter/material.dart';

import '../model.dart';

Path regionPath(List<List<double>> points, Size size, {Offset origin = Offset.zero}) {
  final path = Path();
  if (points.isEmpty) return path;
  path.moveTo(points.first[0] * size.width - origin.dx, points.first[1] * size.height - origin.dy);
  for (final p in points.skip(1)) {
    path.lineTo(p[0] * size.width - origin.dx, p[1] * size.height - origin.dy);
  }
  return path..close();
}

// The bounding-box centre of a triangle lies on the shared border.
Offset regionMarker(List<List<double>> points, Size size, List<double> rect) {
  final path = regionPath(points, size);
  final center = Offset((rect[0] + rect[2] / 2) * size.width, (rect[1] + rect[3] / 2) * size.height);
  if (points.length == 4 && path.contains(center)) return center;
  if (points.isNotEmpty) {
    final mean = points.fold(Offset.zero, (sum, p) => sum + Offset(p[0] * size.width, p[1] * size.height)) / points.length.toDouble();
    if (path.contains(mean)) return mean;
  }
  for (var y = 1; y < 10; y++) {
    for (var x = 1; x < 10; x++) {
      final candidate = Offset((rect[0] + rect[2] * x / 10) * size.width, (rect[1] + rect[3] * y / 10) * size.height);
      if (path.contains(candidate)) return candidate;
    }
  }
  return center;
}

class RegionClipper extends CustomClipper<Path> {
  RegionClipper(this.points, this.frameSize, this.origin);
  final List<List<double>> points;
  final Size frameSize;
  final Offset origin;
  @override
  Path getClip(Size size) => regionPath(points, frameSize, origin: origin);
  @override
  bool shouldReclip(RegionClipper old) => true;
}

class RegionOutline extends CustomPainter {
  RegionOutline(this.scene, {this.active, this.showAll = false});
  final Json scene;
  final int? active;
  final bool showAll;
  @override
  void paint(Canvas canvas, Size size) {
    final polygons = sceneRegions(scene);
    for (var k = 0; k < polygons.length; k++) {
      if (!showAll && k != active) continue;
      canvas.drawPath(
        regionPath(polygons[k], size),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = k == active ? 2.5 : 1
          ..color = k == active ? const Color(0xFFFFD54F) : Colors.white54,
      );
    }
  }

  @override
  bool shouldRepaint(RegionOutline old) => true;
}

/// Numbers remain visible in the editor even before their photos enter.
class EntranceRegions extends CustomPainter {
  EntranceRegions(this.scene, this.order, this.active);
  final Json scene;
  final List<int> order;
  final int? active;
  @override
  void paint(Canvas canvas, Size size) {
    RegionOutline(scene, active: active, showAll: true).paint(canvas, size);
    final polygons = sceneRegions(scene);
    final rects = sceneRects(scene);
    for (final k in order) {
      final point = regionMarker(polygons[k], size, rects[k]);
      canvas.drawCircle(point, 14, Paint()..color = k == active ? const Color(0xFFFFD54F) : Colors.black87);
      final text = TextPainter(
        text: TextSpan(
          text: '${k + 1}',
          style: TextStyle(color: k == active ? Colors.black : Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, point - Offset(text.width / 2, text.height / 2));
    }
  }

  @override
  bool shouldRepaint(EntranceRegions old) => true;
}
