/// الفترة الزمنية لتحليل التقارير حسب الوردية
enum ShiftAnalysisPeriod {
  daily,
  weekly,
  monthly,
}

extension ShiftAnalysisPeriodExt on ShiftAnalysisPeriod {
  String get label {
    switch (this) {
      case ShiftAnalysisPeriod.daily:
        return 'يومي';
      case ShiftAnalysisPeriod.weekly:
        return 'أسبوعي';
      case ShiftAnalysisPeriod.monthly:
        return 'شهري';
    }
  }
}

/// سجل تقرير واحد مرفوع ضمن وردية محددة
class ShiftReportEntry {
  final int id;
  final int? reportId; // للتقارير الديناميكية
  final String sourceType; // final_product, raw_water, raw_material, hygiene, dynamic
  final String sourceLabel;
  final String title;
  final int branchId;
  final String branchName;
  final int? shiftId;
  final String shiftName;
  final String createdBy;
  final DateTime createdAt;
  final String approvalStatus;
  final bool? isCompliant;

  const ShiftReportEntry({
    required this.id,
    this.reportId,
    required this.sourceType,
    required this.sourceLabel,
    required this.title,
    required this.branchId,
    required this.branchName,
    this.shiftId,
    required this.shiftName,
    required this.createdBy,
    required this.createdAt,
    required this.approvalStatus,
    this.isCompliant,
  });
}

/// ملخص التزام وردية واحدة بالتقارير خلال الفترة المحددة
class ShiftCommitmentSummary {
  final int? shiftId;
  final String shiftName;
  final String shiftTimeLabel;
  final int totalReports;
  final int approvedCount;
  final int pendingCount;
  final int rejectedCount;
  final Map<String, int> countByType;
  final List<ShiftReportEntry> reports;
  final double sharePercentage;
  final bool isTopCompliant;

  const ShiftCommitmentSummary({
    this.shiftId,
    required this.shiftName,
    this.shiftTimeLabel = '',
    required this.totalReports,
    required this.approvedCount,
    required this.pendingCount,
    required this.rejectedCount,
    required this.countByType,
    required this.reports,
    required this.sharePercentage,
    this.isTopCompliant = false,
  });
}

/// النتيجة الكاملة لتحليل التقارير حسب الوردية لمصنع معين وفترة معينة
class ShiftReportsAnalysisResult {
  final int branchId;
  final String branchName;
  final ShiftAnalysisPeriod period;
  final DateTime startDate;
  final DateTime endDate;
  final int totalReports;
  final List<ShiftCommitmentSummary> shifts;
  final List<ShiftReportEntry> allReports;

  const ShiftReportsAnalysisResult({
    required this.branchId,
    required this.branchName,
    required this.period,
    required this.startDate,
    required this.endDate,
    required this.totalReports,
    required this.shifts,
    required this.allReports,
  });

  ShiftCommitmentSummary? get topShift {
    for (final s in shifts) {
      if (s.isTopCompliant) return s;
    }
    return shifts.isNotEmpty ? shifts.first : null;
  }
}
