import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../constants/app_colors.dart';
import '../services/report_frequency_service.dart';
import '../services/user_session_service.dart';

/// عنصر تقرير مبسط لتمريره إلى نافذة إدارة التصنيفات الجماعية
class ReportFrequencyTargetItem {
  final String key;
  final String title;
  final IconData icon;
  final Color color;

  const ReportFrequencyTargetItem({
    required this.key,
    required this.title,
    required this.icon,
    required this.color,
  });
}

/// شريط فلترة التقارير حسب الدورية (الكل / يومي / أسبوعي / شهري / غير مصنف)
/// مع زر لإدارة التصنيفات يظهر فقط لمن يملك صلاحية [SystemPermissions.manageReportFrequencies]
class ReportFrequencyFilterBar extends StatelessWidget {
  final ReportFrequency selectedFrequency;
  final ValueChanged<ReportFrequency> onChanged;
  final List<String> allItemKeys;
  final List<ReportFrequencyTargetItem> manageableItems;
  final EdgeInsetsGeometry padding;

  const ReportFrequencyFilterBar({
    super.key,
    required this.selectedFrequency,
    required this.onChanged,
    required this.allItemKeys,
    this.manageableItems = const [],
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    final freqService = ReportFrequencyService.to;
    final canManage =
        Get.isRegistered<UserSessionService>() &&
        UserSessionService.to.canManageReportFrequencies;

    return Obx(() {
      // الاشتراك في تغييرات الخريطة لتحديث العدادات فور تعديل أي تصنيف
      freqService.frequencies.length;

      final counts = <ReportFrequency, int>{
        ReportFrequency.all: allItemKeys.length,
        ReportFrequency.daily: 0,
        ReportFrequency.weekly: 0,
        ReportFrequency.monthly: 0,
        ReportFrequency.unassigned: 0,
      };
      for (final key in allItemKeys) {
        final f = freqService.getFrequency(key);
        counts[f] = (counts[f] ?? 0) + 1;
      }

      final options = <ReportFrequency>[
        ReportFrequency.all,
        ReportFrequency.daily,
        ReportFrequency.weekly,
        ReportFrequency.monthly,
        if ((counts[ReportFrequency.unassigned] ?? 0) > 0)
          ReportFrequency.unassigned,
      ];

      final isDark = Theme.of(context).brightness == Brightness.dark;

      return Padding(
        padding: padding,
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: options.map((freq) {
                    final isSelected = selectedFrequency == freq;
                    final count = counts[freq] ?? 0;
                    final chipColor = freq.color;

                    return Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: InkWell(
                        onTap: () => onChanged(freq),
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? chipColor
                                : (isDark
                                      ? Colors.white.withValues(alpha: 0.06)
                                      : Colors.white),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? chipColor
                                  : (isDark
                                        ? Colors.white.withValues(alpha: 0.14)
                                        : Colors.grey.withValues(alpha: 0.25)),
                            ),
                            boxShadow: isSelected
                                ? [
                                    BoxShadow(
                                      color: chipColor.withValues(alpha: 0.25),
                                      blurRadius: 6,
                                      offset: const Offset(0, 2),
                                    ),
                                  ]
                                : null,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                freq.icon,
                                size: 15,
                                color: isSelected ? Colors.white : chipColor,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                freq.label,
                                style: TextStyle(
                                  fontFamily: 'Tajawal',
                                  fontSize: 12.5,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w600,
                                  color: isSelected
                                      ? Colors.white
                                      : (isDark
                                            ? Colors.white70
                                            : Colors.black87),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? Colors.white.withValues(alpha: 0.24)
                                      : chipColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '$count',
                                  style: TextStyle(
                                    fontFamily: 'Tajawal',
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: isSelected
                                        ? Colors.white
                                        : chipColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
            if (canManage && manageableItems.isNotEmpty) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: 'تعيين تصنيف التقارير (يومي / أسبوعي / شهري)',
                child: InkWell(
                  onTap: () => showReportFrequencyManagerDialog(
                    context: context,
                    items: manageableItems,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryDark.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AppColors.primaryDark.withValues(alpha: 0.3),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.tune_rounded,
                          size: 16,
                          color: AppColors.primaryDark,
                        ),
                        SizedBox(width: 5),
                        Text(
                          'تصنيف',
                          style: TextStyle(
                            fontFamily: 'Tajawal',
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppColors.primaryDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    });
  }
}

/// شارة تصنيف الدورية على بطاقة التقرير
/// تتيح التعديل السريع بالضغط عليها لمن يملك الصلاحية فقط
class ReportFrequencyBadge extends StatelessWidget {
  final String reportKey;
  final String reportTitle;

  const ReportFrequencyBadge({
    super.key,
    required this.reportKey,
    required this.reportTitle,
  });

  @override
  Widget build(BuildContext context) {
    final freqService = ReportFrequencyService.to;
    final canManage =
        Get.isRegistered<UserSessionService>() &&
        UserSessionService.to.canManageReportFrequencies;

    return Obx(() {
      final freq = freqService.getFrequency(reportKey);
      if (freq == ReportFrequency.unassigned && !canManage) {
        return const SizedBox.shrink();
      }

      final color = freq.color;
      final label = freq == ReportFrequency.unassigned
          ? 'تحديد الدورية'
          : freq.label;

      final badge = Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(freq.icon, size: 12, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontFamily: 'Tajawal',
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            if (canManage) ...[
              const SizedBox(width: 3),
              Icon(Icons.edit_rounded, size: 10, color: color),
            ],
          ],
        ),
      );

      if (!canManage) return badge;

      return PopupMenuButton<ReportFrequency>(
        tooltip: 'تغيير تصنيف "$reportTitle"',
        onSelected: (selected) => freqService.setFrequency(reportKey, selected),
        itemBuilder: (ctx) => [
          _buildMenuItem(ReportFrequency.daily, freq),
          _buildMenuItem(ReportFrequency.weekly, freq),
          _buildMenuItem(ReportFrequency.monthly, freq),
          const PopupMenuDivider(),
          _buildMenuItem(ReportFrequency.unassigned, freq),
        ],
        child: badge,
      );
    });
  }

  PopupMenuItem<ReportFrequency> _buildMenuItem(
    ReportFrequency option,
    ReportFrequency current,
  ) {
    final isSelected = option == current;
    final text = option == ReportFrequency.unassigned
        ? 'بدون تصنيف'
        : option.label;
    return PopupMenuItem<ReportFrequency>(
      value: option,
      child: Row(
        children: [
          Icon(option.icon, size: 17, color: option.color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontFamily: 'Tajawal',
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          if (isSelected)
            Icon(Icons.check_rounded, size: 17, color: option.color),
        ],
      ),
    );
  }
}

/// نافذة لإدارة وتعيين تصنيف جميع التقارير الظاهرة دفعة واحدة
Future<void> showReportFrequencyManagerDialog({
  required BuildContext context,
  required List<ReportFrequencyTargetItem> items,
}) {
  final freqService = ReportFrequencyService.to;

  return showDialog<void>(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.schedule_rounded, color: AppColors.primaryDark),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'تصنيف دورية التقارير',
                style: TextStyle(
                  fontFamily: 'Tajawal',
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 520,
          height: 420,
          child: Obx(() {
            freqService.frequencies.length;
            return ListView.separated(
              itemCount: items.length,
              separatorBuilder: (_, __) => const Divider(height: 12),
              itemBuilder: (_, index) {
                final item = items[index];
                final current = freqService.getFrequency(item.key);
                return Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: item.color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(item.icon, size: 18, color: item.color),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        item.title,
                        style: const TextStyle(
                          fontFamily: 'Tajawal',
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Wrap(
                      spacing: 4,
                      children: [
                        _dialogFreqChip(
                          item.key,
                          ReportFrequency.daily,
                          current,
                          freqService,
                        ),
                        _dialogFreqChip(
                          item.key,
                          ReportFrequency.weekly,
                          current,
                          freqService,
                        ),
                        _dialogFreqChip(
                          item.key,
                          ReportFrequency.monthly,
                          current,
                          freqService,
                        ),
                        _dialogFreqChip(
                          item.key,
                          ReportFrequency.unassigned,
                          current,
                          freqService,
                          customLabel: 'مسح',
                        ),
                      ],
                    ),
                  ],
                );
              },
            );
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'إغلاق',
              style: TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.bold),
            ),
          ),
        ],
      );
    },
  );
}

Widget _dialogFreqChip(
  String reportKey,
  ReportFrequency option,
  ReportFrequency current,
  ReportFrequencyService freqService, {
  String? customLabel,
}) {
  final isSelected = option == current;
  return InkWell(
    onTap: () => freqService.setFrequency(reportKey, option),
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: isSelected ? option.color : option.color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isSelected
              ? option.color
              : option.color.withValues(alpha: 0.28),
        ),
      ),
      child: Text(
        customLabel ?? option.label,
        style: TextStyle(
          fontFamily: 'Tajawal',
          fontSize: 11.5,
          fontWeight: FontWeight.bold,
          color: isSelected ? Colors.white : option.color,
        ),
      ),
    ),
  );
}
