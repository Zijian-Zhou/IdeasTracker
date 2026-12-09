import 'package:web/web.dart' as web;

/// Shown to the user in the server's device list.
String deviceName() {
  final ua = web.window.navigator.userAgent;
  final browser = ua.contains('Edg/')
      ? 'Edge'
      : ua.contains('Firefox/')
      ? 'Firefox'
      : ua.contains('Chrome/')
      ? 'Chrome'
      : ua.contains('Safari/')
      ? 'Safari'
      : '浏览器';
  return '网页版 · $browser';
}
