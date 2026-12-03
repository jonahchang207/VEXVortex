import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/env.dart';
import 'providers/app_providers.dart';
import 'services/api_key_rotator.dart';
import 'ui/navigation/app_router.dart';
import 'ui/navigation/keyboard_shortcuts.dart';
import 'ui/navigation/web_chrome.dart';
import 'ui/theme/app_theme.dart';
import 'ui/layout/breakpoints.dart';
import 'ui/theme/colors.dart';
import 'utils/logger.dart';

Future<void> main() async {
  // Real paths (/team/1698V), not /#/team/1698V — Vercel serves the SPA
  // fallback for deep links. A no-op off the web.
  usePathUrlStrategy();
  WidgetsFlutterBinding.ensureInitialized();

  // Load local prefs + the ADT key inventory before first frame.
  final prefs = await SharedPreferences.getInstance();
  final rotator = ApiKeyRotator();
  await rotator.loadFromAsset();

  // Supabase init is allowed to fail (device offline at launch): the app
  // still runs, cache reads/writes just no-op until restart.
  var supabaseUp = true;
  try {
    await Supabase.initialize(
      url: _supabaseUrl(),
      publishableKey: Env.supabasePublishableKey,
    );
  } catch (e) {
    supabaseUp = false;
    log.e('Supabase init failed — running without cache: $e');
  }

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiKeyRotatorProvider.overrideWithValue(rotator),
        supabaseEnabledProvider.overrideWithValue(supabaseUp),
      ],
      child: VexVortexApp(router: buildAppRouter()),
    ),
  );
}

/// The Supabase API URL. A path (the website's `--dart-define=SUPABASE_URL=/sb`)
/// means "this site's own origin": Vercel rewrites `/sb/*` to the MacServer's
/// public Funnel. Same-origin matters — a browser on the team's tailnet
/// resolves the Funnel host to its private 100.x address, and Chrome's
/// Private Network Access blocks a public page from calling it, so a direct
/// call would silently hang for exactly the people most likely to use it.
String _supabaseUrl() {
  const url = Env.supabaseUrl;
  return url.startsWith('/') ? Uri.base.resolve(url).toString() : url;
}

class VexVortexApp extends ConsumerWidget {
  final GoRouter router;

  const VexVortexApp({super.key, required this.router});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      title: 'VEX Vortex',
      debugShowCheckedModeBanner: false,
      // The board is dark, full stop: there is no daylight appearance to
      // resolve, so both slots get the same theme and the mode is pinned.
      theme: AppTheme.dark(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.dark,
      routerConfig: router,
      scrollBehavior: const _VortexScrollBehavior(),
      builder: (context, child) {
        // Browser chrome is the board's own background.
        WebChrome.setThemeColor(VortexColors.backgroundDark);
        // Desktop scaling: on big windows, type grows a little with the
        // window (on top of the user's own text-size setting).
        final mq = MediaQuery.of(context);
        final f = Breakpoints.desktopScale(mq.size.width);
        return MediaQuery(
          data: f == 1.0
              ? mq
              : mq.copyWith(
                  textScaler: TextScaler.linear(mq.textScaler.scale(1) * f)),
          child: AppKeyboardShortcuts(
            router: router,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }
}

/// Wheel and trackpad scroll natively everywhere; touch and stylus drag as
/// on the phone. Mouse *drag*-to-scroll is a desktop-dev convenience only —
/// in release a mouse drag selects text instead (detail screens are
/// selectable on the web).
class _VortexScrollBehavior extends MaterialScrollBehavior {
  const _VortexScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.unknown,
        if (kDebugMode) PointerDeviceKind.mouse,
      };
}
