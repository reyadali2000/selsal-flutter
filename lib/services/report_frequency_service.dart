import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// تصنيف دورية التقرير (يومي / أسبوعي / شهري)
enum ReportFrequency {
  all,
  daily,
  weekly,
  monthly,
  unassigned,
}

extension ReportFrequencyDetails on ReportFrequency {
  String get key {
    switch (this) {
      case ReportFrequency.all:
        return 'all';
      case ReportFrequency.daily:
        return 'daily';
      case ReportFrequency.weekly:
        return 'weekly';
      case ReportFrequency.monthly:
        return 'monthly';
      case ReportFrequency.unassigned:
        return 'unassigned';
    }
  }

  String get label {
    switch (this) {
      case ReportFrequency.all:
        return 'الكل';
      case ReportFrequency.daily:
        return 'يومي';
      case ReportFrequency.weekly:
        return 'أسبوعي';
      case ReportFrequency.monthly:
        return 'شهري';
      case ReportFrequency.unassigned:
        return 'غير مصنف';
    }
  }

  IconData get icon {
    switch (this) {
      case ReportFrequency.all:
        return Icons.apps_rounded;
      case ReportFrequency.daily:
        return Icons.today_rounded;
      case ReportFrequency.weekly:
        return Icons.date_range_rounded;
      case ReportFrequency.monthly:
        return Icons.calendar_month_rounded;
      case ReportFrequency.unassigned:
        return Icons.label_off_outlined;
    }
  }

  Color get color {
    switch (this) {
      case ReportFrequency.all:
        return const Color(0xFF007791);
      case ReportFrequency.daily:
        return const Color(0xFF0288D1);
      case ReportFrequency.weekly:
        return const Color(0xFF7B1FA2);
      case ReportFrequency.monthly:
        return const Color(0xFFE65100);
      case ReportFrequency.unassigned:
        return const Color(0xFF78909C);
    }
  }

  static ReportFrequency fromKey(String? key) {
    switch (key) {
      case 'daily':
        return ReportFrequency.daily;
      case 'weekly':
        return ReportFrequency.weekly;
      case 'monthly':
        return ReportFrequency.monthly;
      case 'all':
        return ReportFrequency.all;
      default:
        return ReportFrequency.unassigned;
    }
  }
}

/// مفاتيح ثابتة لربط كل تقرير بتصنيفه في إدارة الجودة وسلامة الغذاء والتقارير
class ReportFrequencyKeys {
  static const String finalProduct = 'static_final_product';
  static const String rawWater = 'static_raw_water';
  static const String rawMaterial = 'static_raw_material';
  static const String hygiene = 'static_hygiene';

  static String dynamicReport(int reportId) => 'dynamic_$reportId';
}

/// خدمة حفظ وإدارة تصنيف دورية التقارير (يومي / أسبوعي / شهري)
class ReportFrequencyService extends GetxService {
  static ReportFrequencyService get to => Get.find<ReportFrequencyService>();

  static const String _storageKey = 'report_frequencies_v1';

  final RxMap<String, ReportFrequency> frequencies =
      <String, ReportFrequency>{}.obs;
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.trim().isEmpty) return;

      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final loaded = <String, ReportFrequency>{};
        decoded.forEach((key, value) {
          final freq = ReportFrequencyDetails.fromKey(value?.toString());
          if (freq != ReportFrequency.unassigned && freq != ReportFrequency.all) {
            loaded[key] = freq;
          }
        });
        frequencies.assignAll(loaded);
      }
    } catch (e) {
      debugPrint('ReportFrequencyService load error: $e');
    }
  }

  ReportFrequency getFrequency(String reportKey) {
    return frequencies[reportKey] ?? ReportFrequency.unassigned;
  }

  Future<void> setFrequency(
    String reportKey,
    ReportFrequency frequency,
  ) async {
    if (frequency == ReportFrequency.unassigned ||
        frequency == ReportFrequency.all) {
      frequencies.remove(reportKey);
    } else {
      frequencies[reportKey] = frequency;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = frequencies.map((k, v) => MapEntry(k, v.key));
      await prefs.setString(_storageKey, jsonEncode(encoded));
    } catch (e) {
      debugPrint('ReportFrequencyService save error: $e');
    }
  }

  bool matchesFilter(String reportKey, ReportFrequency selectedFilter) {
    if (selectedFilter == ReportFrequency.all) return true;
    return getFrequency(reportKey) == selectedFilter;
  }
}
