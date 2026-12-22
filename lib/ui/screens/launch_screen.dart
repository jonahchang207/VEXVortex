import 'package:flutter/material.dart';

import '../theme/colors.dart';

/// What the app shows while it starts: the logo, the wordmark and a loading
/// bar.
///
/// iOS shows the same picture at the same place before Flutter's first frame:
/// first still (LaunchScreen.storyboard), then with this same bar drawn
/// natively (ios/Runner/SceneDelegate.swift). Both bars take their phase from
/// the clock, so nothing jumps when this one takes over.
class LaunchScreen extends StatefulWidget {
  const LaunchScreen({super.key});

  /// Mark, wordmark and the empty track, cut by tool/render3d/export.mjs.
  static const image = AssetImage('assets/branding/launch_mark.png');
  static const _size = Size(200, 208);
  static const _period = Duration(milliseconds: 1100);
  static const _track = Rect.fromLTWH(40, 204, 120, 3);

  @override
  State<LaunchScreen> createState() => _LaunchScreenState();
}

class _LaunchScreenState extends State<LaunchScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _run;

  @override
  void initState() {
    super.initState();
    _run = AnimationController(vsync: this, duration: LaunchScreen._period);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion: a still, part-filled bar.
    if (MediaQuery.disableAnimationsOf(context)) {
      _run.value = 0.5;
    } else if (!_run.isAnimating) {
      final period = LaunchScreen._period.inMicroseconds;
      _run.value =
          DateTime.now().microsecondsSinceEpoch.remainder(period) / period;
      _run.repeat();
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading VEX Vortex',
      child: ColoredBox(
        color: VortexColors.backgroundDark,
        child: Center(
          child: SizedBox.fromSize(
            size: LaunchScreen._size,
            child: Stack(
              children: [
                const Image(
                    image: LaunchScreen.image, excludeFromSemantics: true),
                Positioned.fromRect(
                  rect: LaunchScreen._track,
                  child: RepaintBoundary(
                    child: CustomPaint(painter: _RunPainter(_run)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A red length running left to right along the track.
class _RunPainter extends CustomPainter {
  final Animation<double> run;
  _RunPainter(this.run) : super(repaint: run);

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final length = size.width * 0.4;
    final t = Curves.easeInOut.transform(run.value);
    final left = -length + (size.width + length) * t;
    canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & size, radius));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(left, 0, length, size.height), radius),
      Paint()..color = VortexColors.vexRed,
    );
  }

  @override
  bool shouldRepaint(_RunPainter old) => old.run != run;
}

/// Shows [LaunchScreen] until [app] is ready, then fades it away over the app.
class LaunchGate extends StatefulWidget {
  final Future<Widget> app;
  const LaunchGate({super.key, required this.app});

  @override
  State<LaunchGate> createState() => _LaunchGateState();
}

class _LaunchGateState extends State<LaunchGate> {
  Widget? _app;
  bool _failed = false;
  bool _fading = false;
  bool _gone = false;
  bool _held = false;

  @override
  void initState() {
    super.initState();
    widget.app.then((app) {
      if (!mounted) return;
      setState(() => _app = app);
      // Let the app draw its first (slow) frame before the fade starts.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _fading = true);
      });
    }, onError: (Object error, StackTrace stack) {
      FlutterError.reportError(FlutterErrorDetails(
          exception: error, stack: stack, library: 'app launch'));
      if (mounted) setState(() => _failed = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_held) return;
    _held = true;
    // iOS keeps its launch screen up until Flutter's first frame. Hold that
    // frame until the picture is decoded, or the logo would blink out.
    final binding = WidgetsBinding.instance..deferFirstFrame();
    precacheImage(LaunchScreen.image, context, onError: (_, __) {})
        .whenComplete(binding.allowFirstFrame);
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_app case final app?) app,
          if (!_gone)
            IgnorePointer(
              key: const ValueKey('launch'),
              child: AnimatedOpacity(
                opacity: _fading ? 0 : 1,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOut,
                onEnd: () => setState(() => _gone = true),
                child: _failed ? const _LaunchFailed() : const LaunchScreen(),
              ),
            ),
        ],
      ),
    );
  }
}

class _LaunchFailed extends StatelessWidget {
  const _LaunchFailed();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: VortexColors.backgroundDark,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            "VEX Vortex couldn't start. Close the app and open it again.",
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'Barlow',
                fontSize: 17,
                height: 1.4,
                color: VortexColors.inkPrimaryDark),
          ),
        ),
      ),
    );
  }
}
