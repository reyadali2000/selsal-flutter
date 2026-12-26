import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api/api_client.dart';
import '../api/dynamic_reports_api_service.dart';
import '../dashboard_sync_service.dart';
import '../database_helper.dart';
import '../notification_service.dart';
import '../user_session_service.dart';
import 'sync_queue.dart';

/// مدير المزامنة المركزي (Sync Manager)
///
/// يوفّر طبقة "المزامنة اللحظية" بين التطبيق وخادم الـ API (الذي يتصل
/// بـ SQL Server) عبر ثلاث مسؤوليات:
///
/// 1. **مراقبة الاتصال**: تتبّع حالة الشبكة (online/offline) بشكل تفاعلي.
/// 2. **التحديث الدوري للقراءة (polling)**: يستدعي دورياً دوال التحديث
///    المسجّلة من الشاشات النشطة كل [pollInterval] — مما يجعل الواجهة
///    تتحدث فوراً عند تغيّر البيانات على السيرفر (المزامنة اللحظية).
/// 3. **طرد طابور الكتابة (outbox)**: إعادة إرسال عمليات الكتابة
///    المعلّقة تلقائياً عند عودة الاتصال.
///
/// كما يدير العلامات المائية (watermarks) لكل وحدة لدعم المزامنة
/// التزايدية (delta sync) عند توفّرها لاحقاً في الـ API.
class SyncManager extends GetxService {
  bool _isFlushingOutbox = false;
  Completer<void>? _flushLock;
  Timer? _connectivityDebounceTimer;
  static SyncManager get to => Get.find<SyncManager>();

  // ===== حالة تفاعلية للاستخدام في الواجهة =====
  final isOnline = true.obs;
  final isSyncing = false.obs;
  final pendingCount = 0.obs;
  final lastSyncAt = Rx<DateTime?>(null);

  /// فترة التحديث الدوري. يمكن جعلها قابلة للتعديل من الإعدادات لاحقاً.
  static const Duration pollInterval = Duration(seconds: 60);

  final Connectivity _connectivity = Connectivity();
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  /// دوال التحديث المسجّلة من الشاشات/الـ controllers.
  /// المفتاح معرّف فريد لكل شاشة (مثل 'dynamic_record_12').
  final Map<String, Future<void> Function()> _refreshers = {};
  bool _refreshInProgress = false;

  @override
  void onInit() {
    super.onInit();
    SyncQueue.instance.recoverStuckProcessing();
    _initConnectivity();
    _startPolling();
    _restoreLastSyncAt();
  }

  /// تسجيل دالة تحديث شاشة/وحدة لتُستدعى دورياً عند توفّر الاتصال.
  /// استخدم [unregisterRefresher] عند إغلاق الشاشة لتجنّب التسريبات.
  void registerRefresher(String key, Future<void> Function() refresher) {
    _refreshers[key] = refresher;
  }

  void unregisterRefresher(String key) {
    _refreshers.remove(key);
  }

  // ===== العلامات المائية (watermarks) للمزامنة التزايدية =====

  /// حفظ علامة زمنية لآخر مزامنة ناجحة لوحدة معينة (لدعم delta sync).
  Future<void> setModuleWatermark(String module, DateTime ts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sync_watermark_$module', ts.toIso8601String());
  }

  Future<DateTime?> getModuleWatermark(String module) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('sync_watermark_$module');
    return raw != null ? DateTime.tryParse(raw) : null;
  }

  // ===== مراقبة الاتصال =====

  Future<void> _initConnectivity() async {
    try {
      final result = await _connectivity.checkConnectivity();
      _applyConnectivity(result);
    } catch (e) {
      debugPrint('SyncManager: تعذّر قراءة حالة الاتصال الأولية: $e');
    }

    _connectivitySub = _connectivity.onConnectivityChanged.listen((result) {
      final wasOnline = isOnline.value;
      _applyConnectivity(result);
      // عند عودة الاتصال فقط → طرد الطابور وتحديث كل شيء فوراً
      if (!wasOnline && isOnline.value) {
        onConnectivityRestored();
      }
    });
  }

  void _applyConnectivity(List<ConnectivityResult> result) {
    isOnline.value = result.any((r) => r != ConnectivityResult.none);
  }

  /// تُستدعى عند عودة الشبكة: تطرد طابور الكتابة ثم تحدّث الشاشات.
  /// تُستدعى عند عودة الشبكة: طرد الطابور وتحديث الشاشات مع Debounce لمنع التكرار
  void onConnectivityRestored() {
    _connectivityDebounceTimer?.cancel();
    _connectivityDebounceTimer = Timer(const Duration(milliseconds: 1500), () async {
      await flushOutbox();
      await refreshAll();
      if (Get.isRegistered<DynamicReportsApiService>()) {
        await DynamicReportsApiService.to.prefetchAllTemplates(force: true);
      }
    });
  }

  // ===== التحديث الدوري (المزامنة اللحظية للقراءة) =====

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(pollInterval, (_) => _tick());
  }

  Future<void> _tick() async {
    if (!isOnline.value || _refreshInProgress) return;

    // 1) تحديث الشاشات النشطة
    await refreshAll();

    // 2) طرد طابور الكتابة إن وُجدت عمليات معلّقة فعلياً
    //    (نقرأ العدد من قاعدة البيانات لأن writeQueued قد يضيف
    //     عناصر دون تحديث العداد التفاعلي مباشرة)
    final actualPending = await SyncQueue.instance.pendingCount();
    if (actualPending > 0) {
      pendingCount.value = actualPending;
      await flushOutbox();
    }
  }

  /// يستدعي دوال التحديث المسجّلة بالتوازي مع عزل الأخطاء عن بعضها.
  Future<void> refreshAll() async {
    if (_refreshInProgress || _refreshers.isEmpty) return;

    _refreshInProgress = true;
    isSyncing.value = true;
    try {
      await Future.wait([
        ..._refreshers.values.map((fn) => fn().catchError((Object e) {
              debugPrint('SyncManager: خطأ أثناء التحديث الدوري: $e');
            })),
        if (Get.isRegistered<DynamicReportsApiService>())
          DynamicReportsApiService.to.prefetchAllTemplates().catchError((Object e) {
            debugPrint('SyncManager: خطأ أثناء مزامنة القوالب: $e');
          }),
      ]);
      lastSyncAt.value = DateTime.now();
      await _persistLastSyncAt();
    } finally {
      isSyncing.value = false;
      _refreshInProgress = false;
    }
  }

  // ===== طرد طابور الكتابة (outbox flush) =====

  /// فحص سريع خلال ثانيتين للتأكد من إمكانية الوصول الفعلي لخادم الـ API قبل طرد الطابور
  Future<bool> _isServerReachable() async {
    try {
      final uri = Uri.parse(ApiClient.to.baseUrl);
      final host = uri.host;
      if (host.isEmpty) return false;
      final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 2),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> flushOutbox() async {
    if (_flushLock != null) {
      await _flushLock!.future;
      return;
    }
    if (_isFlushingOutbox) return;
    _flushLock = Completer<void>();
    _isFlushingOutbox = true;
    try {
      final currentPending = await SyncQueue.instance.pendingCount();
      pendingCount.value = currentPending;
      if (currentPending == 0) return;

      // لا نرفع الطابور بدون جلسة مصادق عليها حتى لا نفقد العمليات بسبب 401 أو تُرفع بتوكن خاطئ
      if (!ApiClient.to.isAuthenticated ||
          !Get.isRegistered<UserSessionService>() ||
          !UserSessionService.to.isLoggedIn.value) {
        return;
      }
      final activeUserId = UserSessionService.to.currentUser.value?.id;
      if (activeUserId == null || activeUserId <= 0) return;

      // لا نحاول طرد الطابور إلا إذا كان السيرفر قابلاً للوصول فعلياً
      final reachable = await _isServerReachable();
      if (!reachable) return;

      final pending = await SyncQueue.instance.claimPending(
        limit: 20,
        ownerUserId: activeUserId,
      );
      if (pending.isEmpty) {
        pendingCount.value = await SyncQueue.instance.pendingCount();
        return;
      }

      isSyncing.value = true;
      bool anySucceeded = false;
      for (final row in pending) {
        final id = row['id'] as int;
        final method = row['method'] as String;
        final endpoint = row['endpoint'] as String;
        final bodyJson = row['body_json'] as String?;

        dynamic body;
        if (bodyJson != null && bodyJson.isNotEmpty) {
          try {
            body = jsonDecode(bodyJson);
          } catch (_) {}
        }

        final response = await ApiClient.to.replay(method, endpoint, body: body);
        if (response.isSuccess) {
          anySucceeded = true;
          final clientUuid = (body is Map && body['client_uuid'] != null)
              ? body['client_uuid'].toString()
              : null;
          await SyncQueue.instance.markDone(id, clientUuid: clientUuid);

          // إذا كان الطلب لسجل أو تقرير محلي مؤقت (معرفه سالب)،
          // نقوم بتحديث السجل وقيمه محلياً بالمعرف الجديد المسلم من السيرفر وتحديث الطابور
          final entityType = row['entity_type'] as String?;
          final entityId = row['entity_id'] as int?;
          if (entityId != null && entityId < 0) {
            int newServerId = 0;
            if (response.data is int) {
              newServerId = response.data as int;
            } else if (response.data is String) {
              newServerId = int.tryParse(response.data.toString()) ?? 0;
            } else if (response.data is Map) {
              final val = (response.data as Map)['id'] ?? (response.data as Map)['data'];
              if (val is int) newServerId = val;
              if (val is String) newServerId = int.tryParse(val.toString()) ?? 0;
            }
            if (newServerId > 0) {
              if (entityType == 'dr_record') {
                await DatabaseHelper.instance.updateDynamicReportRecordId(
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                await SyncQueue.instance.remapEntityId(
                  entityType: 'dr_record',
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );

                // إرسال إشعار الاعتماد للمشرف أو المدير بعد اكتمال المزامنة بنجاح
                if (Get.isRegistered<NotificationService>() && body is Map) {
                  final status = body['approval_status']?.toString();
                  if (status != null && status != 'Draft' && status != 'Approved') {
                    final isThreeLevel = status == 'Pending_QS';
                    final targetRole = isThreeLevel ? 'QualitySupervisor' : 'QualityManager';
                    final pendingLabel = isThreeLevel ? 'اعتماد مشرف الجودة' : 'اعتماد مدير الجودة';
                    final creator = body['created_by']?.toString() ?? 'المفتش';
                    final branchId = body['branch_id'] as int? ?? 1;
                    try {
                      await NotificationService.to.sendNotification(
                        title: 'تقرير ديناميكي بانتظار $pendingLabel',
                        body: 'تمت مزامنة تقرير سجل (#$newServerId) من قِبل ($creator) وهو بانتظار الاعتماد.',
                        reportId: newServerId,
                        reportCategory: 'Dynamic Report',
                        targetRole: targetRole,
                        branchId: branchId,
                      );
                    } catch (_) {}
                  }
                }
              } else if (entityType == 'water_quality_log') {
                await DatabaseHelper.instance.updateWaterQualityLogId(
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                await SyncQueue.instance.remapEntityId(
                  entityType: 'water_quality_status',
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                if (Get.isRegistered<NotificationService>() && body is Map) {
                  final logMap = body['log'] is Map ? Map<String, dynamic>.from(body['log']) : const <String, dynamic>{};
                  final status = logMap['approval_status']?.toString() ?? 'Pending_QS';
                  if (status != 'Draft' && status != 'Approved') {
                    final category = logMap['report_category']?.toString() ?? 'Water Quality';
                    final batch = logMap['batch_number']?.toString() ?? '';
                    final branchId = logMap['branch_id'] as int?;
                    try {
                      await NotificationService.to.sendNotification(
                        title: category == 'Final Product'
                            ? 'تقرير فحص منتج نهائي جديد'
                            : 'تقرير فحص مياه خام بانتظار الاعتماد',
                        body: 'تمت مزامنة تقرير ($batch) رقم (#$newServerId) وهو بانتظار اعتماد مشرف الجودة.',
                        reportId: newServerId,
                        reportCategory: category,
                        targetRole: 'QualitySupervisor',
                        branchId: branchId,
                      );
                    } catch (_) {}
                  }
                }
              } else if (entityType == 'hygiene_report') {
                await DatabaseHelper.instance.updateHygieneReportId(
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                await SyncQueue.instance.remapEntityId(
                  entityType: 'hygiene_status',
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                if (Get.isRegistered<NotificationService>() && body is Map) {
                  final status = body['approvalStatus']?.toString() ?? body['approval_status']?.toString() ?? 'Pending_QS';
                  if (status != 'Draft' && status != 'Approved') {
                    final branchId = body['branchId'] as int? ?? body['branch_id'] as int?;
                    try {
                      await NotificationService.to.sendNotification(
                        title: 'تقرير نظافة شخصية جديد',
                        body: 'تمت مزامنة تقرير النظافة الشخصية رقم (#$newServerId) وهو بانتظار اعتماد مشرف الجودة.',
                        reportId: newServerId,
                        reportCategory: 'Hygiene',
                        targetRole: 'QualitySupervisor',
                        branchId: branchId,
                      );
                    } catch (_) {}
                  }
                }
              } else if (entityType == 'raw_materials_report' || entityType == 'raw_material_report') {
                await DatabaseHelper.instance.updateRawMaterialReportId(
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                await SyncQueue.instance.remapEntityId(
                  entityType: 'raw_materials_status',
                  oldLocalId: entityId,
                  newServerId: newServerId,
                );
                if (Get.isRegistered<NotificationService>() && body is Map) {
                  final repMap = body['report'] is Map ? Map<String, dynamic>.from(body['report']) : const <String, dynamic>{};
                  final status = repMap['approval_status']?.toString() ?? 'Pending_QS';
                  if (status != 'Draft' && status != 'Approved') {
                    final batch = repMap['batch_number']?.toString() ?? '';
                    final branchId = repMap['branch_id'] as int?;
                    try {
                      await NotificationService.to.sendNotification(
                        title: 'تقرير فحص مادة خام جديد',
                        body: 'تمت مزامنة تقرير فحص مادة خام ($batch) رقم (#$newServerId) وهو بانتظار اعتماد مشرف الجودة.',
                        reportId: newServerId,
                        reportCategory: 'Raw Material',
                        targetRole: 'QualitySupervisor',
                        branchId: branchId,
                      );
                    } catch (_) {}
                  }
                }
              }
            }
          }
        } else {
          // عند انتهاء صلاحية الجلسة (401)، نعيد العملية إلى pending ونوقف طرد الطابور مؤقتاً
          if (response.statusCode == 401) {
            await SyncQueue.instance.markFailed(
              id,
              response.message,
              isNetworkError: true,
              isTimeout: false,
            );
            break;
          }
          await SyncQueue.instance.markFailed(
            id,
            response.message,
            isNetworkError: response.isNetworkError,
            isTimeout: response.isTimeout,
          );
        }
      }

      if (anySucceeded) {
        await DashboardSyncService.instance.syncAllDashboardData(force: true);
        Future.microtask(() => refreshAll());
      }

      // تنظيف دوري لطابور المزامنة فقط (دون مسح الكاش المحلي للتقارير المتزامنة)
      await SyncQueue.instance.purgeOldEntries();
    } catch (e) {
      debugPrint('SyncManager: خطأ أثناء طرد طابور المزامنة: $e');
    } finally {
      pendingCount.value = await SyncQueue.instance.pendingCount();
      isSyncing.value = false;
      _isFlushingOutbox = false;
      _flushLock?.complete();
      _flushLock = null;
    }
  }

  // ===== حفظ/استعادة وقت آخر مزامنة =====

  Future<void> _persistLastSyncAt() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sync_last_sync_at', DateTime.now().toIso8601String());
  }

  Future<void> _restoreLastSyncAt() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('sync_last_sync_at');
    if (raw != null) lastSyncAt.value = DateTime.tryParse(raw);
  }

  @override
  void onClose() {
    _timer?.cancel();
    _connectivitySub?.cancel();
    _connectivityDebounceTimer?.cancel();
    super.onClose();
  }
}
