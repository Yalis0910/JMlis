/// No-op Windows registrant for `screen_brightness`.
///
/// Intentionally avoids registering a native Win32 DDC/CI plugin so JMlis
/// never reads or writes physical monitor hardware brightness.
class ScreenBrightnessWindowsNoop {
  ScreenBrightnessWindowsNoop._();

  static void registerWith() {}
}
