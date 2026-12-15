import 'dart:async';

import 'package:flutter/material.dart';

/// A leaf that rebuilds ITSELF on a slow period with the current time — the
/// only thing on the live board that runs on the clock. Everything above it
/// rebuilds only when a snapshot changes, so a ticking countdown never
/// repaints the screen or rebuilds the prediction engine.
///
/// Keep [period] coarse: the board's clocks are minute-resolution (a cell
/// flapping every second is exactly the high-frequency motion the design
/// forbids), so 10–15 s is plenty to catch each minute boundary.
class Ticking extends StatefulWidget {
  final Duration period;
  final Widget Function(BuildContext context, DateTime now) builder;

  const Ticking({
    super.key,
    this.period = const Duration(seconds: 10),
    required this.builder,
  });

  @override
  State<Ticking> createState() => _TickingState();
}

class _TickingState extends State<Ticking> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.period, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(Ticking old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period) {
      _timer?.cancel();
      _timer = Timer.periodic(widget.period, (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, DateTime.now());
}

/// "just now", "40s ago" (10 s steps), "4m ago", "2h ago" — coarse on
/// purpose: a label that changes every second is noise on a board.
String agoLabel(DateTime? then, DateTime now) {
  if (then == null) return 'never';
  final s = now.difference(then).inSeconds;
  if (s < 10) return 'just now';
  if (s < 60) return '${(s ~/ 10) * 10}s ago';
  if (s < 3600) return '${s ~/ 60}m ago';
  return '${s ~/ 3600}h ago';
}
