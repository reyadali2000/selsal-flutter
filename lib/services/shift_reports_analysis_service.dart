import '../models/branch_model.dart';
import '../models/shift_reports_analysis_models.dart';
import 'database_helper.dart';
import 'factory_shifts_service.dart';
import 'user_session_service.dart';
import 'package:get/get.dart';

/// خدمة تجميع وتحليل التقارير المرفوعة (يومي / أسبوعي / شهري) حسب الوردية والمصنع
class ShiftReportsAnalysisService {
  ShiftReportsAnalysisService._();
  static final ShiftReportsAnalysisService instance =
      ShiftReportsAnalysisService._();

  static ({DateTime start, DateTime end}) computeRange(
    ShiftAnalysisPeriod period,
    DateTime anchorDate,
  ) {
    final dayStart = DateTime(anchorDate.year, anchorDate.month, anchorDate.day);
    switch (period) {
      case ShiftAnalysisPeriod.daily:
        return (
          start: dayStart,
          end: DateTime(dayStart.year, dayStart.month, dayStart.day, 23, 59, 59),
        );
      case ShiftAnalysisPeriod.weekly:
        final weekStart = dayStart.subtract(const Duration(days: 6));
        return (
          start: weekStart,
          end: DateTime(dayStart.year, dayStart.month, dayStart.day, 23, 59, 59),
        );
      case ShiftAnalysisPeriod.monthly:
        final monthStart = DateTime(anchorDate.year, anchorDate.month, 1);
        final nextMonth = DateTime(anchorDate.year, anchorDate.month + 1, 1);
        final monthEnd = nextMonth.subtract(const Duration(seconds: 1));
        return (start: monthStart, end: monthEnd);
    }
  }

  Future<ShiftReportsAnalysisResult> analyze({
    required int branchId,
    required ShiftAnalysisPeriod period,
    required DateTime anchorDate,
    int? filterShiftId,
  }) async {
    final session =
        Get.isRegistered<UserSessionService>() ? UserSessionService.to : null;
    final int effectiveBranchId =
        (session != null && session.isBranchRestricted)
            ? (session.assignedBranchId ?? 1)
            : branchId;

    final range = computeRange(period, anchorDate);
    final db = await DatabaseHelper.instance.database;

    // 1. جلب الورديات المعرفة للمصنع
    final List<ShiftModel> configuredShifts = [];
    if (effectiveBranchId > 0) {
      configuredShifts.addAll(
        await FactoryShiftsService.instance.getShiftsForBranch(
          effectiveBranchId,
          activeOnly: true,
        ),
      );
    } else {
      configuredShifts.addAll(
        await FactoryShiftsService.instance.getShiftsForBranch(
          1,
          activeOnly: true,
        ),
      );
      configuredShifts.addAll(
        await FactoryShiftsService.instance.getShiftsForBranch(
          2,
          activeOnly: true,
        ),
      );
    }

    // 2. جلب التقارير من المصادر الخمسة مع عزل الفرع
    final List<ShiftReportEntry> allEntries = [];

    String branchWhere(int targetBranchId) {
      if (targetBranchId <= 0) return '';
      if (targetBranchId == 1) {
        return ' WHERE (branch_id = 1 OR branch_id IS NULL)';
      }
      return ' WHERE branch_id = $targetBranchId';
    }

    final wqWhere = branchWhere(effectiveBranchId);
    final wqRows = await db.rawQuery(
      'SELECT id, branch_id, branch_name, shift_id, shift_name, report_category, batch_number, sample_taker, created_at, approval_status, is_compliant FROM WaterQualityLogs$wqWhere',
    );
    for (final row in wqRows) {
      final createdAt = _parseDate(row['created_at']);
      if (createdAt == null || !_inRange(createdAt, range.start, range.end)) {
        continue;
      }
      final cat = row['report_category']?.toString() ?? '';
      final isFinal = cat == 'Final Product';
      final bId = (row['branch_id'] as int?) ?? 1;
      final batch = row['batch_number']?.toString().trim() ?? '';
      allEntries.add(
        ShiftReportEntry(
          id: row['id'] as int,
          sourceType: isFinal ? 'final_product' : 'raw_water',
          sourceLabel: isFinal ? 'المنتج النهائي' : 'المياه الخام',
          title:
              '${isFinal ? "فحص المنتج النهائي" : "فحص المياه الخام"}${batch.isNotEmpty ? " ($batch)" : ""}',
          branchId: bId,
          branchName:
              row['branch_name']?.toString() ??
              (bId == 2 ? 'مصنع سنحان' : 'مصنع أرتل'),
          shiftId: row['shift_id'] as int?,
          shiftName: _resolveShiftName(
            row['shift_id'] as int?,
            row['shift_name']?.toString(),
            configuredShifts,
            createdAt,
          ),
          createdBy: row['sample_taker']?.toString() ?? 'أخصائي الجودة',
          createdAt: createdAt,
          approvalStatus: row['approval_status']?.toString() ?? 'Pending_QS',
          isCompliant: (row['is_compliant'] == 1 || row['is_compliant'] == true),
        ),
      );
    }

    // المواد الأولية
    try {
      final rmRows = await db.rawQuery(
        'SELECT id, branch_id, branch_name, shift_id, shift_name, annex_title, material_name, batch_number, inspector_name, created_at, approval_status FROM RawMaterialReports$wqWhere',
      );
      for (final row in rmRows) {
        final createdAt = _parseDate(row['created_at']);
        if (createdAt == null || !_inRange(createdAt, range.start, range.end)) {
          continue;
        }
        final bId = (row['branch_id'] as int?) ?? 1;
        final mat = row['material_name']?.toString().trim() ?? '';
        final annex = row['annex_title']?.toString().trim() ?? 'فحص مواد أولية';
        allEntries.add(
          ShiftReportEntry(
            id: row['id'] as int,
            sourceType: 'raw_material',
            sourceLabel: 'المواد الأولية',
            title: mat.isNotEmpty ? '$annex - $mat' : annex,
            branchId: bId,
            branchName:
                row['branch_name']?.toString() ??
                (bId == 2 ? 'مصنع سنحان' : 'مصنع أرتل'),
            shiftId: row['shift_id'] as int?,
            shiftName: _resolveShiftName(
              row['shift_id'] as int?,
              row['shift_name']?.toString(),
              configuredShifts,
              createdAt,
            ),
            createdBy: row['inspector_name']?.toString() ?? 'مفتش الجودة',
            createdAt: createdAt,
            approvalStatus: row['approval_status']?.toString() ?? 'Pending_QS',
          ),
        );
      }
    } catch (_) {}

    // النظافة الشخصية
    try {
      final hygRows = await db.rawQuery(
        'SELECT id, branch_id, branch_name, shift_id, shift_name, supervisor_name, employee_count, created_at, approval_status FROM HygieneReports$wqWhere',
      );
      for (final row in hygRows) {
        final createdAt = _parseDate(row['created_at']);
        if (createdAt == null || !_inRange(createdAt, range.start, range.end)) {
          continue;
        }
        final bId = (row['branch_id'] as int?) ?? 1;
        final empCount = row['employee_count'] ?? 0;
        allEntries.add(
          ShiftReportEntry(
            id: row['id'] as int,
            sourceType: 'hygiene',
            sourceLabel: 'النظافة الشخصية',
            title: 'فحص النظافة الشخصية ($empCount موظف)',
            branchId: bId,
            branchName:
                row['branch_name']?.toString() ??
                (bId == 2 ? 'مصنع سنحان' : 'مصنع أرتل'),
            shiftId: row['shift_id'] as int?,
            shiftName: _resolveShiftName(
              row['shift_id'] as int?,
              row['shift_name']?.toString(),
              configuredShifts,
              createdAt,
            ),
            createdBy: row['supervisor_name']?.toString() ?? 'مفتش الجودة',
            createdAt: createdAt,
            approvalStatus: row['approval_status']?.toString() ?? 'Pending_QS',
          ),
        );
      }
    } catch (_) {}

    // التقارير الديناميكية
    try {
      final drWhere = effectiveBranchId <= 0
          ? ''
          : (effectiveBranchId == 1
              ? ' WHERE (r.branch_id = 1 OR r.branch_id IS NULL)'
              : ' WHERE r.branch_id = $effectiveBranchId');
      final drRows = await db.rawQuery('''
        SELECT r.id, r.report_id, rep.name AS report_name, r.branch_id, r.branch_name,
               r.shift_id, r.shift_name, r.created_by, r.created_at, r.approval_status, r.is_compliant
        FROM dr_records r
        LEFT JOIN dr_reports rep ON r.report_id = rep.id
        $drWhere
      ''');
      for (final row in drRows) {
        final createdAt = _parseDate(row['created_at']);
        if (createdAt == null || !_inRange(createdAt, range.start, range.end)) {
          continue;
        }
        final bId = (row['branch_id'] as int?) ?? 1;
        final repName = row['report_name']?.toString() ?? 'تقرير ديناميكي';
        allEntries.add(
          ShiftReportEntry(
            id: row['id'] as int,
            reportId: row['report_id'] as int?,
            sourceType: 'dynamic',
            sourceLabel: 'ديناميكي',
            title: '$repName #${row['id']}',
            branchId: bId,
            branchName:
                row['branch_name']?.toString() ??
                (bId == 2 ? 'مصنع سنحان' : 'مصنع أرتل'),
            shiftId: row['shift_id'] as int?,
            shiftName: _resolveShiftName(
              row['shift_id'] as int?,
              row['shift_name']?.toString(),
              configuredShifts,
              createdAt,
            ),
            createdBy: row['created_by']?.toString() ?? 'المفتش',
            createdAt: createdAt,
            approvalStatus: row['approval_status']?.toString() ?? 'Pending_QS',
            isCompliant: (row['is_compliant'] == 1 || row['is_compliant'] == true),
          ),
        );
      }
    } catch (_) {}

    // ترتيب من الأحدث إلى الأقدم
    allEntries.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    // تجميع حسب الورديات المعرفة للمصنع
    final Map<String, List<ShiftReportEntry>> groupedByShift = {};
    final Map<String, ShiftModel> shiftMeta = {};

    for (final s in configuredShifts) {
      groupedByShift.putIfAbsent(s.name, () => []);
      shiftMeta[s.name] = s;
    }
    for (final entry in allEntries) {
      groupedByShift.putIfAbsent(entry.shiftName, () => []).add(entry);
    }

    final int totalReportsCount = allEntries.length;
    final List<ShiftCommitmentSummary> rawSummaries = [];

    groupedByShift.forEach((sName, entries) {
      final meta = shiftMeta[sName];
      final countByType = <String, int>{};
      int approved = 0;
      int pending = 0;
      int rejected = 0;

      for (final e in entries) {
        countByType[e.sourceLabel] = (countByType[e.sourceLabel] ?? 0) + 1;
        if (e.approvalStatus == 'Approved' || e.approvalStatus == 'Closed') {
          approved++;
        } else if (e.approvalStatus.contains('Reject')) {
          rejected++;
        } else if (e.approvalStatus != 'Draft') {
          pending++;
        }
      }

      final share = totalReportsCount > 0
          ? (entries.length / totalReportsCount) * 100.0
          : 0.0;

      rawSummaries.add(
        ShiftCommitmentSummary(
          shiftId: meta?.id,
          shiftName: sName,
          shiftTimeLabel: meta?.formattedDisplayTime ?? '',
          totalReports: entries.length,
          approvedCount: approved,
          pendingCount: pending,
          rejectedCount: rejected,
          countByType: countByType,
          reports: entries,
          sharePercentage: share,
        ),
      );
    });

    rawSummaries.sort((a, b) => b.totalReports.compareTo(a.totalReports));
    final int maxCount =
        rawSummaries.isNotEmpty ? rawSummaries.first.totalReports : 0;

    final finalSummaries = rawSummaries
        .map(
          (s) => ShiftCommitmentSummary(
            shiftId: s.shiftId,
            shiftName: s.shiftName,
            shiftTimeLabel: s.shiftTimeLabel,
            totalReports: s.totalReports,
            approvedCount: s.approvedCount,
            pendingCount: s.pendingCount,
            rejectedCount: s.rejectedCount,
            countByType: s.countByType,
            reports: s.reports,
            sharePercentage: s.sharePercentage,
            isTopCompliant: maxCount > 0 && s.totalReports == maxCount,
          ),
        )
        .toList();

    final List<ShiftReportEntry> filteredEntries;
    if (filterShiftId != null) {
      final targetShift = configuredShifts.firstWhereOrNull(
        (s) => s.id == filterShiftId,
      );
      filteredEntries = allEntries.where((e) {
        if (e.shiftId == filterShiftId) return true;
        if (targetShift != null && e.shiftName == targetShift.name) return true;
        return false;
      }).toList();
    } else {
      filteredEntries = allEntries;
    }

    final branchName = effectiveBranchId == 2
        ? 'مصنع سنحان'
        : (effectiveBranchId == 1 ? 'مصنع أرتل' : 'كافة المصانع');

    return ShiftReportsAnalysisResult(
      branchId: effectiveBranchId,
      branchName: branchName,
      period: period,
      startDate: range.start,
      endDate: range.end,
      totalReports: totalReportsCount,
      shifts: finalSummaries,
      allReports: filteredEntries,
    );
  }

  DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString());
  }

  bool _inRange(DateTime dt, DateTime start, DateTime end) {
    return !dt.isBefore(start) && !dt.isAfter(end);
  }

  String _resolveShiftName(
    int? shiftId,
    String? rawShiftName,
    List<ShiftModel> shifts,
    DateTime createdAt,
  ) {
    final trimmed = rawShiftName?.trim() ?? '';
    if (trimmed.isNotEmpty) return trimmed;
    if (shiftId != null) {
      final match = shifts.firstWhereOrNull((s) => s.id == shiftId);
      if (match != null) return match.name;
    }
    return 'غير محددة الوردية';
  }
}
