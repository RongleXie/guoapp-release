import 'dart:async';

import 'package:flutter/widgets.dart';

const ohosPipDiagnosticsEnabled = bool.fromEnvironment(
  'GUOAPP_OHOS_PIP_DIAGNOSTICS',
);

bool showOhosPipRestoreDiagnostics({
  required bool harmonyOS,
  required bool incognito,
  required bool shown,
  required int sequence,
}) =>
    ohosPipDiagnosticsEnabled &&
    harmonyOS &&
    !incognito &&
    !shown &&
    sequence > 0;

/// A temporary Flutter repaint marker. It does not observe video presentation.
class OhosPipRestoreMarker extends StatefulWidget {
  const OhosPipRestoreMarker({super.key, required this.sequence, this.onTrace});

  final int sequence;
  final ValueChanged<String>? onTrace;

  @override
  State<OhosPipRestoreMarker> createState() => _OhosPipRestoreMarkerState();
}

class _OhosPipRestoreMarkerState extends State<OhosPipRestoreMarker>
    with WidgetsBindingObserver {
  static const _interval = Duration(milliseconds: 100);
  static const _maxTicks = 40;
  Timer? _timer;
  final _elapsed = Stopwatch();
  bool _foreground = false;
  bool? _tickers;
  bool _visible = false;
  int _tick = 0;
  int _generation = 0;
  int? _startedSequence;
  int? _cancelledSequence;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickers = TickerMode.valuesOf(context).enabled;
    if (_tickers == tickers) return;
    _tickers = tickers;
    if (tickers) {
      _start();
    } else {
      if (_startedSequence == widget.sequence) {
        _cancelledSequence = widget.sequence;
      }
      _cancel();
    }
  }

  @override
  void didUpdateWidget(OhosPipRestoreMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sequence != widget.sequence) _start();
  }

  void _start() {
    _cancel();
    if (!_foreground ||
        _tickers != true ||
        widget.sequence <= 0 ||
        _cancelledSequence == widget.sequence) {
      return;
    }
    _tick = 0;
    _visible = true;
    _startedSequence = widget.sequence;
    _elapsed
      ..reset()
      ..start();
    final generation = _generation;
    _traceFrame(generation);
    _timer = Timer.periodic(_interval, (timer) {
      if (timer.tick >= _maxTicks ||
          _elapsed.elapsed >= _interval * _maxTicks) {
        _cancelledSequence = widget.sequence;
        setState(_cancel);
        return;
      }
      setState(() => _tick = timer.tick);
      _traceFrame(generation);
    });
  }

  void _traceFrame(int generation) {
    final sequence = widget.sequence;
    final tick = _tick;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_visible ||
          !_foreground ||
          generation != _generation ||
          tick != _tick ||
          sequence != widget.sequence) {
        return;
      }
      try {
        widget.onTrace?.call(
          '[GuoPiP] ui GUOAPP_OHOS_PIP_RESTORE_DIAGNOSTICS_V1 '
          'restore=$sequence tick=$tick ms=${_elapsed.elapsedMilliseconds}',
        );
      } catch (_) {
        // Diagnostic consumers must not alter playback or rendering.
      }
    });
  }

  void _cancel() {
    ++_generation;
    _timer?.cancel();
    _timer = null;
    _elapsed.stop();
    _visible = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      if (_startedSequence == widget.sequence) {
        _cancelledSequence = widget.sequence;
      }
      setState(_cancel);
    } else if (_startedSequence != widget.sequence) {
      setState(_start);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: ColoredBox(
            color: _tick.isEven
                ? const Color(0xFF075B35)
                : const Color(0xFF7D185D),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Text(
                'PiP r${widget.sequence} f$_tick',
                textDirection: TextDirection.ltr,
                style: const TextStyle(
                  color: Color(0xFFFFFFFF),
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
