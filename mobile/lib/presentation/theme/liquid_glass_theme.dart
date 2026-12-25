import 'package:flutter/cupertino.dart';

import '../../core/platform/platform_capabilities.dart';

/// StyleKit Liquid Glass design tokens for JMlis Mobile & Desktop.
class LiquidTokens {
  LiquidTokens._();

  // Light Palette (Warm Paper & Deep Sea)
  static const Color lightPaper = Color(0xFFF3F2ED);
  static const Color lightSolid = Color(0xFFFCFCFA);
  static const Color lightElevated = Color(0xFFE9ECE8);
  static const Color lightInk = Color(0xFF202929);
  static const Color lightMuted = Color(0xFF4C5D57);
  static const Color lightScene = Color(0xFF25414A);
  static const Color lightSceneDeep = Color(0xFF172B32);
  static const Color lightSaltMist = Color(0xFFE4EFEB);
  static const Color lightIce = Color(0xFFC7E4E5);
  static const Color lightFocus = Color(0xFF557B79);

  // Light Desktop Palette (Crisp Architectural Paper & Deep Sea)
  static const Color lightCanvasDesktop = Color(0xFFF5F6F4);
  static const Color lightChromeDesktop = Color(0xFFECEFE9);
  static const Color lightSolidDesktop = Color(0xFFFFFFFF);
  static const Color lightHover = Color(0xFFE3E9E5);

  // Dark Palette (Deep Sea Night)
  static const Color darkCanvas = Color(0xFF0E1619);
  static const Color darkSolid = Color(0xFF162328);
  static const Color darkElevated = Color(0xFF1D2D33);
  static const Color darkInk = Color(0xFFEEF4F2);
  static const Color darkMuted = Color(0xFF9AB0AA);
  static const Color darkScene = Color(0xFF1C343D);
  static const Color darkSceneDeep = Color(0xFF0B1418);
  static const Color darkIce = Color(0xFFC7E4E5);
  static const Color darkFocus = Color(0xFF7EB3B0);

  // Dark Desktop Palette (Midnight Slate & Deep Sea)
  static const Color darkCanvasDesktop = Color(0xFF0B1216);
  static const Color darkChromeDesktop = Color(0xFF101A20);
  static const Color darkSolidDesktop = Color(0xFF152229);
  static const Color darkHover = Color(0xFF1E3039);

  // Semantic
  static const Color successLight = Color(0xFF2A7B62);
  static const Color successDark = Color(0xFF45B692);
  static const Color dangerLight = Color(0xFFC53D43);
  static const Color dangerDark = Color(0xFFE56B6F);

  // Radii & Spacing
  static const double radiusPill = 999.0;
  static const double radiusCard = 24.0;
  static const double radiusCover = 16.0;
  static const double radiusSheet = 28.0;

  // Desktop Radii
  static const double desktopRadiusCard = 14.0;
  static const double desktopRadiusPanel = 16.0;
  static const double desktopRadiusControl = 10.0;
  static const double desktopRadiusCover = 10.0;

  // Motion
  static const Duration pressDuration = Duration(milliseconds: 110);
  static const Duration releaseDuration = Duration(milliseconds: 420);
  static const SpringDescription springPhysics = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 20.0,
  );

  // Platform-native typography to prevent mixed CJK DirectWrite fallback weights
  static String? get primaryFontFamily {
    if (isWindowsPlatform) return 'Microsoft YaHei UI';
    if (isMacOSPlatform) return 'PingFang SC';
    if (isLinuxPlatform) return 'Noto Sans CJK SC';
    return null;
  }

  static List<String> get fontFamilyFallback {
    if (isWindowsPlatform) {
      return const ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'Segoe UI Symbol'];
    }
    if (isMacOSPlatform) {
      return const ['PingFang SC', 'Hiragino Sans GB', 'SF Pro Text'];
    }
    if (isLinuxPlatform) {
      return const ['Noto Sans CJK SC', 'WenQuanYi Micro Hei', 'DejaVu Sans'];
    }
    return const [];
  }

  static CupertinoTextThemeData buildTextTheme({required bool dark}) {
    final ink = dark ? darkInk : lightInk;
    final muted = dark ? darkMuted : lightMuted;
    final primary = dark ? darkIce : lightScene;
    final family = primaryFontFamily;
    final fallback = fontFamilyFallback;
    final ls = isDesktopPlatform ? 0.0 : null;

    TextStyle base({
      required double fontSize,
      FontWeight fontWeight = FontWeight.w400,
      Color? color,
      double? letterSpacing,
      double? height,
    }) {
      return TextStyle(
        fontFamily: family,
        fontFamilyFallback: fallback,
        fontSize: fontSize,
        fontWeight: fontWeight,
        color: color ?? ink,
        letterSpacing: letterSpacing ?? ls,
        height: height,
        decoration: TextDecoration.none,
      );
    }

    return CupertinoTextThemeData(
      primaryColor: primary,
      textStyle: base(fontSize: isDesktopPlatform ? 14 : 16, height: 1.4),
      actionTextStyle: base(fontSize: isDesktopPlatform ? 14 : 16, fontWeight: FontWeight.w500, color: primary),
      tabLabelTextStyle: base(fontSize: 11, fontWeight: FontWeight.w500, color: muted),
      navTitleTextStyle: base(fontSize: isDesktopPlatform ? 16 : 17, fontWeight: FontWeight.w600),
      navLargeTitleTextStyle: base(
        fontSize: isDesktopPlatform ? 24 : 32,
        fontWeight: FontWeight.w700,
        letterSpacing: isDesktopPlatform ? -0.2 : -0.5,
      ),
      navActionTextStyle: base(fontSize: isDesktopPlatform ? 14 : 16, fontWeight: FontWeight.w500, color: primary),
      pickerTextStyle: base(fontSize: 18),
      dateTimePickerTextStyle: base(fontSize: 18),
    );
  }

  static bool isDark(BuildContext context) =>
      CupertinoTheme.brightnessOf(context) == Brightness.dark;

  static Color canvas(BuildContext context) {
    if (isDesktopPlatform) {
      return isDark(context) ? darkCanvasDesktop : lightCanvasDesktop;
    }
    return isDark(context) ? darkCanvas : lightPaper;
  }

  static Color chrome(BuildContext context) =>
      isDark(context) ? darkChromeDesktop : lightChromeDesktop;

  static Color hover(BuildContext context) =>
      isDark(context) ? darkHover : lightHover;

  static Color solid(BuildContext context) {
    if (isDesktopPlatform) {
      return isDark(context) ? darkSolidDesktop : lightSolidDesktop;
    }
    return isDark(context) ? darkSolid : lightSolid;
  }

  static Color elevated(BuildContext context) =>
      isDark(context) ? darkElevated : lightElevated;

  static Color ink(BuildContext context) =>
      isDark(context) ? darkInk : lightInk;

  static Color muted(BuildContext context) =>
      isDark(context) ? darkMuted : lightMuted;

  static Color scene(BuildContext context) =>
      isDark(context) ? darkScene : lightScene;

  static Color accent(BuildContext context) =>
      isDark(context) ? darkFocus : lightFocus;

  static Color accentStrong(BuildContext context) =>
      isDark(context) ? darkIce : lightScene;

  static Color accentSoft(BuildContext context) => isDark(context)
      ? darkIce.withValues(alpha: 0.14)
      : lightFocus.withValues(alpha: 0.14);

  static Color separator(BuildContext context) => isDark(context)
      ? const Color(0x1EE4EFEB)
      : const Color(0x1A202929);

  static double cardRadius(BuildContext context) =>
      isDesktopPlatform ? desktopRadiusCard : radiusCard;

  static double coverRadius(BuildContext context) =>
      isDesktopPlatform ? desktopRadiusCover : radiusCover;

  static Color clearGlassFill(BuildContext context, {bool onDarkScene = false}) {
    if (onDarkScene) {
      return const Color(0xFF0F1920).withValues(alpha: 0.28);
    }
    return isDark(context)
        ? const Color(0xFF16242A).withValues(alpha: 0.62)
        : const Color(0xFFF7F9F7).withValues(alpha: 0.72);
  }

  static Color tintedGlassFill(BuildContext context) => isDark(context)
      ? const Color(0xFF111D25).withValues(alpha: 0.90)
      : const Color(0xFFF2F5F2).withValues(alpha: 0.90);
}
