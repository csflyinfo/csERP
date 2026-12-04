import 'package:flutter/material.dart';

/// 管理通 · 业务员端主题 —— 严格还原可交互原型的设计 token。
///
/// 色板全部取自 docs/管理通APP-业务员端-可交互原型.html 的 :root 变量：
///   背景 #F4F6F9 / 卡片白 / 主文本 #131721 / 次级 #5B6472 / 弱化 #98A1AF
///   分割线 #EBEEF3(#F2F4F8) / 品牌 #1667E8(#0E4FBC,#EAF1FE)
///   语义色 green #0E9F6E / amber #C97C0A / red #DC3B43 / violet #6C4BE0
///
/// 字体：项目设计规范为思源黑体（Source Han Sans / Noto Sans CJK）+ Inter，
/// 仓库未附带字体文件，不引入第三方字体包。Android 系统对 CJK 的默认回退
/// 即为 Noto Sans CJK（思源黑体的 Google 分发版），拉丁字符回退 Roboto，
/// 与「思源黑体+Inter」视觉目标一致；全程不使用微软雅黑。
class SalesColors {
  SalesColors._();

  // 品牌
  static const Color brand = Color(0xFF1667E8);
  static const Color brandDark = Color(0xFF0E4FBC);
  static const Color brandSoft = Color(0xFFEAF1FE);
  static const Color brandGradientStart = Color(0xFF2E80FF);

  // 中性
  static const Color bg = Color(0xFFF4F6F9);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color ink = Color(0xFF131721);
  static const Color ink2 = Color(0xFF5B6472);
  static const Color ink3 = Color(0xFF98A1AF);
  static const Color line = Color(0xFFEBEEF3);
  static const Color line2 = Color(0xFFF2F4F8);
  static const Color fieldBg = Color(0xFFF5F7FA);
  static const Color btnLineBorder = Color(0xFFDDE3EC);
  static const Color radioBorder = Color(0xFFD3DAE4);
  static const Color placeholder = Color(0xFFA9B2BF);
  static const Color chevron = Color(0xFFC3CAD5);
  static const Color icoActive = Color(0xFFF0F2F6);

  // 语义
  static const Color green = Color(0xFF0E9F6E);
  static const Color greenSoft = Color(0xFFE7F7F1);
  static const Color amber = Color(0xFFC97C0A);
  static const Color amberSoft = Color(0xFFFDF3E3);
  static const Color red = Color(0xFFDC3B43);
  static const Color redSoft = Color(0xFFFDECED);
  static const Color violet = Color(0xFF6C4BE0);
  static const Color violetSoft = Color(0xFFF0ECFD);

  // 徽标灰
  static const Color badgeGrayBg = Color(0xFFF1F3F7);
  static const Color badgeGrayFg = Color(0xFF67707E);
  static const Color badgeDarkBg = Color(0xFF1B2028);
}

/// 原型排版层（.t1/.t2/.t3/.t4/.hero/.xl/.lg 等）。
class SalesText {
  SalesText._();

  static const double t1Size = 15.5;
  static const double t2Size = 14;
  static const double t3Size = 12.5;
  static const double t4Size = 11.5;

  static const TextStyle t1 = TextStyle(
    fontSize: t1Size,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
    color: SalesColors.ink,
  );

  static const TextStyle t2 = TextStyle(
    fontSize: t2Size,
    fontWeight: FontWeight.w500,
    color: SalesColors.ink,
  );

  static const TextStyle t3 = TextStyle(
    fontSize: t3Size,
    height: 1.55,
    color: SalesColors.ink2,
  );

  static const TextStyle t4 = TextStyle(
    fontSize: t4Size,
    height: 1.5,
    color: SalesColors.ink3,
  );

  static const TextStyle hero = TextStyle(
    fontSize: 31,
    fontWeight: FontWeight.w700,
    letterSpacing: -1.1,
    height: 1.08,
    color: SalesColors.ink,
  );

  static const TextStyle xl = TextStyle(
    fontSize: 21,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.5,
    color: SalesColors.ink,
  );

  static const TextStyle lg = TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    color: SalesColors.ink,
  );

  /// 分区小标题（.sec）。
  static const TextStyle sec = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.4,
    color: SalesColors.ink3,
  );

  /// 字段标签（.label）。
  static const TextStyle label = TextStyle(
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
    color: SalesColors.ink2,
  );

  /// 数字使用等宽数字（tnum），对齐原型 .num。
  static const TextStyle tnum = TextStyle(
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

class SalesTheme {
  SalesTheme._();

  /// 卡片圆角（原型 --r:16px）。
  static const double cardRadius = 16;

  /// 按钮高度（原型 .btn height:46px）。
  static const double buttonHeight = 46;

  /// 底部标签栏高度（原型 .tabbar height:78px）。
  static const double tabBarHeight = 78;

  /// 中央「开单」按钮尺寸（原型 .mid-btn 42×42）。
  static const double centerButtonSize = 42;

  static ThemeData get light => ThemeData(
    useMaterial3: true,
    colorScheme: const ColorScheme.light(
      primary: SalesColors.brand,
      onPrimary: Colors.white,
      primaryContainer: SalesColors.brandSoft,
      onPrimaryContainer: SalesColors.brandDark,
      secondary: SalesColors.brandDark,
      onSecondary: Colors.white,
      surface: SalesColors.surface,
      onSurface: SalesColors.ink,
      error: SalesColors.red,
      onError: Colors.white,
      outline: SalesColors.line,
    ),
    scaffoldBackgroundColor: SalesColors.bg,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: const AppBarTheme(
      backgroundColor: SalesColors.surface,
      foregroundColor: SalesColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
    ),
    // 46px 按钮族：主按钮 / 线框 / 幽灵 / 危险，统一 12px 圆角。
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        backgroundColor: SalesColors.brand,
        foregroundColor: Colors.white,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: const BorderSide(color: SalesColors.btnLineBorder),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        foregroundColor: SalesColors.ink,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        foregroundColor: SalesColors.brand,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: SalesColors.fieldBg,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SalesColors.brand, width: 1.2),
      ),
      hintStyle: const TextStyle(fontSize: 15, color: SalesColors.placeholder),
      labelStyle: SalesText.label.copyWith(fontSize: 15),
    ),
    dividerTheme: const DividerThemeData(
      color: SalesColors.line,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Color(0xEE131721),
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 13),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    // 数字文本等宽对齐（原型 .num）。
    textTheme: const TextTheme(
      titleLarge: SalesText.t1,
      bodyMedium: SalesText.t2,
      bodySmall: SalesText.t3,
      labelSmall: SalesText.t4,
    ),
  );

  /// 品牌渐变（原型 logo / 中央开单按钮 / 蓝色数据卡）。
  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [SalesColors.brandGradientStart, SalesColors.brandDark],
  );

  /// 蓝色数据卡渐变（原型 .card.blue）。
  static const LinearGradient blueCardGradient = LinearGradient(
    begin: Alignment(0.9, -0.7),
    end: Alignment.bottomRight,
    colors: [Color(0xFF2A7BF6), SalesColors.brandDark],
  );
}
