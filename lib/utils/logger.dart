import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:logger/logger.dart';

/// Single shared logger. Compact output, no boxes — readable in device logs.
///
/// Release builds only emit warnings and errors. Device logs are readable by
/// anyone who can attach Console.app to the phone, and the debug/info stream
/// narrates cache keys, event ids and API paths — no secrets, but no reason
/// to broadcast the app's whole request pattern from a sideloaded build.
final log = Logger(
  level: kReleaseMode ? Level.warning : Level.debug,
  printer: PrettyPrinter(
    methodCount: 0,
    errorMethodCount: 5,
    lineLength: 90,
    colors: false,
    printEmojis: false,
    dateTimeFormat: DateTimeFormat.onlyTime,
  ),
);
