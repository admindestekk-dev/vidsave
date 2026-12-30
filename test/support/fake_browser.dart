import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class FakeBrowserPlatform extends InAppWebViewPlatform {
  late FakeBrowserView view;
  final controller = FakeBrowserController();

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) => FakeBrowserCookieManager(params);

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) => view = FakeBrowserView(params, controller);
}

class FakeBrowserView extends PlatformInAppWebViewWidget {
  FakeBrowserView(super.params, this.controller) : super.implementation();

  final FakeBrowserController controller;
  bool created = false;

  @override
  Widget build(BuildContext context) {
    if (!created) {
      created = true;
      controller.url ??= params.initialUrlRequest?.url;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        params.onWebViewCreated?.call(controllerFromPlatform(controller));
      });
    }
    return const SizedBox.expand();
  }

  void open(String url) {
    controller.url = WebUri(url);
    final wrapped = controllerFromPlatform(controller);
    params.onLoadStart?.call(wrapped, controller.url);
    params.onLoadStop?.call(wrapped, controller.url);
  }

  void loadResource(String url) {
    params.onLoadResource?.call(
      controllerFromPlatform(controller),
      LoadedResource(url: WebUri(url)),
    );
  }

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class FakeBrowserController extends PlatformInAppWebViewController {
  FakeBrowserController()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 1),
      );

  WebUri? url;
  String? script;
  JavaScriptHandlerCallback? onVideoPlay;
  JavaScriptHandlerCallback? onVideoDetected;
  bool canGoBackValue = false;
  int goBackCalls = 0;

  @override
  Future<WebUri?> getUrl() async => url;

  @override
  Future<InAppWebViewSettings?> getSettings() async =>
      InAppWebViewSettings(userAgent: 'FakeBrowser/1.0');

  @override
  Future<bool> canGoBack() async => canGoBackValue;

  @override
  Future<void> goBack() async {
    goBackCalls++;
    canGoBackValue = false;
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    url = urlRequest.url;
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    script = source;
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    if (handlerName == 'videoPlay') onVideoPlay = callback;
    if (handlerName == 'onVideoDetected') onVideoDetected = callback;
  }

  @override
  void dispose({bool isKeepAlive = false}) {}
}

class FakeBrowserCookieManager extends PlatformCookieManager {
  FakeBrowserCookieManager(super.params) : super.implementation();

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async => [Cookie(name: 'session', value: 'webview-token')];
}
