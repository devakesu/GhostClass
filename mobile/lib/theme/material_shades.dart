import 'package:material_ui/material_ui.dart';

/// Standard Flutter Material palette shade values that avoid `material_ui`'s
/// 8-entry [MaterialColor] swatch `RangeError` on `.shade400`–`.shade800`.
abstract final class MaterialShades {
  static const Color amber400 = Color(0xFFFFCA28);
  static const Color amber500 = Color(0xFFFFC107);
  static const Color amber600 = Color(0xFFFFB300);
  static const Color amber700 = Color(0xFFFFA000);
  static const Color amber800 = Color(0xFFFF8F00);

  static const Color blue500 = Color(0xFF2196F3);
  static const Color blue600 = Color(0xFF1E88E5);

  static const Color green500 = Color(0xFF4CAF50);
  static const Color green600 = Color(0xFF43A047);

  static const Color orange500 = Color(0xFFFF9800);
  static const Color orange600 = Color(0xFFFB8C00);

  static const Color red500 = Color(0xFFF44336);
  static const Color red600 = Color(0xFFE53935);
  static const Color red700 = Color(0xFFD32F2F);
}
