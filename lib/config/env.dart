/// Environment configuration for VEX Vortex.
///
/// Nothing sensitive is hardcoded here. Real values are supplied by CodeMagic
/// at build time via `--dart-define` (Supabase — see the `vex_supabase` group
/// in `codemagic.yaml`) and read here through [String.fromEnvironment]. The
/// literal fallbacks below are inert placeholders for local `flutter
/// analyze`/`flutter test` on the Windows dev machine, which never reaches
/// the real API/DB. The VEX API keys use a separate mechanism — they're
/// loaded at runtime from `assets/api_keys.csv` by the [ApiKeyRotator], with
/// that file itself written by CodeMagic from the `vex_api_keys` group.
abstract final class Env {
  /// VEX Events API (RobotEvents v2-compatible). Overridable at build time —
  /// the browser demo build points this at a same-origin `/api/v2` proxy
  /// (the VEX API sends no CORS headers, so browsers can't call it direct).
  static const String vexApiBaseUrl = String.fromEnvironment(
    'VEX_API_BASE_URL',
    defaultValue: 'https://events.vex.com/api/v2',
  );

  /// Supabase API URL — the self-hosted Supabase on the MacServer (the cloud
  /// project is retired). The default is the public address, a Cloudflare
  /// Tunnel to the MacServer that passes only the app API paths; override with
  /// `--dart-define=SUPABASE_URL=...` (e.g. the tailnet-only
  /// `https://macserver-1.tail9e3c7b.ts.net:8443`).
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://api.jonahchang.com',
  );

  /// Publishable key (safe to embed — RLS governs access; anon is read-only on
  /// the MacServer). Its value is the server's `ANON_KEY`, which the MacServer
  /// admin page serves for client apps at `/api/status` → `public_keys.ANON_KEY`
  /// (tailnet only). Set at CI build time from the `vex_supabase` CodeMagic group.
  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'REPLACE_ME_SUPABASE_PUBLISHABLE_KEY',
  );

  /// Legacy JWT anon key, kept for tooling that doesn't accept the
  /// publishable form yet. Set at CI build time from the same group.
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'REPLACE_ME_SUPABASE_ANON_KEY',
  );

  /// Bundled asset holding one VEX API bearer key per line.
  static const String apiKeysAsset = 'assets/api_keys.csv';
}
