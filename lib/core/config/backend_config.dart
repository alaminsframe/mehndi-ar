/// Configuration for the free-tier Cloudflare R2 + Cloudflare Worker backend.
///
/// Once deployed to your Cloudflare account, set [cloudflareWorkerBaseUrl]
/// (or override at build time with `--dart-define=MEHNDI_BACKEND_URL=...`).
class BackendConfig {
  const BackendConfig._();

  static const String cloudflareWorkerBaseUrl = String.fromEnvironment(
    'MEHNDI_BACKEND_URL',
    defaultValue: '',
  );

  static bool get isConfigured => cloudflareWorkerBaseUrl.trim().isNotEmpty;

  static Uri? get catalogUri {
    final base = cloudflareWorkerBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return null;
    return Uri.parse('$base/api/catalog');
  }
}
