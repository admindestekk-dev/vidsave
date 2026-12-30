import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../app_localizations.dart';
import '../browser_input.dart';

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({
    super.key,
    required this.onDownload,
    this.searchQuery,
    this.searchId = 0,
    this.isActive = true,
    this.showLongVideoHint = false,
  });

  final Future<void> Function(String url, Map<String, String> headers)
  onDownload;
  final String? searchQuery;
  final int searchId;
  final bool isActive;
  final bool showLongVideoHint;

  @override
  State<BrowserScreen> createState() => BrowserScreenState();
}

class BrowserScreenState extends State<BrowserScreen> {
  final _address = TextEditingController();
  InAppWebViewController? _controller;
  String? _currentUrl;
  Uri? _pendingUrl;
  String? _detectedMediaUrl;
  final Set<String> _seenMediaUrls = <String>{};
  bool _isStartingDownload = false;

  static const _videoListener = r'''
(() => {
  if (window.__vidsaveMediaObserver) return;
  window.__vidsaveMediaObserver = true;
  const reported = new Set();
  const resolveUrl = value => {
    try {
      const requestUrl = typeof Request !== 'undefined' && value instanceof Request
        ? value.url
        : value;
      const url = new URL(requestUrl, location.href);
      return /^https?:$/.test(url.protocol) ? url : null;
    } catch (_) {
      return null;
    }
  };
  const isMediaUrl = value => {
    const url = resolveUrl(value);
    if (!url) return false;
    const fullUrl = url.href.toLowerCase();
    const path = url.pathname.toLowerCase();
    if (path.endsWith('.ts')) return false;
    return /\.(m3u8|mp4|mpd)(?:$|[?#&])/.test(fullUrl) ||
      /master\.json(?:$|[?#&])/.test(fullUrl) ||
      fullUrl.includes('video/');
  };
  const report = value => {
    const url = resolveUrl(value);
    if (!url || !isMediaUrl(url.href) || reported.has(url.href)) return;
    reported.add(url.href);
    const bridge = window.flutter_inappwebview;
    if (bridge) bridge.callHandler('onVideoDetected', url.href);
  };
  const originalFetch = window.fetch;
  if (typeof originalFetch === 'function') {
    window.fetch = function(input) {
      report(input);
      return originalFetch.apply(this, arguments);
    };
  }
  const originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(method, url) {
    report(url);
    return originalOpen.apply(this, arguments);
  };
  const inspectElement = element => {
    if (!(element instanceof Element)) return;
    if (element.matches('video, source')) {
      report(element.getAttribute('src'));
      if (element instanceof HTMLVideoElement) {
        report(element.currentSrc);
        element.addEventListener('play', () => {
          report(element.currentSrc || element.getAttribute('src'));
          const bridge = window.flutter_inappwebview;
          if (bridge) bridge.callHandler('videoPlay', element.currentSrc || element.src || '');
        });
      }
    }
    element.querySelectorAll('video, source').forEach(inspectElement);
  };
  const observer = new MutationObserver(records => {
    records.forEach(record => {
      if (record.type === 'attributes') {
        inspectElement(record.target);
      } else {
        record.addedNodes.forEach(inspectElement);
      }
    });
  });
  observer.observe(document, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ['src']
  });
  inspectElement(document.documentElement);
})();
''';

  @override
  void didUpdateWidget(covariant BrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchId != oldWidget.searchId && widget.searchQuery != null) {
      _load(googleSearchUri(widget.searchQuery!));
    }
    if (oldWidget.isActive && !widget.isActive) {
      _resetDetectedMedia();
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _resetDetectedMedia() {
    _detectedMediaUrl = null;
    _seenMediaUrls.clear();
    _isStartingDownload = false;
  }

  void _load(Uri url) {
    _currentUrl = null;
    _resetDetectedMedia();
    _address.text = url.toString();
    final controller = _controller;
    if (controller == null) {
      _pendingUrl = url;
    } else {
      unawaited(_loadUrl(controller, url));
    }
  }

  Future<void> _loadUrl(InAppWebViewController controller, Uri url) async {
    try {
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(url.toString())),
      );
    } catch (error, stack) {
      debugPrint('Browser navigation error: $error\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).text('browser_load_error'),
            ),
          ),
        );
      }
    }
  }

  void _submit(String input) {
    final value = input.trim();
    if (value.isEmpty) return;
    if (startsWithHttpScheme(value) && !isHttpUrl(value)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context).text('quick_download_empty_url'),
          ),
        ),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    _load(isHttpUrl(value) ? Uri.parse(value) : googleSearchUri(value));
  }

  Future<bool> handleSystemBack() async {
    final controller = _controller;
    if (controller == null || !await controller.canGoBack()) return false;
    await controller.goBack();
    return true;
  }

  void _pageChanged(String? url) {
    if (_currentUrl != url) {
      _resetDetectedMedia();
      _currentUrl = url;
      if (mounted) setState(() {});
    }
    if (url != null) _address.text = url;
  }

  bool _isMediaUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    final path = uri.path.toLowerCase();
    if (path.endsWith('.ts')) return false;
    return RegExp(r'\.(m3u8|mp4|mpd)(?:$|[?#&])')
            .hasMatch(value.toLowerCase()) ||
        RegExp(r'master\.json(?:$|[?#&])').hasMatch(value.toLowerCase()) ||
        value.toLowerCase().contains('video/');
  }

  void _mediaDetected(String rawUrl) {
    final url = rawUrl.trim();
    if (!mounted || !widget.isActive || !_isMediaUrl(url)) return;
    if (!_seenMediaUrls.add(url)) return;
    setState(() {
      _detectedMediaUrl ??= url;
    });
    if (_detectedMediaUrl == url) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).text('browser_video_ready'),
            ),
          ),
        );
    }
  }

  Future<String?> _readCurrentUrl(InAppWebViewController controller) async {
    try {
      return (await controller.getUrl())?.toString();
    } catch (error, stack) {
      debugPrint('Browser URL read error: $error\n$stack');
      if (mounted && widget.isActive) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).text('browser_load_error'),
            ),
          ),
        );
      }
      return null;
    }
  }

  Future<void> _videoPlayed(List<dynamic> args) async {
    if (args.length == 1 && args.first is String) {
      _mediaDetected(args.first as String);
    }
  }

  Future<void> _downloadDetectedMedia() async {
    final controller = _controller;
    final mediaUrl = _detectedMediaUrl;
    if (controller == null || mediaUrl == null || _isStartingDownload) return;
    setState(() => _isStartingDownload = true);
    try {
      final pageUrl = await _readCurrentUrl(controller);
      if (!mounted || !widget.isActive || pageUrl == null) return;
      final headers = await _downloadHeaders(
        controller: controller,
        mediaUrl: mediaUrl,
        pageUrl: pageUrl,
      );
      await widget.onDownload(mediaUrl, headers);
    } catch (error, stackTrace) {
      debugPrint('Browser video download request failed: $error\n$stackTrace');
      if (mounted && widget.isActive) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).text('browser_load_error'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isStartingDownload = false);
    }
  }

  Future<void> _injectVideoListener(InAppWebViewController controller) async {
    try {
      await controller.evaluateJavascript(source: _videoListener);
    } catch (error, stack) {
      debugPrint('Browser video listener error: $error\n$stack');
    }
  }

  Future<Map<String, String>> _downloadHeaders({
    required InAppWebViewController controller,
    required String mediaUrl,
    required String pageUrl,
  }) async {
    final headers = <String, String>{'Referer': pageUrl};
    final settings = await controller.getSettings();
    final configuredUserAgent = settings?.userAgent?.trim() ?? '';
    headers['User-Agent'] = configuredUserAgent.isNotEmpty
        ? configuredUserAgent
        : await InAppWebViewController.getDefaultUserAgent();

    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(mediaUrl),
      webViewController: controller,
    );
    if (cookies.isNotEmpty) {
      headers['Cookie'] = cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    }
    return headers;
  }

  @override
  Widget build(BuildContext context) {
    final initialUrl = widget.searchQuery == null
        ? Uri.https('www.google.com', '/')
        : googleSearchUri(widget.searchQuery!);
    return SafeArea(
      child: Column(
        children: [
          if (widget.showLongVideoHint)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: Card(
                color: const Color(0xFFE5F3F4),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        color: Color(0xFF17656D),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          AppLocalizations.of(context)
                              .text('long_video_browser_tip'),
                          style: const TextStyle(
                            color: Color(0xFF17656D),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _address,
              textInputAction: TextInputAction.go,
              onSubmitted: _submit,
              decoration: InputDecoration(
                hintText: AppLocalizations.of(context)
                    .text('browser_address_hint'),
                prefixIcon: const Icon(Icons.public),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: () => _submit(_address.text),
                ),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          if (_detectedMediaUrl != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _isStartingDownload
                      ? null
                      : _downloadDetectedMedia,
                  icon: _isStartingDownload
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_rounded),
                  label: Text(
                    AppLocalizations.of(context).text('browser_download_yes'),
                  ),
                ),
              ),
            ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(initialUrl.toString())),
              initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
              onWebViewCreated: (controller) {
                _controller = controller;
                controller.addJavaScriptHandler(
                  handlerName: 'onVideoDetected',
                  callback: (args) {
                    if (args.length == 1) _mediaDetected(args.first.toString());
                  },
                );
                controller.addJavaScriptHandler(
                  handlerName: 'videoPlay',
                  callback: _videoPlayed,
                );
                final pending = _pendingUrl;
                _pendingUrl = null;
                if (pending != null) _load(pending);
              },
              onLoadStart: (controller, url) {
                _resetDetectedMedia();
                _currentUrl = null;
                unawaited(_injectVideoListener(controller));
                _pageChanged(url?.toString());
              },
              onUpdateVisitedHistory: (controller, url, isReload) =>
                  _pageChanged(url?.toString()),
              onLoadStop: (controller, url) async {
                if (url == null || url.toString() != _currentUrl) return;
                await _injectVideoListener(controller);
              },
              onLoadResource: (controller, resource) {
                _mediaDetected(resource.url.toString());
              },
              onReceivedError: (controller, request, error) {
                if (request.isForMainFrame == true && widget.isActive) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        '${AppLocalizations.of(context).text('browser_load_error')}: ${error.description}',
                      ),
                    ),
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
