import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../services/image_to_mehndi_converter.dart';

/// Interactive On-Device Image-to-3D-Mehndi Converter Modal.
/// Accepts any Pinterest / gallery image (clean background sketch OR real hand photo),
/// extracts the transparent Mehndi texture in a background Isolate, previews it
/// over realistic skin tone, and applies it straight onto the 3D hand mesh.
class CustomDesignConverterSheet extends StatefulWidget {
  const CustomDesignConverterSheet({
    super.key,
    required this.sourceBytes,
    required this.onApplyConverted,
  });

  final Uint8List sourceBytes;
  final Future<void> Function(Uint8List pngBytes, String displayNameBn)
      onApplyConverted;

  @override
  State<CustomDesignConverterSheet> createState() =>
      _CustomDesignConverterSheetState();
}

class _CustomDesignConverterSheetState
    extends State<CustomDesignConverterSheet> {
  final _converter = const ImageToMehndiConverter();
  final _nameController = TextEditingController(text: 'আমার মেহেদি');

  MehndiExtractionMode _mode = MehndiExtractionMode.auto;
  double _sensitivity = 0.55;
  double _sharpness = 0.68;
  bool _showOriginal = false;
  bool _isProcessing = true;
  bool _isApplying = false;
  MehndiConversionResult? _result;
  String? _error;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _runConversion();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameController.dispose();
    super.dispose();
  }

  void _scheduleConversion() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 160), _runConversion);
  }

  Future<void> _runConversion() async {
    setState(() {
      _isProcessing = true;
      _error = null;
    });
    try {
      final res = await _converter.convertAsync(
        widget.sourceBytes,
        options: MehndiConversionOptions(
          mode: _mode,
          sensitivity: _sensitivity,
          strokeSharpness: _sharpness,
          outputSize: 768,
        ),
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _isProcessing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isProcessing = false;
      });
    }
  }

  Future<void> _handleApply() async {
    final res = _result;
    if (res == null || _isApplying) return;
    setState(() => _isApplying = true);
    final name = _nameController.text.trim().isEmpty
        ? 'আমার মেহেদি'
        : _nameController.text.trim();
    await widget.onApplyConverted(res.pngBytes, name);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      decoration: const BoxDecoration(
        color: MehndiTheme.surfaceCard,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'অটো ৩ডি মেহেদি কনভার্টার',
                          style: TextStyle(
                            color: MehndiTheme.warmCream,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'ব্যাকগ্রাউন্ড অটো রিমুভ হয়ে ৩ডি হাতের মেশে সেট হবে',
                          style: TextStyle(
                            color: MehndiTheme.mutedSand,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _showOriginal = !_showOriginal),
                    child: Text(
                      _showOriginal ? '৩ডি রেজাল্ট দেখুন' : 'আসল ছবি দেখুন',
                      style: const TextStyle(
                        color: MehndiTheme.antiqueGold,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Live Skin-Tone Preview Card
              Container(
                height: 230,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: const RadialGradient(
                    colors: [Color(0xFFE3B190), Color(0xFFC58A65)],
                  ),
                  border: Border.all(
                    color: MehndiTheme.antiqueGold.withValues(alpha: 0.35),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (_showOriginal)
                      Image.memory(widget.sourceBytes, fit: BoxFit.contain)
                    else if (_result != null)
                      Image.memory(_result!.pngBytes, fit: BoxFit.contain),
                    if (_isProcessing)
                      Container(
                        color: Colors.black45,
                        child: const Center(
                          child: CircularProgressIndicator(
                            color: MehndiTheme.antiqueGold,
                          ),
                        ),
                      ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.redAccent),
                        ),
                      ),
                    if (_result != null && !_isProcessing)
                      Positioned(
                        left: 10,
                        bottom: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'ডিটেক্টেড: ${_result!.detectedMode.labelBn}',
                            style: const TextStyle(
                              color: MehndiTheme.warmCream,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // Extraction mode selector
              SegmentedButton<MehndiExtractionMode>(
                segments: MehndiExtractionMode.values
                    .map(
                      (m) => ButtonSegment(
                        value: m,
                        label: Text(
                          m == MehndiExtractionMode.cleanBackground
                              ? 'স্কেচ'
                              : (m == MehndiExtractionMode.handPhoto
                                  ? 'হাতের ছবি'
                                  : 'অটো'),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    )
                    .toList(),
                selected: {_mode},
                onSelectionChanged: (val) {
                  setState(() => _mode = val.first);
                  _runConversion();
                },
              ),

              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'প্যাটার্ন সেনসিটিভিটি (Detail)',
                    style: TextStyle(color: MehndiTheme.mutedSand, fontSize: 12),
                  ),
                  Text(
                    '${(_sensitivity * 100).round()}%',
                    style: const TextStyle(
                      color: MehndiTheme.antiqueGold,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Slider(
                value: _sensitivity,
                min: 0.15,
                max: 0.90,
                onChanged: (v) {
                  setState(() => _sensitivity = v);
                  _scheduleConversion();
                },
              ),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'লাইন শার্পনেস',
                    style: TextStyle(color: MehndiTheme.mutedSand, fontSize: 12),
                  ),
                  Text(
                    '${(_sharpness * 100).round()}%',
                    style: const TextStyle(
                      color: MehndiTheme.antiqueGold,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Slider(
                value: _sharpness,
                min: 0.15,
                max: 0.95,
                onChanged: (v) {
                  setState(() => _sharpness = v);
                  _scheduleConversion();
                },
              ),

              const SizedBox(height: 6),
              TextField(
                controller: _nameController,
                style: const TextStyle(color: MehndiTheme.warmCream),
                decoration: InputDecoration(
                  labelText: 'ডিজাইনের নাম',
                  labelStyle: const TextStyle(color: MehndiTheme.mutedSand),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.06),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              ),

              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: (_result == null || _isProcessing || _isApplying)
                    ? null
                    : _handleApply,
                icon: _isApplying
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: MehndiTheme.bgObsidian,
                        ),
                      )
                    : const Icon(Icons.auto_awesome_rounded),
                label: const Text(
                  '৩ডি হাতে সেট করুন',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: MehndiTheme.antiqueGold,
                  foregroundColor: MehndiTheme.bgObsidian,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
