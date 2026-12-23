import 'dart:math' as math;

/// One-Euro Filter (Casiez et al., CHI 2012) for ultra-smooth, low-latency
/// 3D hand landmark smoothing. Eliminates micro-jitter when the hand is steady
/// while preserving near-zero lag during rapid hand movement.
class OneEuroFilter {
  OneEuroFilter({
    this.minCutoff = 1.2,
    this.beta = 0.015,
    this.dCutoff = 1.0,
  });

  final double minCutoff;
  final double beta;
  final double dCutoff;

  double? _prevValue;
  double? _prevDerivative;
  double? _prevTimestampSec;

  void reset() {
    _prevValue = null;
    _prevDerivative = null;
    _prevTimestampSec = null;
  }

  double filter(double value, double timestampSec) {
    if (_prevValue == null || _prevTimestampSec == null) {
      _prevValue = value;
      _prevDerivative = 0.0;
      _prevTimestampSec = timestampSec;
      return value;
    }

    final dt = math.max(1e-4, timestampSec - _prevTimestampSec!);
    final freq = 1.0 / dt;

    final rawDerivative = (value - _prevValue!) * freq;
    final ed = _lowPass(
      rawDerivative,
      _prevDerivative ?? 0.0,
      _alpha(dCutoff, dt),
    );
    final cutoff = minCutoff + beta * ed.abs();
    final filtered = _lowPass(value, _prevValue!, _alpha(cutoff, dt));

    _prevValue = filtered;
    _prevDerivative = ed;
    _prevTimestampSec = timestampSec;
    return filtered;
  }

  double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2.0 * math.pi * cutoff);
    return 1.0 / (1.0 + tau / dt);
  }

  double _lowPass(double x, double prevX, double alpha) {
    return alpha * x + (1.0 - alpha) * prevX;
  }
}

/// 3D point container used across landmark filtering and UV mesh construction.
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  Vec3 operator +(Vec3 other) => Vec3(x + other.x, y + other.y, z + other.z);
  Vec3 operator -(Vec3 other) => Vec3(x - other.x, y - other.y, z - other.z);
  Vec3 operator *(double s) => Vec3(x * s, y * s, z * s);

  double dot(Vec3 other) => x * other.x + y * other.y + z * other.z;

  Vec3 cross(Vec3 other) => Vec3(
        y * other.z - z * other.y,
        z * other.x - x * other.z,
        x * other.y - y * other.x,
      );

  double get length => math.sqrt(x * x + y * y + z * z);

  Vec3 normalized() {
    final len = length;
    if (len < 1e-8) return const Vec3(0, 0, 1);
    return Vec3(x / len, y / len, z / len);
  }
}

/// Filters all 21 MediaPipe 3D hand landmarks smoothly.
class HandLandmarkSmoother {
  HandLandmarkSmoother({
    double minCutoff = 1.2,
    double beta = 0.015,
    double dCutoff = 1.0,
  }) : _filters = List.generate(
          21 * 3,
          (_) => OneEuroFilter(
            minCutoff: minCutoff,
            beta: beta,
            dCutoff: dCutoff,
          ),
        );

  final List<OneEuroFilter> _filters;

  void reset() {
    for (final f in _filters) {
      f.reset();
    }
  }

  List<Vec3> smooth(List<Vec3> landmarks, double timestampSec) {
    assert(landmarks.length == 21, 'Expected 21 hand landmarks');
    return List.generate(21, (i) {
      final p = landmarks[i];
      return Vec3(
        _filters[i * 3].filter(p.x, timestampSec),
        _filters[i * 3 + 1].filter(p.y, timestampSec),
        _filters[i * 3 + 2].filter(p.z, timestampSec),
      );
    });
  }
}
