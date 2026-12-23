import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

enum MehndiExtractionMode {
  auto('অটো (স্মার্ট)'),
  cleanBackground('সাদা ব্যাকগ্রাউন্ড / স্কেচ'),
  handPhoto('আসল হাতের ছবি');

  const MehndiExtractionMode(this.labelBn);
  final String labelBn;
}

class MehndiConversionOptions {
  const MehndiConversionOptions({
    this.mode = MehndiExtractionMode.auto,
    this.sensitivity = 0.52,
    this.strokeSharpness = 0.65,
    this.outputSize = 768,
    this.autoCenterToPalmUv = true,
  });

  final MehndiExtractionMode mode;
  /// 0.0 (strict, only darkest strokes) -> 1.0 (lenient, keeps faint strokes).
  final double sensitivity;
  /// 0.0 (soft watercolor) -> 1.0 (crisp high-contrast henna ink).
  final double strokeSharpness;
  /// Square output texture dimension for fast GPU upload (512..1024).
  final int outputSize;
  /// Fits extracted design cleanly into canonical hand UV bounds.
  final bool autoCenterToPalmUv;
}

class MehndiConversionResult {
  const MehndiConversionResult({
    required this.pngBytes,
    required this.detectedMode,
    required this.coverageRatio,
    required this.width,
    required this.height,
  });

  final Uint8List pngBytes;
  final MehndiExtractionMode detectedMode;
  /// Fraction of output pixels containing extracted henna ink (0..1).
  final double coverageRatio;
  final int width;
  final int height;
}

/// On-device, zero-server Image-to-3D-Mehndi Texture Converter.
/// Runs inside a background Isolate so the live 60 FPS AR camera never drops frames.
class ImageToMehndiConverter {
  const ImageToMehndiConverter();

  /// Converts any user-supplied image (Pinterest screenshot, white-bg stencil,
  /// transparent PNG, or real photo of a hand with Mehndi) into a clean
  /// transparent RGBA texture aligned to Canonical Hand UV Space.
  Future<MehndiConversionResult> convertAsync(
    Uint8List sourceBytes, {
    MehndiConversionOptions options = const MehndiConversionOptions(),
  }) {
    return Isolate.run(() => convertSync(sourceBytes, options: options));
  }

  /// Synchronous conversion entry point (also directly unit-testable).
  static MehndiConversionResult convertSync(
    Uint8List sourceBytes, {
    MehndiConversionOptions options = const MehndiConversionOptions(),
  }) {
    final decoded = img.decodeImage(sourceBytes);
    if (decoded == null) {
      throw const FormatException('ইমেজ ফাইলটি পড়া যায়নি। অনুগ্রহ করে PNG বা JPG ছবি দিন।');
    }

    // Downscale huge phone camera photos early for ultra-fast O(N) processing
    const maxWorkDim = 768;
    final work = (decoded.width > maxWorkDim || decoded.height > maxWorkDim)
        ? img.copyResize(
            decoded,
            width: decoded.width >= decoded.height ? maxWorkDim : null,
            height: decoded.height > decoded.width ? maxWorkDim : null,
            interpolation: img.Interpolation.linear,
          )
        : decoded;

    final w = work.width;
    final h = work.height;

    // 1. Check if the image ALREADY has meaningful alpha transparency (e.g., PNG sticker)
    if (options.mode == MehndiExtractionMode.auto && _hasExistingTransparency(work)) {
      final normalized = _normalizeAlphaPng(work, options);
      return MehndiConversionResult(
        pngBytes: Uint8List.fromList(img.encodePng(normalized.$1, level: 4)),
        detectedMode: MehndiExtractionMode.cleanBackground,
        coverageRatio: normalized.$2,
        width: normalized.$1.width,
        height: normalized.$1.height,
      );
    }

    // 2. Determine extraction mode automatically when requested
    final resolvedMode = options.mode == MehndiExtractionMode.auto
        ? _classifyImageMode(work)
        : options.mode;

    // 3. Extract continuous alpha mask [0..255]
    final alphaMask = resolvedMode == MehndiExtractionMode.cleanBackground
        ? _extractCleanBackgroundMask(work, options)
        : _extractRealHandPhotoMask(work, options);

    // 4. Despeckle isolated 1px noise for clean 3D GPU texture filtering
    final cleanedMask = _medianDespeckle3x3(alphaMask, w, h);

    // 5. Auto-crop to tight stroke bounding box and place cleanly in Canonical Hand UV canvas
    final (outImage, coverage) = _packIntoCanonicalUvTexture(
      cleanedMask,
      w,
      h,
      options.outputSize,
      options.autoCenterToPalmUv,
    );

    return MehndiConversionResult(
      pngBytes: Uint8List.fromList(img.encodePng(outImage, level: 4)),
      detectedMode: resolvedMode,
      coverageRatio: coverage,
      width: outImage.width,
      height: outImage.height,
    );
  }

  static bool _hasExistingTransparency(img.Image image) {
    if (image.numChannels < 4) return false;
    var transparentCount = 0;
    var opaqueCount = 0;
    final stepX = math.max(1, image.width ~/ 40);
    final stepY = math.max(1, image.height ~/ 40);
    for (var y = 0; y < image.height; y += stepY) {
      for (var x = 0; x < image.width; x += stepX) {
        final a = image.getPixel(x, y).a;
        if (a < 25) {
          transparentCount++;
        } else if (a > 180) {
          opaqueCount++;
        }
      }
    }
    final total = transparentCount + opaqueCount;
    if (total == 0) return false;
    final ratio = transparentCount / total;
    return ratio > 0.15 && opaqueCount > 10;
  }

  /// Inspects border brightness & color saturation to distinguish clean
  /// white/cream Mehndi sketches from real photographs of hands.
  static MehndiExtractionMode _classifyImageMode(img.Image image) {
    final w = image.width;
    final h = image.height;
    var borderLumaSum = 0.0;
    var borderSatSum = 0.0;
    var borderSamples = 0;

    void sample(int x, int y) {
      final p = image.getPixel(x, y);
      final r = p.r.toDouble();
      final g = p.g.toDouble();
      final b = p.b.toDouble();
      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      borderLumaSum += (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
      borderSatSum += maxC > 1.0 ? (maxC - minC) / maxC : 0.0;
      borderSamples++;
    }

    final stepX = math.max(1, w ~/ 32);
    final stepY = math.max(1, h ~/ 32);
    for (var x = 0; x < w; x += stepX) {
      sample(x, 0);
      sample(x, h - 1);
    }
    for (var y = 0; y < h; y += stepY) {
      sample(0, y);
      sample(w - 1, y);
    }

    final avgBorderLuma = borderLumaSum / math.max(1, borderSamples);
    final avgBorderSat = borderSatSum / math.max(1, borderSamples);

    // Bright, low-saturation border strongly indicates a white/paper sketch/stencil
    if (avgBorderLuma > 0.78 && avgBorderSat < 0.16) {
      return MehndiExtractionMode.cleanBackground;
    }
    return MehndiExtractionMode.handPhoto;
  }

  /// Fast luminance-to-alpha extraction for clean white/cream background designs.
  static Uint8List _extractCleanBackgroundMask(
    img.Image image,
    MehndiConversionOptions options,
  ) {
    final w = image.width;
    final h = image.height;
    final mask = Uint8List(w * h);

    // Estimate 90th-percentile background luminance via subsampled histogram
    final hist = List<int>.filled(256, 0);
    var total = 0;
    for (var y = 0; y < h; y += 2) {
      for (var x = 0; x < w; x += 2) {
        final p = image.getPixel(x, y);
        final l = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(0, 255);
        hist[l]++;
        total++;
      }
    }
    var acc = 0;
    var bgLuma = 245.0;
    final target = (total * 0.88).round();
    for (var i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= target) {
        bgLuma = math.max(180.0, i.toDouble());
        break;
      }
    }

    // Threshold & contrast controlled by user sensitivity and sharpness
    final cutStart = bgLuma - (28.0 + (1.0 - options.sensitivity) * 95.0);
    final transitionSpan = math.max(18.0, 95.0 * (1.0 - options.strokeSharpness * 0.72));

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final luma = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
        final darkness = (cutStart - luma) / transitionSpan;
        if (darkness <= 0.0) {
          mask[row + x] = 0;
        } else {
          final clamped = darkness.clamp(0.0, 1.0);
          final boosted = math.pow(clamped, 0.75).toDouble();
          mask[row + x] = (boosted * 255.0).round().clamp(0, 255);
        }
      }
    }
    return mask;
  }

  /// Real hand photo Mehndi extractor using O(N) Integral-Image Local Adaptive
  /// Contrast + Warm Henna Chromaticity Scoring.
  /// Handles uneven hand lighting, curved fingers, and Pinterest skin photos.
  static Uint8List _extractRealHandPhotoMask(
    img.Image image,
    MehndiConversionOptions options,
  ) {
    final w = image.width;
    final h = image.height;
    final luma = Float32List(w * h);
    final integral = Float64List((w + 1) * (h + 1));

    // 1. Compute luminance + integral image in a single O(N) pass
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      final rowOffset = y * w;
      final intRow = (y + 1) * (w + 1);
      final prevIntRow = y * (w + 1);
      for (var x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final l = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
        luma[rowOffset + x] = l;
        rowSum += l;
        integral[intRow + x + 1] = integral[prevIntRow + x + 1] + rowSum;
      }
    }

    // Adaptive window radius (~3.5% of image width) captures local skin brightness
    final radius = math.max(9, math.min(24, (math.min(w, h) * 0.035).round()));
    final mask = Uint8List(w * h);

    // Min local darkness delta required for a pixel to count as Mehndi ink over skin
    final minDelta = 11.0 + (1.0 - options.sensitivity) * 28.0;
    final span = math.max(14.0, 52.0 * (1.0 - options.strokeSharpness * 0.65));

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      final row = y * w;

      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final area = (x1 - x0 + 1) * (y1 - y0 + 1);

        final sum = integral[(y1 + 1) * (w + 1) + (x1 + 1)] -
            integral[y0 * (w + 1) + (x1 + 1)] -
            integral[(y1 + 1) * (w + 1) + x0] +
            integral[y0 * (w + 1) + x0];
        final localMean = sum / area;
        final pixelLuma = luma[row + x];

        // Mehndi ink is locally darker than immediate surrounding skin
        final localDelta = localMean - pixelLuma;
        if (localDelta <= minDelta) {
          mask[row + x] = 0;
          continue;
        }

        // Warmth / henna-ink affinity (rejects cool blue/green cloth & deep shadows)
        final p = image.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final isWarmOrDarkInk = (r >= b - 12.0) && (r >= g - 16.0);
        if (!isWarmOrDarkInk) {
          mask[row + x] = 0;
          continue;
        }

        // Exclude very dark photo background borders (localMean too dark to be skin)
        if (localMean < 42.0) {
          mask[row + x] = 0;
          continue;
        }

        final strength = ((localDelta - minDelta) / span).clamp(0.0, 1.0);
        mask[row + x] = (math.pow(strength, 0.8) * 255.0).round().clamp(0, 255);
      }
    }

    return mask;
  }

  /// Lightweight 3x3 speckle removal: eliminates single-pixel camera noise
  /// while keeping thin henna lines intact.
  static Uint8List _medianDespeckle3x3(Uint8List src, int w, int h) {
    final dst = Uint8List.fromList(src);
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = row + x;
        final c = src[idx];
        if (c == 0) continue;
        var activeNeighbors = 0;
        if (src[idx - 1] > 28) activeNeighbors++;
        if (src[idx + 1] > 28) activeNeighbors++;
        if (src[idx - w] > 28) activeNeighbors++;
        if (src[idx + w] > 28) activeNeighbors++;
        if (src[idx - w - 1] > 28) activeNeighbors++;
        if (src[idx - w + 1] > 28) activeNeighbors++;
        if (src[idx + w - 1] > 28) activeNeighbors++;
        if (src[idx + w + 1] > 28) activeNeighbors++;
        if (activeNeighbors <= 1) {
          dst[idx] = 0;
        }
      }
    }
    return dst;
  }

  static (img.Image, double) _normalizeAlphaPng(
    img.Image src,
    MehndiConversionOptions options,
  ) {
    final w = src.width;
    final h = src.height;
    final mask = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        mask[row + x] = src.getPixel(x, y).a.toInt().clamp(0, 255);
      }
    }
    return _packIntoCanonicalUvTexture(
      mask,
      w,
      h,
      options.outputSize,
      options.autoCenterToPalmUv,
    );
  }

  /// Crops to tight non-zero stroke bounds and renders into a clean square
  /// RGBA texture tinted to neutral henna ink (so GPU shader can dynamically
  /// recolor to Maroon / Dark / Red / Black / White).
  static (img.Image, double) _packIntoCanonicalUvTexture(
    Uint8List mask,
    int w,
    int h,
    int outputSize,
    bool autoCenterToPalmUv,
  ) {
    var minX = w;
    var minY = h;
    var maxX = 0;
    var maxY = 0;
    var inkPixels = 0;

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        if (mask[row + x] > 24) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
          inkPixels++;
        }
      }
    }

    final canvas = img.Image(width: outputSize, height: outputSize, numChannels: 4);
    if (inkPixels == 0 || maxX <= minX || maxY <= minY) {
      return (canvas, 0.0);
    }

    // Build tight RGBA crop with neutral deep henna base color (#48160E)
    final cropW = maxX - minX + 1;
    final cropH = maxY - minY + 1;
    final cropped = img.Image(width: cropW, height: cropH, numChannels: 4);
    for (var y = 0; y < cropH; y++) {
      final srcRow = (minY + y) * w;
      for (var x = 0; x < cropW; x++) {
        final a = mask[srcRow + minX + x];
        if (a > 0) {
          cropped.setPixelRgba(x, y, 72, 22, 14, a);
        }
      }
    }

    // Place cleanly inside Canonical Hand UV space:
    // Palm+fingers span u ∈ [0.16, 0.84], v ∈ [0.12, 0.90]
    final targetMaxW = (outputSize * (autoCenterToPalmUv ? 0.68 : 0.88)).round();
    final targetMaxH = (outputSize * (autoCenterToPalmUv ? 0.78 : 0.88)).round();
    final scale = math.min(targetMaxW / cropW, targetMaxH / cropH);
    final dstW = math.max(1, (cropW * scale).round());
    final dstH = math.max(1, (cropH * scale).round());

    final resized = img.copyResize(
      cropped,
      width: dstW,
      height: dstH,
      interpolation: img.Interpolation.linear,
    );

    final dstX = ((outputSize - dstW) * 0.5).round();
    // Center slightly lower around canonical palm-finger midpoint (v ≈ 0.54)
    final centerY = autoCenterToPalmUv ? (outputSize * 0.54) : (outputSize * 0.50);
    final dstY = (centerY - dstH * 0.5).round().clamp(0, outputSize - dstH);

    img.compositeImage(canvas, resized, dstX: dstX, dstY: dstY);

    var outInk = 0;
    for (var y = 0; y < outputSize; y += 2) {
      for (var x = 0; x < outputSize; x += 2) {
        if (canvas.getPixel(x, y).a > 24) outInk++;
      }
    }
    final coverage = outInk / ((outputSize / 2) * (outputSize / 2));
    return (canvas, coverage);
  }
}
