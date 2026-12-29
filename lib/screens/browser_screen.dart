import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../app_localizations.dart';
import '../browser_input.dart';
import '../youtube_restriction.dart';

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
  ModalRoute<void>? _promptRoute;
  bool _promptShowing = false;
  int _navigationId = 0;

  static const _videoListener = r'''
(() => {
  if (window.__vidsaveVideoObserver) return;
  const seen = new WeakSet();
  const watch = video => {
    if (seen.has(video)) return;
    seen.add(video);
    const notify = () => {
      window.flutter_inappwebview.callHandler('videoPlay', {
        mediaUrl: video.currentSrc || video.src || '',
        pageUrl: window.location.href
      });
    };
    video.addEventListener('play', notify);
    if (!video.paused && !video.ended) notify();
  };
  const scan = node => {
    if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.DOCUMENT_NODE) return;
    if (node.matches && node.matches('video')) watch(node);
    node.querySelectorAll('video').forEach(watch);
  };
  scan(document);
  window.__vidsaveVideoObserver = new MutationObserver(records => {
    records.forEach(record => record.addedNodes.forEach(scan));
  });
  window.__vidsaveVideoObserver.observe(document.documentElement, {childList: true, subtree: true});
})();
''';

  @override
  void didUpdateWidget(covariant BrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchId != oldWidget.searchId && widget.searchQuery != null) {
      _load(googleSearchUri(widget.searchQuery!));
    }
    if (oldWidget.isActive && !widget.isActive) {
      _dismissPrompt();
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _dismissPrompt() {
    final route = _promptRoute;
    _promptRoute = null;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  void _load(Uri url) {
    _navigationId++;
    _currentUrl = null;
    _dismissPrompt();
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
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(url.toString())));
    } catch (error, stack) {
      debugPrint('Browser navigation error: $error\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).text('browser_load_error'))),
        );
      }
    }
  }

  void _submit(String input) {
    final value = input.trim();
    if (value.isEmpty) return;
    if (startsWithHttpScheme(value) && !isHttpUrl(value)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).text('quick_download_empty_url'))),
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
      _navigationId++;
      _dismissPrompt();
      _currentUrl = url;
    }
    if (url != null) _address.text = url;
  }

  bool _mayOfferDownload(String url) {
    final lower = url.toLowerCase();
    return isHttpUrl(url) &&
        !lower.contains('youtube.com') &&
        !lower.contains('youtu.be') &&
        !isYouTubeUrl(url);
  }

  Future<String?> _readCurrentUrl(InAppWebViewController controller) async {
    try {
      return (await controller.getUrl())?.toString();
    } catch (error, stack) {
      debugPrint('Browser URL read error: $error\n$stack');
      if (mounted && widget.isActive) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).text('browser_load_error'))),
        );
      }
      return null;
    }
  }

  Future<void> _videoPlayed(
    InAppWebViewController controller,
    List<dynamic> args,
  ) async {
    if (!mounted || !widget.isActive || _promptShowing || args.length != 1) {
      return;
    }
    final event = args.first;
    final pageUrl = event is Map
        ? event['pageUrl']?.toString() ?? ''
        : event is String
        ? event
        : '';
    final rawMediaUrl = event is Map
        ? event['mediaUrl']?.toString() ?? ''
        : pageUrl;
    final mediaUrl = isHttpUrl(rawMediaUrl) ? rawMediaUrl : pageUrl;
    if (!_mayOfferDownload(pageUrl)) return;
    final navigationId = _navigationId;
    final current = await _readCurrentUrl(controller);
    if (!mounted ||
        !widget.isActive ||
        _promptShowing ||
        navigationId != _navigationId ||
        current != pageUrl ||
        _currentUrl != current ||
        !_mayOfferDownload(current!)) {
      return;
    }

    _promptShowing = true;
    try {
      final download = await showModalBottomSheet<bool>(
        context: context,
        builder: (sheetContext) {
          _promptRoute = ModalRoute.of(sheetContext);
          final l10n = AppLocalizations.of(sheetContext);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.text('browser_download_question'),
                      style: Theme.of(sheetContext).textTheme.titleMedium),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(sheetContext, false),
                        child: Text(l10n.text('browser_download_no')),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () => Navigator.pop(sheetContext, true),
                        child: Text(l10n.text('browser_download_yes')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
      _promptRoute = null;
      if (download == true &&
          mounted &&
          widget.isActive &&
          navigationId == _navigationId &&
          await _readCurrentUrl(controller) == pageUrl &&
          mounted &&
          widget.isActive &&
          navigationId == _navigationId) {
        final headers = await _downloadHeaders(
          controller: controller,
          mediaUrl: mediaUrl,
          pageUrl: pageUrl,
        );
        await widget.onDownload(mediaUrl, headers);
      }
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
      _promptRoute = null;
      _promptShowing = false;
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
                hintText: AppLocalizations.of(context).text('browser_address_hint'),
                prefixIcon: const Icon(Icons.public),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: () => _submit(_address.text),
                ),
                border: const OutlineInputBorder(),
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
                  handlerName: 'videoPlay',
                  callback: (args) => _videoPlayed(controller, args),
                );
                final pending = _pendingUrl;
                _pendingUrl = null;
                if (pending != null) _load(pending);
              },
              onLoadStart: (controller, url) {
                _navigationId++;
                _dismissPrompt();
                _currentUrl = null;
                _pageChanged(url?.toString());
              },
              onUpdateVisitedHistory: (controller, url, isReload) =>
                  _pageChanged(url?.toString()),
              onLoadStop: (controller, url) async {
                if (url == null || url.toString() != _currentUrl) return;
                try {
                  await controller.evaluateJavascript(source: _videoListener);
                } catch (error, stack) {
                  debugPrint('Browser video listener error: $error\n$stack');
                  if (mounted && widget.isActive) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      SnackBar(content: Text(AppLocalizations.of(this.context).text('browser_load_error'))),
                    );
                  }
                }
              },
              onReceivedError: (controller, request, error) {
                if (request.isForMainFrame == true && widget.isActive) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('${AppLocalizations.of(context).text('browser_load_error')}: ${error.description}')),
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
