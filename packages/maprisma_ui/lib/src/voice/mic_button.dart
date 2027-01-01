// Maprisma Dictation: the mic button with the Perimeter Aura Ring.
//
// - Shows only while `maprisma-voice` is installed, switched on, and ready.
// - Click: start listening; second click: stop and insert; Esc cancels while running.
// - Perimeter Aura Ring: 4 px ring whose OKLCH palette derives from the theme accent,
//   width and glow driven by RMS microphone level.
// - Translatable strings (via optional [tr], defaulting to English identity):
//   "Dictate", "Stop and insert", "Listening…", "Dictation is not available: {0}".

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_core_kit/ai.dart';

String _identityTr(String english) => english;

/// Inserts dictated [text] at the cursor/selection in [controller], adding spaces
/// before and after where neighbouring text needs them, and places the caret after it.
void insertDictatedText(TextEditingController controller, String text) {
  final words = text.trim();
  if (words.isEmpty) return;
  final value = controller.value;
  final all = value.text;
  final sel = value.selection;
  final start = sel.isValid ? math.min(sel.start, sel.end).clamp(0, all.length) : all.length;
  final end = sel.isValid ? math.max(sel.start, sel.end).clamp(0, all.length) : all.length;
  final before = all.substring(0, start);
  final after = all.substring(end);
  var piece = words;
  if (before.isNotEmpty && !RegExp(r'\s$').hasMatch(before)) piece = ' $piece';
  if (after.isNotEmpty && !RegExp(r'^[\s.,;:!?)\]}»”]').hasMatch(after)) piece = '$piece ';
  final caret = before.length + piece.length - (piece.endsWith(' ') && after.isNotEmpty ? 1 : 0);
  controller.value = TextEditingValue(
    text: before + piece + after,
    selection: TextSelection.collapsed(offset: caret),
  );
}

/// Active state of a [MicButton].
enum MicPhase { idle, starting, listening, transcribing, done, error }

/// Dictation button with an animated Perimeter Aura Ring.
class MicButton extends StatefulWidget {
  const MicButton({
    super.key,
    required this.appId,
    this.tr = _identityTr,
    this.controller,
    this.focusNode,
    this.onPartial,
    this.onFinal,
    this.language,
    this.size = 40,
    this.iconSize = 20,
    this.enabled = true,
  });

  /// Application id passed to `maprisma-voice` (e.g. `com.maprisma.Mail`).
  final String appId;

  /// Optional translation callback (defaults to English identity).
  final String Function(String english) tr;

  final TextEditingController? controller;

  /// Focus node of the associated text field: re-checks voice availability on focus
  /// and restores focus after inserting final text.
  final FocusNode? focusNode;
  final ValueChanged<String>? onPartial;
  final ValueChanged<String>? onFinal;

  /// Optional Whisper language code (null uses the service default).
  final String? language;
  final double size;
  final double iconSize;

  /// When `false`, the button remains visible (if service usable) but non-clickable unless running.
  final bool enabled;

  @override
  State<MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<MicButton> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  VoiceStatus? _status = VoiceInput.cached;
  VoiceSession? _session;
  StreamSubscription<VoiceEvent>? _sub;
  MicPhase _phase = MicPhase.idle;
  String _error = '';
  int _startGen = 0;
  bool _startPending = false;
  bool _keyRegistered = false;
  Timer? _clear;
  late final Ticker _ticker = createTicker(_tick);
  final _ring = _RingState();
  Duration _last = Duration.zero;

  bool get _running => _phase == MicPhase.starting || _phase == MicPhase.listening || _phase == MicPhase.transcribing;

  void _addKeyHandler() {
    if (_keyRegistered) return;
    _keyRegistered = true;
    HardwareKeyboard.instance.addHandler(_key);
  }

  void _removeKeyHandler() {
    if (!_keyRegistered) return;
    _keyRegistered = false;
    HardwareKeyboard.instance.removeHandler(_key);
  }

  void _stopSession() {
    _sub?.cancel();
    _sub = null;
    _session?.dispose();
    _session = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.focusNode?.addListener(_focusChanged);
    _check();
  }

  @override
  void didUpdateWidget(MicButton old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode?.removeListener(_focusChanged);
      widget.focusNode?.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.focusNode?.removeListener(_focusChanged);
    _removeKeyHandler();
    _clear?.cancel();
    _stopSession();
    _ticker.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  void _focusChanged() {
    if (widget.focusNode?.hasFocus ?? false) _check();
  }

  Future<void> _check({bool fresh = false}) async {
    final s = await VoiceInput.available(fresh: fresh);
    if (mounted) setState(() => _status = s);
  }

  void _partial(String text) => widget.onPartial?.call(text);

  Future<void> _click() async {
    switch (_phase) {
      case MicPhase.listening:
        _session?.finish();
        _setPhase(MicPhase.transcribing);
      case MicPhase.starting:
        _cancel();
      case MicPhase.transcribing:
        break;
      case MicPhase.idle || MicPhase.done || MicPhase.error:
        if (!_startPending) await _start();
    }
  }

  Future<void> _start() async {
    _clear?.cancel();
    _stopSession();
    _error = '';
    final gen = ++_startGen;
    _startPending = true;
    _setPhase(MicPhase.starting);
    _addKeyHandler();
    VoiceSession? session;
    Object? failure;
    try {
      session = await VoiceInput.start(appId: widget.appId, language: widget.language);
    } on Object catch (e) {
      failure = e;
    } finally {
      if (gen == _startGen) _startPending = false;
    }
    if (!mounted || gen != _startGen) {
      session?.dispose();
      return;
    }
    if (session == null) {
      _event(gen, VoiceError('start', '$failure'));
      _event(gen, const VoiceClosed('error'));
      return;
    }
    _session = session;
    _sub = session.events.listen((e) => _event(gen, e));
  }

  void _cancel() {
    final session = _session;
    if (session != null) {
      session.cancel();
      return;
    }
    _startGen++;
    _startPending = false;
    _removeKeyHandler();
    _partial('');
    _setPhase(MicPhase.idle);
  }

  void _event(int gen, VoiceEvent e) {
    if (!mounted || gen != _startGen) return;
    switch (e) {
      case VoiceStarted():
        break;
      case VoiceStateEvent(:final state):
        if (state == 'listening') {
          _setPhase(MicPhase.listening);
          _partial(widget.tr('Listening…'));
        } else if (state == 'transcribing') {
          _setPhase(MicPhase.transcribing);
        }
      case VoiceLevel(:final rms):
        _ring.target = levelFromRms(rms);
      case VoicePartial(:final text):
        _partial(text.trim().isEmpty ? widget.tr('Listening…') : text);
      case VoiceFinal(:final text, :final typed):
        _partial('');
        if (!typed && text.trim().isNotEmpty) {
          if (widget.onFinal != null) {
            widget.onFinal!(text.trim());
          } else if (widget.controller != null) {
            insertDictatedText(widget.controller!, text);
          }
          widget.focusNode?.requestFocus();
        }
        _setPhase(MicPhase.done);
      case VoiceError(:final message):
        _error = message;
        _setPhase(MicPhase.error);
      case VoiceClosed(:final reason):
        _removeKeyHandler();
        _stopSession();
        if (_phase == MicPhase.error) {
          final text = widget.tr('Dictation is not available: {0}').replaceAll('{0}', _error);
          _partial(text);
          _clear = Timer(const Duration(seconds: 5), () => _partial(''));
          VoiceInput.forget();
        } else {
          _partial('');
          if (_phase != MicPhase.done) {
            _setPhase(reason == 'finished' || reason == 'silence' ? MicPhase.done : MicPhase.idle);
          }
        }
    }
  }

  void _setPhase(MicPhase phase) {
    if (!mounted) return;
    setState(() => _phase = phase);
    _ring.phase(phase);
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  bool _key(KeyEvent event) {
    if (!_running || event.logicalKey != LogicalKeyboardKey.escape) return false;
    if (event is KeyDownEvent) _cancel();
    return true;
  }

  void _tick(Duration now) {
    final dt = _last == Duration.zero ? 0.016 : (now - _last).inMicroseconds / 1e6;
    _last = now;
    final keep = _ring.step(dt, running: _running);
    if (!keep) {
      _ticker.stop();
      if (_phase == MicPhase.done || _phase == MicPhase.error) {
        setState(() => _phase = MicPhase.idle);
        _ring.phase(MicPhase.idle);
      }
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if ((status == null || !status.usable) && !_running) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final listening = _phase == MicPhase.listening || _phase == MicPhase.starting;
    final tip = switch (_phase) {
      MicPhase.listening || MicPhase.starting => widget.tr('Stop and insert'),
      MicPhase.transcribing => widget.tr('Listening…'),
      MicPhase.error => widget.tr('Dictation is not available: {0}').replaceAll('{0}', _error),
      _ => widget.tr('Dictate'),
    };
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      button: true,
      toggled: listening,
      child: CustomPaint(
        foregroundPainter: AuraRingPainter(
          ring: _ring.snapshot(reduce),
          palette: AuraPalette.fromAccent(scheme.primary, dark: dark, error: scheme.error),
        ),
        child: SizedBox.square(
          dimension: widget.size,
          child: IconButton(
            key: const ValueKey('voice-mic'),
            tooltip: tip,
            iconSize: widget.iconSize,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tight(Size.square(widget.size)),
            onPressed: widget.enabled || _running ? _click : null,
            icon: Icon(listening ? Icons.mic : Icons.mic_none, color: listening ? scheme.primary : null),
          ),
        ),
      ),
    );
  }
}

/// Converts linear microphone RMS (0…1) to a perceptual 0…1 ring level (−50 dBFS → 0, −16 dBFS → 1).
double levelFromRms(double rms) {
  if (!rms.isFinite || rms <= 0) return 0;
  final db = 20 * math.log(rms) / math.ln10;
  return ((db + 50) / 34).clamp(0.0, 1.0);
}

final class _RingState {
  double target = 0, level = 0;
  double show = 0;
  double spin = 0;
  double ripple = 0;
  double pulse = 0;
  double flash = 0;
  double fail = 0;
  MicPhase _phase = MicPhase.idle;

  void phase(MicPhase p) {
    if (p == MicPhase.starting) pulse = 0;
    if (p == MicPhase.done) flash = 1;
    if (p == MicPhase.error) fail = 1;
    if (p != MicPhase.listening) target = 0;
    _phase = p;
  }

  bool step(double dt, {required bool running}) {
    final tau = target > level ? 0.030 : 0.130;
    level += (target - level) * (1 - math.exp(-dt / tau));
    final want = running ? 1.0 : 0.0;
    show += (want - show) * (1 - math.exp(-dt / (running ? 0.05 : 0.12)));
    spin = (spin + dt / 1.4) % 1.0;
    pulse = (pulse + dt / 1.8) % 1.0;
    if (_phase == MicPhase.transcribing) ripple = (ripple + dt / 0.6) % 1.0;
    flash = math.max(0, flash - dt / 0.28);
    fail = math.max(0, fail - dt / 0.6);
    return running || show > 0.01 || flash > 0 || fail > 0 || level > 0.01;
  }

  AuraRing snapshot(bool reduceMotion) => AuraRing(
    level: reduceMotion ? 0.3 * show : level,
    show: show,
    spin: reduceMotion ? 0 : spin,
    ripple: _phase == MicPhase.transcribing && !reduceMotion ? ripple : -1,
    pulse: reduceMotion ? -1 : pulse,
    flash: flash,
    fail: fail,
  );
}

/// Snapshot of one frame of the Perimeter Aura Ring.
@immutable
final class AuraRing {
  const AuraRing({
    this.level = 0,
    this.show = 0,
    this.spin = 0,
    this.ripple = -1,
    this.pulse = -1,
    this.flash = 0,
    this.fail = 0,
  });
  final double level, show, spin, ripple, pulse, flash, fail;

  @override
  bool operator ==(Object other) =>
      other is AuraRing &&
      other.level == level &&
      other.show == show &&
      other.spin == spin &&
      other.ripple == ripple &&
      other.pulse == pulse &&
      other.flash == flash &&
      other.fail == fail;

  @override
  int get hashCode => Object.hash(level, show, spin, ripple, pulse, flash, fail);
}

/// OKLCH-derived ring palette built from the active theme's accent color.
@immutable
final class AuraPalette {
  const AuraPalette(this.primary, this.secondary, this.peak, this.done, this.error);
  final Color primary, secondary, peak, done, error;

  factory AuraPalette.fromAccent(Color accent, {required bool dark, Color? error}) {
    final (_, c0, h) = oklchOf(accent);
    final l = dark ? 0.74 : 0.50;
    final c = dark ? c0.clamp(0.10, 0.18) : c0.clamp(0.12, 0.20);
    return AuraPalette(
      oklchColor(l, c, h),
      oklchColor(l, c, h + 28),
      oklchColor(l + 0.08, c, h - 20),
      oklchColor(l, c, 155),
      error ?? oklchColor(l, c, 25),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AuraPalette &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.peak == peak &&
      other.error == error;

  @override
  int get hashCode => Object.hash(primary, secondary, peak, error);
}

double _toLinear(double c) => c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
double _toGamma(double c) => c <= 0.0031308 ? 12.92 * c : 1.055 * math.pow(c, 1 / 2.4) - 0.055;

/// Converts an sRGB [Color] to OKLCH `(L, C, H)` with `L` in `[0, 1]` and `H` in degrees.
(double, double, double) oklchOf(Color color) {
  final r = _toLinear(color.r), g = _toLinear(color.g), b = _toLinear(color.b);
  final l = math.pow(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b, 1 / 3).toDouble();
  final m = math.pow(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b, 1 / 3).toDouble();
  final s = math.pow(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b, 1 / 3).toDouble();
  final ll = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
  final a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
  final bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
  final h = (math.atan2(bb, a) * 180 / math.pi) % 360;
  return (ll, math.sqrt(a * a + bb * bb), h);
}

(double, double, double) _rgbOf(double l, double c, double h) {
  final hr = h * math.pi / 180;
  final a = c * math.cos(hr), b = c * math.sin(hr);
  final l_ = l + 0.3963377774 * a + 0.2158037573 * b;
  final m_ = l - 0.1055613458 * a - 0.0638541728 * b;
  final s_ = l - 0.0894841775 * a - 1.2914855480 * b;
  final ll = l_ * l_ * l_, mm = m_ * m_ * m_, ss = s_ * s_ * s_;
  return (
    4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss,
    -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss,
    -0.0041960863 * ll - 0.7034186147 * mm + 1.7076147010 * ss,
  );
}

/// Converts OKLCH `(l, c, h)` to an in-gamut sRGB [Color], reducing chroma as needed.
Color oklchColor(double l, double c, double h) {
  l = l.clamp(0.0, 1.0);
  var chroma = c;
  for (var i = 0; i < 24; i++) {
    final (r, g, b) = _rgbOf(l, chroma, h);
    const e = 1e-4;
    if (r >= -e && r <= 1 + e && g >= -e && g <= 1 + e && b >= -e && b <= 1 + e) break;
    chroma *= 0.9;
  }
  final (r, g, b) = _rgbOf(l, chroma, h);
  return Color.from(
    alpha: 1,
    red: _toGamma(r.clamp(0.0, 1.0)).clamp(0.0, 1.0),
    green: _toGamma(g.clamp(0.0, 1.0)).clamp(0.0, 1.0),
    blue: _toGamma(b.clamp(0.0, 1.0)).clamp(0.0, 1.0),
  );
}

/// Paints the Perimeter Aura Ring around [MicButton].
class AuraRingPainter extends CustomPainter {
  AuraRingPainter({required this.ring, required this.palette});

  final AuraRing ring;
  final AuraPalette palette;

  static const band = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final visible = math.max(ring.show, math.max(ring.flash, ring.fail));
    if (visible <= 0.01) return;
    final shake = ring.fail > 0 ? math.sin((1 - ring.fail) * math.pi * 2 * 2 * (0.6 / 0.32)) * 4 * ring.fail : 0.0;
    final center = size.center(Offset(shake, 0));
    final outer = size.shortestSide / 2;
    final shaped = math.pow(ring.level.clamp(0.0, 1.0), 0.75).toDouble();
    final width = 1.5 + 2.5 * shaped;
    final radius = outer - band / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = band
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5)
      ..color = palette.primary.withValues(alpha: (0.15 + 0.55 * shaped) * ring.show);
    canvas.drawCircle(center, radius, glow);

    final turn = ring.spin * 2 * math.pi;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..shader = SweepGradient(
        colors: [palette.primary, palette.secondary, palette.peak, palette.primary],
        transform: GradientRotation(turn),
      ).createShader(rect);
    if (ring.show > 0.01) {
      canvas.saveLayer(rect.inflate(band), Paint()..color = Colors.white.withValues(alpha: ring.show.clamp(0.0, 1.0)));
      canvas.drawCircle(center, radius, stroke);
      canvas.restore();
    }

    if (ring.show > 0.01 && ring.ripple < 0 && ring.pulse >= 0) {
      final breath = 0.5 - 0.5 * math.cos(ring.pulse * 2 * math.pi);
      final pulseRadius = radius + 1.2 + 1.8 * breath + 3.5 * shaped;
      final pulseAlpha = ((0.12 + 0.16 * breath + 0.30 * shaped) * ring.show).clamp(0.0, 1.0);
      final pulseColor = Color.lerp(palette.primary, palette.peak, shaped)!;
      canvas.drawCircle(
        center,
        pulseRadius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25 + 1.0 * shaped
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.0)
          ..color = pulseColor.withValues(alpha: pulseAlpha),
      );
    }

    if (ring.ripple >= 0) {
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = palette.secondary.withValues(alpha: (1 - ring.ripple) * 0.6 * ring.show);
      canvas.drawCircle(center, radius * (1 - 0.35 * ring.ripple), p);
    }
    if (ring.flash > 0) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = band
          ..color = palette.done.withValues(alpha: ring.flash),
      );
    }
    if (ring.fail > 0) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = band
          ..color = palette.error.withValues(alpha: ring.fail),
      );
    }
  }

  @override
  bool shouldRepaint(AuraRingPainter old) => old.ring != ring || old.palette != palette;
}
