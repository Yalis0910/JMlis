import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// Centralized platform capability flags so feature code avoids scattered
/// raw `Platform.is*` checks and remains safe in tests / non-mobile targets.
bool get isDesktopPlatform =>
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

bool get isWindowsPlatform => !kIsWeb && Platform.isWindows;

bool get isMacOSPlatform => !kIsWeb && Platform.isMacOS;

bool get isLinuxPlatform => !kIsWeb && Platform.isLinux;

bool get isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

bool get supportsCameraQrScan => isMobilePlatform;

bool get supportsBiometricLock => isMobilePlatform;

bool get supportsApkSelfInstall => !kIsWeb && Platform.isAndroid;
