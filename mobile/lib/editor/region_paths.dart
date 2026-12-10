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
