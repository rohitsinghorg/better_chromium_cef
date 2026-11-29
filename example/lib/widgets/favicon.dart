import '../icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

/// A site's icon: the page-declared favicon when known, otherwise
/// `/favicon.ico` of the site, falling back to a globe glyph.
class Favicon extends StatelessWidget {
  const Favicon({
    super.key,
    this.faviconUrls = const [],
    this.pageUrl,
    this.size = 14,
    this.fallback,
  });

  /// URLs from `ChromiumController.faviconUrls` (first usable one wins).
  final List<String> faviconUrls;

  /// Used to guess `/favicon.ico` when no favicon URL is known.
  final String? pageUrl;
  final double size;
  final IconData? fallback;

  /// Favicon URLs that tabs have reported, by host, so bookmarks, history
  /// and suggestions show the same icon as the site's tab.
  static final Map<String, String> knownByHost = {};

  static String _host(String? url) {
    final host = Uri.tryParse(url ?? '')?.host ?? '';
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// Remembers the icon a tab reported for [pageUrl].
  static void remember(String pageUrl, List<String> faviconUrls) {
    final usable = pick(faviconUrls, null);
    final host = _host(pageUrl);
    if (usable != null && host.isNotEmpty) knownByHost[host] = usable;
  }

  /// The image URL to load, or null if there is nothing to try.
  static String? pick(List<String> faviconUrls, String? pageUrl) {
    for (final u in faviconUrls) {
      final lower = u.toLowerCase();
      // Flutter cannot decode SVG; data: URLs are fine.
      if (lower.endsWith('.svg') || lower.contains('.svg?')) continue;
      if (lower.startsWith('http') || lower.startsWith('data:image')) return u;
    }
    final known = knownByHost[_host(pageUrl)];
    if (known != null) return known;
    final uri = Uri.tryParse(pageUrl ?? '');
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}/favicon.ico';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final glyph = Icon(
      fallback ?? AppIcons.globe,
      size: size,
      color: IconTheme.of(context).color ?? scheme.mutedForeground,
    );
    final url = pick(faviconUrls, pageUrl);
    if (url == null) {
      return SizedBox.square(
        dimension: size,
        child: Center(child: glyph),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.18),
        child: Image.network(
          url,
          width: size,
          height: size,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          // Fetch at a crisp size for the screen.
          cacheWidth: (size * MediaQuery.devicePixelRatioOf(context) * 2)
              .round(),
          errorBuilder: (_, _, _) => Center(child: glyph),
          frameBuilder: (_, child, frame, wasSync) =>
              frame == null && !wasSync ? Center(child: glyph) : child,
        ),
      ),
    );
  }
}
