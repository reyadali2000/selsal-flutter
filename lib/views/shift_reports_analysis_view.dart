import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import '../constants/approval_status.dart';
import '../controllers/dashboard_controller.dart';
import '../models/shift_reports_analysis_models.dart';
import '../services/dashboard_sync_service.dart';
import '../services/shift_reports_analysis_service.dart';
import '../services/user_session_service.dart';
import '../widgets/ds/ds.dart';

/// شاشة التحليل التفصيلي للتقارير (يومي / أسبوعي / شهري) حسب الوردية والمصنع
class ShiftReportsAnalysisView extends StatefulWidget {
  final int initialBranchId;
  final ShiftAnalysisPeriod initialPeriod;

  const ShiftReportsAnalysisView({
    super.key,
    this.initialBranchId = 1,
    this.initialPeriod = ShiftAnalysisPeriod.daily,
  });

  @override
  State<ShiftReportsAnalysisView> createState() =>
      _ShiftReportsAnalysisViewState();
}

class _ShiftReportsAnalysisViewState extends State<ShiftReportsAnalysisView> {
  late int _branchId;
  late ShiftAnalysisPeriod _period;
  DateTime _anchorDate = DateTime.now();
  String? _selectedShiftName; // null = جميع الورديات
  String _selectedTypeFilter = 'all';
  bool _isLoading = true;
  ShiftReportsAnalysisResult? _result;

  @override
  void initState() {
    super.initState();
    final session =
        Get.isRegistered<UserSessionService>() ? UserSessionService.to : null;
    if (session != null && session.isBranchRestricted) {
      _branchId = session.assignedBranchId ?? 1;
    } else {
      _branchId = widget.initialBranchId;
    }
    _period = widget.initialPeriod;
    _loadData(syncFirst: true);
  }

  Future<void> _loadData({bool syncFirst = false}) async {
    if (mounted) setState(() => _isLoading = true);
    try {
      if (syncFirst) {
        await DashboardSyncService.instance
            .syncAllDashboardData(branchId: _branchId > 0 ? _branchId : null)
            .catchError((_) {});
      }
      final res = await ShiftReportsAnalysisService.instance.analyze(
        branchId: _branchId,
        period: _period,
        anchorDate: _anchorDate,
      );
      if (mounted) {
        setState(() {
          _result = res;
          if (_selectedShiftName != null &&
              !res.shifts.any((s) => s.shiftName == _selectedShiftName)) {
            _selectedShiftName = null;
          }
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _shiftAnchor(int direction) {
    setState(() {
      switch (_period) {
        case ShiftAnalysisPeriod.daily:
          _anchorDate = _anchorDate.add(Duration(days: direction));
          break;
        case ShiftAnalysisPeriod.weekly:
          _anchorDate = _anchorDate.add(Duration(days: 7 * direction));
          break;
        case ShiftAnalysisPeriod.monthly:
          _anchorDate = DateTime(
            _anchorDate.year,
            _anchorDate.month + direction,
            1,
          );
          break;
      }
    });
    _loadData();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _anchorDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
      helpText: 'اختر التاريخ',
      cancelText: 'إلغاء',
      confirmText: 'اختيار',
    );
    if (picked != null) {
      setState(() => _anchorDate = picked);
      _loadData();
    }
  }

  String _formatDateRange(ShiftReportsAnalysisResult res) {
    final fmt = DateFormat('yyyy/MM/dd');
    if (res.period == ShiftAnalysisPeriod.daily) {
      return fmt.format(res.startDate);
    }
    return '${fmt.format(res.startDate)} — ${fmt.format(res.endDate)}';
  }

  String _formatDateTime(DateTime dt) {
    final date = DateFormat('yyyy/MM/dd').format(dt);
    final hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
    final minute = dt.minute.toString().padLeft(2, '0');
    final period = dt.hour >= 12 ? 'م' : 'ص';
    return '$date - $hour:$minute $period';
  }

  List<ShiftReportEntry> get _filteredReports {
    final all = _result?.allReports ?? [];
    return all.where((e) {
      if (_selectedShiftName != null && e.shiftName != _selectedShiftName) {
        return false;
      }
      if (_selectedTypeFilter != 'all' && e.sourceType != _selectedTypeFilter) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final session =
        Get.isRegistered<UserSessionService>() ? UserSessionService.to : null;
    final isRestricted = session?.isBranchRestricted ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'تحليل التزام الورديات بالتقارير',
          style: TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _loadData(syncFirst: true),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            children: [
              _buildFiltersPanel(isDark, isRestricted),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : (_result == null
                        ? const Center(
                            child: Text(
                              'تعذر تحميل بيانات التحليل',
                              style: TextStyle(fontFamily: 'Tajawal'),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: () => _loadData(syncFirst: true),
                            child: ListView(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                4,
                                16,
                                40,
                              ),
                              children: [
                                _buildShiftsComparisonSection(_result!, isDark),
                                const SizedBox(height: 18),
                                _buildReportsListSection(_result!, isDark),
                              ],
                            ),
                          )),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFiltersPanel(bool isDark, bool isRestricted) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. اختيار المصنع + الفترة الزمنية
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!isRestricted) ...[
                _branchChip(1, 'مصنع أرتل', isDark),
                _branchChip(2, 'مصنع سنحان', isDark),
                _branchChip(0, 'كافة المصانع', isDark),
                const SizedBox(width: 8),
              ] else ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primaryDark.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.factory_rounded,
                        size: 16,
                        color: AppColors.primaryDark,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _branchId == 2 ? 'مصنع سنحان' : 'مصنع أرتل',
                        style: const TextStyle(
                          fontFamily: 'Tajawal',
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                          color: AppColors.primaryDark,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              ...ShiftAnalysisPeriod.values.map((p) {
                final selected = _period == p;
                return ChoiceChip(
                  label: Text(
                    p.label,
                    style: TextStyle(
                      fontFamily: 'Tajawal',
                      fontWeight:
                          selected ? FontWeight.bold : FontWeight.w500,
                      color: selected ? Colors.white : null,
                    ),
                  ),
                  selected: selected,
                  selectedColor: const Color(0xFF007791),
                  onSelected: (_) {
                    setState(() => _period = p);
                    _loadData();
                  },
                );
              }),
            ],
          ),
          const SizedBox(height: 10),
          // 2. التنقل بين الفترات وعرض النطاق الزمني
          Row(
            children: [
              IconButton(
                tooltip: 'الفترة السابقة',
                onPressed: () => _shiftAnchor(-1),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: InkWell(
                  onTap: _pickDate,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.calendar_today_rounded,
                          size: 15,
                          color: AppColors.primaryDark,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _result != null
                              ? '${_period.label}: ${_formatDateRange(_result!)}'
                              : DateFormat('yyyy/MM/dd').format(_anchorDate),
                          style: const TextStyle(
                            fontFamily: 'Tajawal',
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'الفترة التالية',
                onPressed: () => _shiftAnchor(1),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _branchChip(int id, String label, bool isDark) {
    final selected = _branchId == id;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontFamily: 'Tajawal',
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          color: selected ? Colors.white : null,
        ),
      ),
      selected: selected,
      selectedColor: AppColors.primaryDark,
      onSelected: (_) {
        if (_branchId != id) {
          setState(() {
            _branchId = id;
            _selectedShiftName = null;
          });
          _loadData(syncFirst: true);
        }
      },
    );
  }

  Widget _buildShiftsComparisonSection(
    ShiftReportsAnalysisResult res,
    bool isDark,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.leaderboard_rounded,
              color: AppColors.primaryDark,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'ترتيب التزام الورديات — ${res.branchName} (${res.totalReports} تقرير)',
                style: const TextStyle(
                  fontFamily: 'Tajawal',
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (_selectedShiftName != null)
              TextButton(
                onPressed: () => setState(() => _selectedShiftName = null),
                child: const Text(
                  'عرض كل الورديات',
                  style: TextStyle(fontFamily: 'Tajawal', fontSize: 12),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (res.shifts.isEmpty)
          AppPanel(
            child: const Center(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'لا توجد ورديات أو تقارير مسجلة في هذه الفترة.',
                  style: TextStyle(fontFamily: 'Tajawal'),
                ),
              ),
            ),
          )
        else
          ...res.shifts.map((shift) {
            final isSelected = _selectedShiftName == shift.shiftName;
            final accent = shift.isTopCompliant
                ? Colors.green.shade700
                : const Color(0xFF007791);
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                onTap: () {
                  setState(() {
                    _selectedShiftName =
                        isSelected ? null : shift.shiftName;
                  });
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: isDark ? AppColors.darkSurface : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isSelected
                          ? accent
                          : (shift.isTopCompliant
                              ? Colors.green.shade400
                              : (isDark
                                  ? AppColors.darkBorder
                                  : Colors.grey.shade200)),
                      width: isSelected ? 2 : 1.2,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            shift.isTopCompliant
                                ? Icons.emoji_events_rounded
                                : Icons.schedule_rounded,
                            color: accent,
                            size: 22,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        shift.shiftName,
                                        style: const TextStyle(
                                          fontFamily: 'Tajawal',
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    if (shift.isTopCompliant) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.green.shade50,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: Colors.green.shade300,
                                          ),
                                        ),
                                        child: Text(
                                          'الوردية الأكثر التزاماً',
                                          style: TextStyle(
                                            fontFamily: 'Tajawal',
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.green.shade800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                if (shift.shiftTimeLabel.isNotEmpty)
                                  Text(
                                    shift.shiftTimeLabel,
                                    style: TextStyle(
                                      fontFamily: 'Tajawal',
                                      fontSize: 11.5,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${shift.totalReports} تقرير (${shift.sharePercentage.toStringAsFixed(0)}%)',
                              style: TextStyle(
                                fontFamily: 'Tajawal',
                                fontWeight: FontWeight.bold,
                                fontSize: 12.5,
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: (shift.sharePercentage / 100.0).clamp(0.0, 1.0),
                          minHeight: 7,
                          backgroundColor: Colors.grey.withValues(alpha: 0.15),
                          valueColor: AlwaysStoppedAnimation<Color>(accent),
                        ),
                      ),
                      if (shift.countByType.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: shift.countByType.entries.map((e) {
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.06)
                                    : Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${e.key}: ${e.value}',
                                style: const TextStyle(
                                  fontFamily: 'Tajawal',
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildReportsListSection(
    ShiftReportsAnalysisResult res,
    bool isDark,
  ) {
    final entries = _filteredReports;
    final typeFilters = <Map<String, String>>[
      {'key': 'all', 'label': 'الكل'},
      {'key': 'final_product', 'label': 'المنتج النهائي'},
      {'key': 'raw_water', 'label': 'المياه الخام'},
      {'key': 'raw_material', 'label': 'المواد الأولية'},
      {'key': 'hygiene', 'label': 'النظافة الشخصية'},
      {'key': 'dynamic', 'label': 'الديناميكية'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.list_alt_rounded,
              color: AppColors.primaryDark,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _selectedShiftName != null
                    ? 'التقارير المرفوعة في "$_selectedShiftName" (${entries.length})'
                    : 'كافة التقارير المرفوعة (${entries.length})',
                style: const TextStyle(
                  fontFamily: 'Tajawal',
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: typeFilters.map((f) {
              final selected = _selectedTypeFilter == f['key'];
              return Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(
                  label: Text(
                    f['label']!,
                    style: TextStyle(
                      fontFamily: 'Tajawal',
                      fontSize: 12,
                      fontWeight:
                          selected ? FontWeight.bold : FontWeight.normal,
                      color: selected ? Colors.white : null,
                    ),
                  ),
                  selected: selected,
                  selectedColor: AppColors.primaryDark,
                  onSelected: (_) =>
                      setState(() => _selectedTypeFilter = f['key']!),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 10),
        if (entries.isEmpty)
          AppPanel(
            child: const Center(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'لا توجد تقارير مرفوعة مطابقة للفلتر المحدد.',
                  style: TextStyle(fontFamily: 'Tajawal'),
                ),
              ),
            ),
          )
        else
          ...entries.map((entry) => _buildEntryTile(entry, isDark)),
      ],
    );
  }

  Widget _buildEntryTile(ShiftReportEntry entry, bool isDark) {
    final statusColor = ApprovalStatus.color(entry.approvalStatus);
    final statusLabel = ApprovalStatus.label(entry.approvalStatus);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: AppColors.primaryDark.withValues(alpha: 0.12),
          child: const Icon(
            Icons.description_outlined,
            color: AppColors.primaryDark,
            size: 20,
          ),
        ),
        title: Text(
          entry.title,
          style: const TextStyle(
            fontFamily: 'Tajawal',
            fontWeight: FontWeight.bold,
            fontSize: 13.5,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '${entry.sourceLabel} • ${entry.shiftName} • ${entry.createdBy}\n${_formatDateTime(entry.createdAt)}',
            style: TextStyle(
              fontFamily: 'Tajawal',
              fontSize: 11.5,
              color: isDark ? Colors.white70 : Colors.grey.shade700,
              height: 1.4,
            ),
          ),
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: statusColor.withValues(alpha: 0.35)),
          ),
          child: Text(
            statusLabel,
            style: TextStyle(
              fontFamily: 'Tajawal',
              fontSize: 10.5,
              fontWeight: FontWeight.bold,
              color: statusColor,
            ),
          ),
        ),
        onTap: () {
          if (!Get.isRegistered<DashboardController>()) return;
          final itemType = switch (entry.sourceType) {
            'dynamic' => 'dynamic',
            'hygiene' => 'hygiene',
            'raw_material' => 'raw_material',
            _ => 'water',
          };
          final category = switch (entry.sourceType) {
            'final_product' => 'Final Product',
            'raw_water' => 'Raw Water',
            'raw_material' => 'Raw Material',
            _ => null,
          };
          Get.find<DashboardController>().openPendingItem({
            'id': entry.id,
            'report_id': entry.reportId,
            'type': itemType,
            'category': category,
            'branch_id': entry.branchId,
          });
        },
      ),
    );
  }
}
