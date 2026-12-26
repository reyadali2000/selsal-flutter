import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../models/water_quality_models.dart';
import '../services/database_helper.dart';
import '../services/sync/sync_manager.dart';
import '../services/user_session_service.dart';
import '../services/api/api.dart';

class ReportsController extends GetxController {
  var readings = <WaterQualityLog>[].obs;
  var isLoading = true.obs;

  final TextEditingController searchController = TextEditingController();
  var searchQuery = ''.obs;
  final List<Worker> _workers = [];

  @override
  void onInit() {
    super.onInit();
    loadReadings();

    if (Get.isRegistered<UserSessionService>()) {
      _workers.addAll([
        ever(UserSessionService.to.currentUser, (_) => loadReadings()),
        ever(UserSessionService.to.currentRole, (_) => loadReadings()),
        ever(UserSessionService.to.activeBranchFilter, (_) => loadReadings()),
      ]);
    }
  }

  @override
  void onClose() {
    for (final w in _workers) {
      w.dispose();
    }
    _workers.clear();
    searchController.dispose();
    super.onClose();
  }

  void onSearchChanged(String value) {
    searchQuery.value = value;
  }

  void clearSearch() {
    searchController.clear();
    searchQuery.value = '';
  }

  List<WaterQualityLog> get filteredReadings {
    final q = searchQuery.value.trim().toLowerCase();
    if (q.isEmpty) return readings;
    return readings.where((r) {
      final batch = (r.batchNumber ?? '').toLowerCase();
      final product = (r.productName ?? '').toLowerCase();
      final notes = (r.generalNotes ?? '').toLowerCase();
      final shift = r.shiftId.toString();
      return batch.contains(q) || product.contains(q) || notes.contains(q) || shift.contains(q);
    }).toList();
  }

  Future<void> loadReadings() async {
    final branchId = Get.isRegistered<UserSessionService>()
        ? UserSessionService.to.effectiveBranchFilter
        : null;
    final bool isOnline = !Get.isRegistered<SyncManager>() || SyncManager.to.isOnline.value;

    // 1) في وضع عدم الاتصال: عرض السجلات غير المزامَنة فقط (id < 0) وإخفاء التقارير السابقة
    List<WaterQualityLog> unsyncedLocal = [];
    try {
      final localData = await DatabaseHelper.instance.getAllWaterQualityLogs(branchId: branchId);
      unsyncedLocal = localData.where((l) => (l.id ?? 0) < 0).toList();
      if (!isOnline) {
        readings.assignAll(unsyncedLocal);
        isLoading.value = false;
        return;
      }
      if (localData.isNotEmpty) {
        readings.assignAll(localData);
        isLoading.value = false;
      } else {
        isLoading.value = true;
      }
    } catch (_) {
      isLoading.value = isOnline;
    }

    if (!isOnline) {
      isLoading.value = false;
      return;
    }

    // 2) التحديث من السيرفر في الخلفية مع الحفاظ على السجلات الأوفلاين غير المزامَنة
    try {
      if (Get.isRegistered<WaterQualityApiService>()) {
        final apiLogs = await WaterQualityApiService.to.getLogs(branchId: branchId);
        if (apiLogs.isNotEmpty || readings.isEmpty) {
          final serverList = apiLogs.map((e) => WaterQualityLog.fromMap(e)).toList();
          readings.value = [...unsyncedLocal, ...serverList];
        }
      }
    } catch (e) {
      debugPrint('API loadReadings error: $e');
      if (readings.isEmpty) {
        Get.snackbar('خطأ', 'فشل في تحميل التقارير: $e', snackPosition: SnackPosition.TOP);
      }
    } finally {
      isLoading.value = false;
    }
  }
}
