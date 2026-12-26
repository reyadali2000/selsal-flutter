import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../constants/approval_status.dart';
import '../models/hygiene_models.dart';
import '../services/database_helper.dart';
import '../services/pdf/arabic_pdf_service.dart';
import '../services/user_signature_service.dart';

class HygieneReportPdfGenerator {
  static Future<int?> _resolveBranchIdByName(String branchName) async {
    final clean = branchName.trim();
    if (clean.isEmpty) return null;
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        'Branches',
        columns: ['id', 'name'],
      );
      for (final row in rows) {
        final name = (row['name'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        if (name == clean || clean.contains(name) || name.contains(clean)) {
          return row['id'] as int?;
        }
      }
    } catch (_) {}
    return null;
  }

  /// توليد بيانات التقرير كـ Uint8List للاستخدام في الطباعة أو المشاركة أو المعاينة
  static Future<Uint8List> generateReportBytes({
    required List<Employee> employees,
    required List<ChecklistItem> criteria,
    required Map<String, bool> complianceMatrix,
    required Map<int, String> correctiveActions,
    required String reportDate,
    String reportTime = '',
    required String supervisorName,
    String branchName = 'مصنع أرتل',
    int? branchId,
    String shiftName = 'الأولى',
    String approvalStatus = 'Approved',
    String? qsApprovedBy,
    DateTime? qsApprovedAt,
    String? qmApprovedBy,
    DateTime? qmApprovedAt,
    String? gmApprovedBy,
    DateTime? gmApprovedAt,
    Uint8List? inspectorSignatureBytes,
    Uint8List? qsSignatureBytes,
    Uint8List? qmSignatureBytes,
    Uint8List? gmSignatureBytes,
    Uint8List? rejectedSignatureBytes,
    String? rejectedBy,
    String? gmDecisionBy,
  }) async {
    // تحميل التوقيعات المعتمدة تلقائياً إذا لم يتم تمريرها
    final sigService = UserSignatureService.instance;
    final int? derivedBranchId =
        (branchId != null && branchId > 0) ? branchId : await _resolveBranchIdByName(branchName);
    inspectorSignatureBytes ??= await sigService.getSignatureBytesForUser(
      branchId: derivedBranchId,
      userName: supervisorName.isNotEmpty ? supervisorName : 'مفتش الجودة',
      userPosition: 'مفتش الجودة / منفذ الفحص',
    );
    if (qsSignatureBytes == null && qsApprovedBy != null && qsApprovedBy.isNotEmpty) {
      qsSignatureBytes = await sigService.getSignatureBytesForUser(
        branchId: derivedBranchId,
        userName: qsApprovedBy,
        userPosition: 'مشرف الجودة',
      );
    }
    if (qmSignatureBytes == null && qmApprovedBy != null && qmApprovedBy.isNotEmpty) {
      qmSignatureBytes = await sigService.getSignatureBytesForUser(
        branchId: derivedBranchId,
        userName: qmApprovedBy,
        userPosition: 'مدير الجودة',
      );
    }
    if (gmSignatureBytes == null && ((gmApprovedBy != null && gmApprovedBy.isNotEmpty) || (gmDecisionBy != null && gmDecisionBy.isNotEmpty))) {
      final effectiveGm = (gmDecisionBy != null && gmDecisionBy.isNotEmpty) ? gmDecisionBy : gmApprovedBy!;
      gmSignatureBytes = await sigService.getSignatureBytesForUser(
        branchId: derivedBranchId,
        userName: effectiveGm,
        userPosition: 'مدير المصنع',
      );
    }
    if (rejectedSignatureBytes == null && ApprovalStatus.isRejectedStatus(approvalStatus)) {
      final rejector = ApprovalStatus.rejectorName(
        rejectedBy: rejectedBy,
        gmDecisionBy: gmDecisionBy,
        status: approvalStatus,
      );
      if (rejector != null && rejector.isNotEmpty) {
        final isGmRej = ApprovalStatus.rejectedByFactoryManager(
          rejectedBy: rejectedBy,
          gmDecisionBy: gmDecisionBy,
          qmApprovedBy: qmApprovedBy,
          status: approvalStatus,
        );
        rejectedSignatureBytes = await sigService.getSignatureBytesForUser(
          branchId: derivedBranchId,
          userName: rejector,
          userPosition: isGmRej ? 'مدير المصنع' : 'مدير الجودة',
        );
      }
    }

    await ArabicPdfService.initialize();

    return ArabicPdfService.generate(
      title: 'قائمة التفتيش على النظافة الشخصية - $reportDate',
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(24),
      header: (context) => pw.Column(
        children: [
          ArabicPdfService.bannerHeader(
            width: PdfPageFormat.a4.landscape.width - 48,
            height: 76,
          ),
          pw.SizedBox(height: 6),
        ],
      ),
      footer: (context) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6),
        child: _buildDocumentFooter(
          reportDate: reportDate,
          approvalStatus: approvalStatus,
        ),
      ),
      build: (context) {
        return [
          ArabicPdfService.badgeTitle('قائمة التفتيش على النظافة الشخصية'),
          pw.SizedBox(height: 10),
          _buildInfoTable(reportDate, supervisorName, branchName: branchName, shiftName: shiftName),
          pw.SizedBox(height: 12),
          ..._buildMainTable(employees, criteria, complianceMatrix, correctiveActions),
          pw.SizedBox(height: 16),
          pw.Spacer(),
          _buildSignaturesTable(
            supervisorName: supervisorName,
            reportDate: reportDate,
            reportTime: reportTime,
            approvalStatus: approvalStatus,
            qsApprovedBy: qsApprovedBy,
            qsApprovedAt: qsApprovedAt,
            qmApprovedBy: qmApprovedBy,
            qmApprovedAt: qmApprovedAt,
            gmApprovedBy: gmApprovedBy,
            gmApprovedAt: gmApprovedAt,
            inspectorSignatureBytes: inspectorSignatureBytes,
            qsSignatureBytes: qsSignatureBytes,
            qmSignatureBytes: qmSignatureBytes,
            gmSignatureBytes: gmSignatureBytes,
            rejectedSignatureBytes: rejectedSignatureBytes,
            rejectedBy: rejectedBy,
            gmDecisionBy: gmDecisionBy,
          ),
        ];
      },
    );
  }

  /// توليد وطباعة التقرير مباشرة
  static Future<void> generateAndPrintReport({
    required List<Employee> employees,
    required List<ChecklistItem> criteria,
    required Map<String, bool> complianceMatrix,
    required Map<int, String> correctiveActions,
    required String reportDate,
    String reportTime = '',
    required String supervisorName,
    String branchName = 'مصنع أرتل',
    int? branchId,
    String shiftName = 'الأولى',
    String approvalStatus = 'Approved',
    String? qsApprovedBy,
    DateTime? qsApprovedAt,
    String? qmApprovedBy,
    DateTime? qmApprovedAt,
    String? gmApprovedBy,
    DateTime? gmApprovedAt,
    Uint8List? inspectorSignatureBytes,
    Uint8List? qsSignatureBytes,
    Uint8List? qmSignatureBytes,
    Uint8List? gmSignatureBytes,
    Uint8List? rejectedSignatureBytes,
    String? rejectedBy,
    String? gmDecisionBy,
  }) async {
    final pdfBytes = await generateReportBytes(
      employees: employees,
      criteria: criteria,
      complianceMatrix: complianceMatrix,
      correctiveActions: correctiveActions,
      reportDate: reportDate,
      reportTime: reportTime,
      supervisorName: supervisorName,
      branchName: branchName,
      branchId: branchId,
      shiftName: shiftName,
      approvalStatus: approvalStatus,
      qsApprovedBy: qsApprovedBy,
      qsApprovedAt: qsApprovedAt,
      qmApprovedBy: qmApprovedBy,
      qmApprovedAt: qmApprovedAt,
      gmApprovedBy: gmApprovedBy,
      gmApprovedAt: gmApprovedAt,
      inspectorSignatureBytes: inspectorSignatureBytes,
      qsSignatureBytes: qsSignatureBytes,
      qmSignatureBytes: qmSignatureBytes,
      gmSignatureBytes: gmSignatureBytes,
      rejectedSignatureBytes: rejectedSignatureBytes,
      rejectedBy: rejectedBy,
      gmDecisionBy: gmDecisionBy,
    );

    await ArabicPdfService.printPdf(pdfBytes);
  }

  static pw.Widget _buildInfoTable(
    String reportDate,
    String supervisorName, {
    String branchName = 'مصنع أرتل',
    String shiftName = 'الأولى',
  }) {
    return pw.Container(
      decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.black, width: 1.0)),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Row(
            children: [
              _infoCell('الشركة (الفرع)', isLabel: true, flex: 2),
              _infoCell(branchName, isLabel: false, flex: 3),
              _infoCell('التاريخ', isLabel: true, flex: 2),
              _infoCell(reportDate, isLabel: false, flex: 3),
            ],
          ),
          pw.Row(
            children: [
              _infoCell('مراقب السلامة الغذائية', isLabel: true, flex: 2),
              _infoCell(supervisorName, isLabel: false, flex: 3),
              _infoCell('الوردية', isLabel: true, flex: 2),
              _infoCell(shiftName, isLabel: false, flex: 3),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _infoCell(String text, {required bool isLabel, required int flex}) {
    return pw.Expanded(
      flex: flex,
      child: pw.Container(
        height: 20,
        decoration: pw.BoxDecoration(
          color: isLabel ? PdfColors.grey300 : PdfColors.white,
          border: pw.Border.all(color: PdfColors.black, width: 0.5),
        ),
        alignment: pw.Alignment.center,
        child: pw.Text(
          text,
          style: isLabel
              ? ArabicPdfService.bold(fontSize: 10)
              : ArabicPdfService.regular(fontSize: 10),
        ),
      ),
    );
  }

  static List<pw.Widget> _buildMainTable(
    List<Employee> employees,
    List<ChecklistItem> criteria,
    Map<String, bool> complianceMatrix,
    Map<int, String> correctiveActions,
  ) {
    return [
      _buildTableHeader(criteria),
      ...employees.map((emp) => _buildEmployeeRow(emp, criteria, complianceMatrix, correctiveActions)),
      for (int i = employees.length; i < 15; i++)
        _buildEmptyRow(criteria),
    ];
  }

  static pw.Widget _buildTableHeader(List<ChecklistItem> criteria) {
    return pw.Row(
      children: [
        _headerCell('اسم الموظف', flex: 3),
        ...criteria.map((c) => _criteriaHeaderCell(c.itemName)),
        _headerCell('إذا اجبت ب لا ما التصرف\nالذي قمت به لتصحيح\nالوضع', flex: 4),
      ],
    );
  }

  static pw.Widget _headerCell(String text, {required int flex}) {
    return pw.Expanded(
      flex: flex,
      child: pw.Container(
        decoration: pw.BoxDecoration(
          color: PdfColors.blue100,
          border: pw.Border.all(color: PdfColors.black, width: 0.5),
        ),
        alignment: pw.Alignment.center,
        padding: const pw.EdgeInsets.all(2),
        child: pw.Text(
          text,
          textAlign: pw.TextAlign.center,
          style: ArabicPdfService.bold(fontSize: 9),
        ),
      ),
    );
  }

  static pw.Widget _criteriaHeaderCell(String text) {
    return pw.Expanded(
      flex: 2,
      child: pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.black, width: 0.5)),
        child: pw.Column(
          mainAxisSize: pw.MainAxisSize.min,
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              color: PdfColors.white,
              padding: const pw.EdgeInsets.all(2),
              alignment: pw.Alignment.center,
              child: pw.Text(
                text,
                textAlign: pw.TextAlign.center,
                style: ArabicPdfService.bold(fontSize: 8),
              ),
            ),
            pw.Row(
              children: [
                pw.Expanded(
                  child: pw.Container(
                    height: 16,
                    decoration: pw.BoxDecoration(
                      color: PdfColors.green50,
                      border: const pw.Border(
                        top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                        left: pw.BorderSide(color: PdfColors.black, width: 0.5),
                      ),
                    ),
                    alignment: pw.Alignment.center,
                    child: pw.Text(
                      'نعم',
                      style: ArabicPdfService.bold(fontSize: 8, color: PdfColors.green),
                    ),
                  ),
                ),
                pw.Expanded(
                  child: pw.Container(
                    height: 16,
                    decoration: pw.BoxDecoration(
                      color: PdfColors.red50,
                      border: const pw.Border(
                        top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                      ),
                    ),
                    alignment: pw.Alignment.center,
                    child: pw.Text(
                      'لا',
                      style: ArabicPdfService.bold(fontSize: 8, color: PdfColors.red),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static pw.Widget _buildEmployeeRow(
    Employee emp,
    List<ChecklistItem> criteria,
    Map<String, bool> complianceMatrix,
    Map<int, String> correctiveActions,
  ) {
    return pw.Row(
      children: [
        _cell(emp.fullName, flex: 3, alignRight: true),
        ...criteria.map((c) {
          String key = '${emp.id}_${c.id}';
          bool isCompliant = complianceMatrix[key] ?? false;
          return _criteriaCheckCell(isCompliant);
        }),
        _cell(correctiveActions[emp.id] ?? '', flex: 4, alignRight: true),
      ],
    );
  }

  static pw.Widget _buildEmptyRow(List<ChecklistItem> criteria) {
    return pw.Row(
      children: [
        _cell('', flex: 3),
        ...criteria.map((_) => _criteriaCheckCellEmpty()),
        _cell('', flex: 4),
      ],
    );
  }

  static pw.Widget _cell(String text, {required int flex, bool alignRight = false}) {
    return pw.Expanded(
      flex: flex,
      child: pw.Container(
        height: 24,
        decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.black, width: 0.5)),
        alignment: alignRight ? pw.Alignment.centerRight : pw.Alignment.center,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4),
        child: pw.Text(
          text,
          style: ArabicPdfService.regular(fontSize: 9),
        ),
      ),
    );
  }

  static pw.Widget _criteriaCheckCell(bool isCompliant) {
    return pw.Expanded(
      flex: 2,
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Container(
              height: 24,
              decoration: pw.BoxDecoration(
                border: const pw.Border(
                  right: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  left: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  bottom: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                ),
              ),
              alignment: pw.Alignment.center,
              child: isCompliant ? _buildCheckmark() : pw.SizedBox(),
            ),
          ),
          pw.Expanded(
            child: pw.Container(
              height: 24,
              decoration: pw.BoxDecoration(
                border: const pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                ),
              ),
              alignment: pw.Alignment.center,
              child: !isCompliant ? _buildCheckmark() : pw.SizedBox(),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _criteriaCheckCellEmpty() {
    return pw.Expanded(
      flex: 2,
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Container(
              height: 24,
              decoration: pw.BoxDecoration(
                border: const pw.Border(
                  right: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  left: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  bottom: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                ),
              ),
            ),
          ),
          pw.Expanded(
            child: pw.Container(
              height: 24,
              decoration: pw.BoxDecoration(
                border: const pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.black, width: 0.5),
                  top: pw.BorderSide(color: PdfColors.black, width: 0.5),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildCheckmark() {
    const String svgCheckmark = '''
      <svg viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="3" stroke-linecap="round" stroke-linejoin="round">
        <polyline points="20 6 9 17 4 12"></polyline>
      </svg>
    ''';
    return pw.SvgImage(svg: svgCheckmark, width: 12, height: 12);
  }

  static pw.Widget _buildSignaturesTable({
    required String supervisorName,
    required String reportDate,
    String reportTime = '',
    required String approvalStatus,
    String? qsApprovedBy,
    DateTime? qsApprovedAt,
    String? qmApprovedBy,
    DateTime? qmApprovedAt,
    String? gmApprovedBy,
    DateTime? gmApprovedAt,
    Uint8List? inspectorSignatureBytes,
    Uint8List? qsSignatureBytes,
    Uint8List? qmSignatureBytes,
    Uint8List? gmSignatureBytes,
    Uint8List? rejectedSignatureBytes,
    String? rejectedBy,
    String? gmDecisionBy,
  }) {
    final isClosed = approvalStatus == 'Closed';
    final isPendingQm = approvalStatus == 'Pending_QM';
    final isApproved = approvalStatus == 'Approved';

    final isQsRejected = ApprovalStatus.rejectedByQualitySupervisor(
      rejectedBy: rejectedBy,
      status: approvalStatus,
    );
    final isQmRejected = ApprovalStatus.rejectedByQualityManager(
      rejectedBy: rejectedBy,
      gmDecisionBy: gmDecisionBy,
      qmApprovedBy: qmApprovedBy,
      status: approvalStatus,
    );

    final bool qsSigned = !isQsRejected && ((qsApprovedBy != null && qsApprovedBy.isNotEmpty) || isPendingQm || isApproved || isClosed || isQmRejected);
    final bool qsIsApproved = qsSigned;
    final bool qsIsRejected = isQsRejected;

    final bool qmSigned = isApproved || isClosed || isQmRejected;
    final bool qmIsApproved = isApproved || isClosed;
    final bool qmIsRejected = isQmRejected;

    final qsName = isQsRejected
        ? (rejectedBy ?? 'مشرف الجودة')
        : (qsApprovedBy ?? (qsSigned ? 'مشرف الجودة' : '________________'));

    final qmName = isQmRejected
        ? (rejectedBy ?? qmApprovedBy ?? 'مدير الجودة')
        : (qmApprovedBy ?? (qmSigned ? 'مدير الجودة' : '________________'));

    final qsDateStr = qsApprovedAt != null
        ? ArabicPdfService.formatArabicDate(qsApprovedAt)
        : (qsIsRejected ? 'مرفوض' : (qsSigned ? 'معتمد' : '  /  / 2026م'));

    final qmDateStr = qmApprovedAt != null
        ? ArabicPdfService.formatArabicDate(qmApprovedAt)
        : (isClosed ? 'معتمد (إغلاق الإجراء)' : (qmSigned ? (qmIsRejected ? 'مرفوض' : 'معتمد') : '  /  / 2026م'));

    String qsStatusText = qsIsApproved ? 'معتمد' : (qsIsRejected ? 'مرفوض' : 'بانتظار الاعتماد');

    String qmStatusText = isClosed
        ? 'معتمد (إغلاق الإجراء التصحيحي)'
        : (qmIsApproved ? 'معتمد' : (qmIsRejected ? 'مرفوض' : 'بانتظار الاعتماد'));

    return pw.Container(
      decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.black, width: 1.0)),
      child: pw.Table(
        border: pw.TableBorder.all(color: PdfColors.black, width: 0.8),
        columnWidths: const {
          0: pw.FlexColumnWidth(1),
          1: pw.FlexColumnWidth(1),
          2: pw.FlexColumnWidth(1),
        },
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFD6E6F5)),
            children: [
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 4),
                child: pw.Text(
                  'اعتماد مدير الجودة',
                  textAlign: pw.TextAlign.center,
                  style: ArabicPdfService.bold(fontSize: 10),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 4),
                child: pw.Text(
                  'اعتماد مشرف الجودة',
                  textAlign: pw.TextAlign.center,
                  style: ArabicPdfService.bold(fontSize: 10),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 4),
                child: pw.Text(
                  'منفذ الفحص (المفتش)',
                  textAlign: pw.TextAlign.center,
                  style: ArabicPdfService.bold(fontSize: 10),
                ),
              ),
            ],
          ),
          pw.TableRow(
            children: [
              _buildSigBox(
                name: qmName,
                statusText: qmStatusText,
                dateText: qmDateStr,
                isApproved: qmIsApproved,
                isRejected: qmIsRejected,
                hasSigned: qmSigned,
                signatureBytes: qmIsRejected ? rejectedSignatureBytes : (qmSigned ? qmSignatureBytes : null),
              ),
              _buildSigBox(
                name: qsName,
                statusText: qsStatusText,
                dateText: qsDateStr,
                isApproved: qsIsApproved,
                isRejected: qsIsRejected,
                hasSigned: qsSigned || qsIsRejected,
                signatureBytes: qsIsRejected ? rejectedSignatureBytes : (qsSigned ? qsSignatureBytes : null),
              ),
              _buildSigBox(
                name: supervisorName,
                statusText: 'مكتمل ومُرسل',
                dateText: reportTime.trim().isNotEmpty
                    ? '$reportDate - $reportTime'
                    : reportDate,
                isApproved: true,
                isRejected: false,
                hasSigned: true,
                signatureBytes: inspectorSignatureBytes,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildSigBox({
    required String name,
    required String statusText,
    required String dateText,
    required bool isApproved,
    bool isRejected = false,
    bool hasSigned = false,
    Uint8List? signatureBytes,
  }) {
    final parsed = ArabicPdfService.splitNameAndRole(name);

    return pw.Padding(
      padding: const pw.EdgeInsets.all(6),
      child: pw.Stack(
        alignment: pw.Alignment.center,
        children: [
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Text('الاسم: ${parsed.name}', style: ArabicPdfService.bold(fontSize: 9)),
              if (parsed.role != null) ...[
                pw.SizedBox(height: 1),
                pw.Text(
                  parsed.role!,
                  style: ArabicPdfService.regular(fontSize: 7.5, color: PdfColors.grey700),
                ),
              ],
              pw.SizedBox(height: 3),
              ArabicPdfService.statusBadge(
                text: statusText,
                isApproved: isApproved,
                isRejected: isRejected,
                fontSize: 8,
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                'التاريخ: $dateText',
                style: ArabicPdfService.regular(fontSize: 8, color: PdfColors.grey700),
              ),
            ],
          ),
          if (signatureBytes != null && hasSigned)
            pw.Positioned.fill(
              child: pw.Opacity(
                opacity: 0.42,
                child: pw.Center(
                  child: pw.Image(
                    pw.MemoryImage(signatureBytes),
                    fit: pw.BoxFit.contain,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static pw.Widget _buildDocumentFooter({
    String reportDate = '',
    String approvalStatus = 'Approved',
  }) {
    final qrPayload = 'SELSAL-QMS|DOC:SELSAL-PRP-WI-01-01|VER:01|ST:$approvalStatus|DT:$reportDate';
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600),
        borderRadius: pw.BorderRadius.circular(3),
      ),
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Padding(
              padding: const pw.EdgeInsets.all(5),
              child: pw.Text(
                'رقم الوثيقة: SELSAL-PRP-WI-01-01',
                style: ArabicPdfService.regular(fontSize: 9),
              ),
            ),
          ),
          pw.Container(width: 1, height: 24, color: PdfColors.grey400),
          pw.Expanded(
            child: pw.Padding(
              padding: const pw.EdgeInsets.all(5),
              child: pw.Text(
                'تاريخ الإصدار: 2026/07/15',
                textAlign: pw.TextAlign.center,
                style: ArabicPdfService.regular(fontSize: 9),
              ),
            ),
          ),
          pw.Container(width: 1, height: 24, color: PdfColors.grey400),
          pw.Expanded(
            child: pw.Padding(
              padding: const pw.EdgeInsets.all(5),
              child: pw.Text(
                'إصدار رقم: 01',
                textAlign: pw.TextAlign.center,
                style: ArabicPdfService.regular(fontSize: 9),
              ),
            ),
          ),
          pw.Container(width: 1, height: 24, color: PdfColors.grey400),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text(
                  'ختم التحقق:',
                  style: ArabicPdfService.regular(fontSize: 7.5, color: PdfColors.grey800),
                ),
                pw.SizedBox(width: 4),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: qrPayload,
                  width: 18,
                  height: 18,
                  drawText: false,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
