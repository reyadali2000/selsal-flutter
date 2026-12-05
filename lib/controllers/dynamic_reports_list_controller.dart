import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import '../models/dynamic_report_models.dart';
import '../services/api/dynamic_reports_api_service.dart';
import '../services/database_helper.dart';

class DynamicReportsListController extends GetxController {
  var isLoading = false.obs;
  var reports = <DynamicReport>[].obs;
  var categories = <DynamicReportCategory>[].obs;

  @override
  void onInit() {
    super.onInit();
    loadData();
  }

  Future<void> loadData() async {
    // 1) العرض الفوري من الكاش المحلي أولاً (Cache-First) للعمل فوراً أوفلاين
    try {
      final cachedCategories = await DatabaseHelper.instance.getCachedDynamicCategories();
      final cachedReports = await DatabaseHelper.instance.getCachedDynamicTemplates();
      if (cachedCategories.isNotEmpty) {
        categories.assignAll(cachedCategories);
      }
      if (cachedReports.isNotEmpty) {
        reports.assignAll(cachedReports);
        isLoading.value = false;
      } else {
        isLoading.value = true;
      }
    } catch (_) {
      isLoading.value = reports.isEmpty;
    }

    // 2) التحديث من السيرفر في الخلفية عند توفر الاتصال
    try {
      final apiService = DynamicReportsApiService.to;
      final fetchedCategories = await apiService.getCategories();
      final fetchedReports = await apiService.getTemplates();
      if (fetchedCategories.isNotEmpty || categories.isEmpty) {
        categories.assignAll(fetchedCategories);
      }
      if (fetchedReports.isNotEmpty || reports.isEmpty) {
        reports.assignAll(fetchedReports);
      }
    } catch (e, stackTrace) {
      debugPrint('DynamicReportsList loadData error: $e\n$stackTrace');
      if (reports.isEmpty) {
        Get.snackbar('خطأ', 'حدث خطأ أثناء تحميل التقارير: $e');
      }
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> deleteReport(int reportId) async {
    isLoading.value = true;
    try {
      await DynamicReportsApiService.to.deleteReport(reportId);
      reports.removeWhere((r) => r.id == reportId);
      await loadData();
      Get.snackbar('نجاح', 'تم حذف التقرير وكافة سجلاته بنجاح');
    } catch (e) {
      Get.snackbar('خطأ', 'حدث خطأ أثناء حذف التقرير: $e');
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> toggleReportActive(DynamicReport report, bool isActive) async {
    try {
      final updatedReport = report.copyWith(
        isActive: isActive,
        updatedAt: DateTime.now(),
      );
      await DynamicReportsApiService.to.updateReport(updatedReport);
      await loadData();
      Get.snackbar('نجاح', isActive ? 'تم تفعيل التقرير' : 'تم تعطيل التقرير');
    } catch (e) {
      Get.snackbar('خطأ', 'حدث خطأ أثناء تعديل حالة التقرير: $e');
    }
  }
}
