import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';

class NeoPalette {
  static const bgChrome = Color(0xFF080C18);
  static const bgTop = Color(0xFF0A0F1E);
  static const bgBottom = Color(0xFF111827);
  static const cardBg = Color(0xFF161F33);
  static const tileBg = Color(0xFF0F172A);
  static const border = Color(0xFF26334D);
  static const accent = Color(0xFF4F8BFF);
  static const accentDeep = Color(0xFF3B6FE8);
  static const indigo = Color(0xFF6366F1);
  static const emerald = Color(0xFF10B981);
  static const amber = Color(0xFFF59E0B);
  static const danger = Color(0xFFEF4444);
  static const textPrimary = Color(0xFFF8FAFC);
  static const textSecondary = Color(0xFF94A3B8);
  static const textMuted = Color(0xFF64748B);
}

ThemeData neoControlTheme() {
  final base = MyTheme.darkTheme;
  return base.copyWith(
    primaryColor: NeoPalette.accent,
    scaffoldBackgroundColor: NeoPalette.bgTop,
    canvasColor: NeoPalette.bgChrome,
    cardColor: NeoPalette.cardBg,
    dividerColor: NeoPalette.border,
    colorScheme: base.colorScheme.copyWith(
      primary: NeoPalette.accent,
      secondary: NeoPalette.emerald,
      surface: NeoPalette.cardBg,
      background: NeoPalette.bgChrome,
      error: NeoPalette.danger,
    ),
  );
}
