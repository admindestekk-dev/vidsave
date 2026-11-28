enum SocialWebPlatform { instagram, tiktok, facebook }

bool _hostMatches(String host, String domain) =>
    host == domain || host.endsWith('.$domain');

Uri? _secureUri(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      !uri.isScheme('https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443) {
    return null;
  }
  return uri;
}

SocialWebPlatform? _platformForHost(String host) {
  host = host.toLowerCase();
  if (_hostMatches(host, 'instagram.com') || _hostMatches(host, 'instagr.am')) {
    return SocialWebPlatform.instagram;
  }
  if (_hostMatches(host, 'tiktok.com')) return SocialWebPlatform.tiktok;
  if (_hostMatches(host, 'facebook.com') ||
      _hostMatches(host, 'fb.com') ||
      _hostMatches(host, 'fb.watch')) {
    return SocialWebPlatform.facebook;
  }
  return null;
}

SocialWebPlatform? socialWebPlatform(String url) {
  final uri = _secureUri(url);
  return uri == null ? null : _platformForHost(uri.host);
}

bool hasSocialWebHost(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && _platformForHost(uri.host) != null;
}

String? normalizeSocialWebUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.userInfo.isNotEmpty) return null;
  final secure = uri.isScheme('http') && uri.port == 80
      ? uri.replace(scheme: 'https', port: 443)
      : uri;
  return socialWebPlatform(secure.toString()) == null ? null : secure.toString();
}

bool isSocialMediaCdn(String url, SocialWebPlatform platform) {
  final uri = _secureUri(url);
  if (uri == null ||
      uri.queryParameters.containsKey('bytestart') ||
      uri.queryParameters.containsKey('byteend')) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (platform == SocialWebPlatform.tiktok &&
      RegExp(r'^v\d+-webapp(?:-[a-z0-9]+)*\.tiktok\.com$').hasMatch(host)) {
    return true;
  }
  final domains = switch (platform) {
    SocialWebPlatform.instagram => ['cdninstagram.com', 'fbcdn.net'],
    SocialWebPlatform.facebook => ['fbcdn.net', 'fbsbx.com'],
    SocialWebPlatform.tiktok => [
      'tiktokcdn.com',
      'tiktokcdn-us.com',
      'byteoversea.com',
      'ibytedtos.com',
      'tiktokv.com',
    ],
  };
  return domains.any((domain) => _hostMatches(host, domain));
}

/// Returns an identifiable content page, never a feed or login page.
String? socialPostIdentity(String url, SocialWebPlatform platform) {
  final uri = _secureUri(url);
  if (uri == null || socialWebPlatform(url) != platform) return null;
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  if (platform == SocialWebPlatform.instagram) {
    final match = RegExp(r'^/(reel|p|tv)/([^/]+)$').firstMatch(path);
    return match == null ? null : 'instagram:${match[2]}';
  }
  if (platform == SocialWebPlatform.tiktok) {
    final match = RegExp(r'^/@[^/]+/video/(\d+)$').firstMatch(path);
    return match == null ? null : 'tiktok:${match[1]}';
  }
  final match = RegExp(r'/(?:reel|videos|video)/(\d+)(?:/|$)')
      .firstMatch(path);
  final id = match?[1] ??
      ((path == '/watch' || path == '/video.php') ? uri.queryParameters['v'] : null);
  return id != null && RegExp(r'^\d+$').hasMatch(id) ? 'facebook:$id' : null;
}
