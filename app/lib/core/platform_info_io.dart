import 'dart:io';

/// Shown to the user in the server's device list.
String deviceName() => '${Platform.operatingSystem} ${Platform.localHostname}';
