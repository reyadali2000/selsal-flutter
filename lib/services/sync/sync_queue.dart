import 'dart:convert';
import 'package:get/get.dart';
import 'package:sqflite/sqflite.dart';
import '../database_helper.dart';
import '../user_session_service.dart';

/// طابور المزامنة المحلي (Outbox Pattern)
///
/// يخزّن عمليات الكتابة (POST / PUT / DELETE) التي فشلت بسبب انقطاع
/// الشبكة، ويعيد إرسالها تلقائياً عند عودة الاتصال عبر [SyncManager].
/// هذا يضمن عدم ضياع أي عملية كتابة يقوم بها المستخدم أثناء العمل offline.
class SyncQueue {
  SyncQueue._();
  static final SyncQueue instance = SyncQueue._();

  static const String table = 'sync_queue';

  Future<Database> get _db => DatabaseHelper.instance.database;

  Future<void> _ensureSyncedUuidsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS synced_client_uuids (
        client_uuid TEXT PRIMARY KEY,
        synced_at TEXT
      )
    ''');
  }

  String? _extractClientUuid(dynamic body) {
    if (body is Map && body['client_uuid'] != null) {
      final v = body['client_uuid'].toString().trim();
      if (v.isNotEmpty) return v;
    }
    return null;
  }

  Future<void> _ensureOwnerColumn(DatabaseExecutor db) async {
    try {
      await db.execute('ALTER TABLE $table ADD COLUMN owner_user_id INTEGER');
    } catch (_) {
      // العمود موجود مسبقاً
    }
  }

  int? _currentOwnerUserId() {
    try {
      if (Get.isRegistered<UserSessionService>()) {
        final id = UserSessionService.to.currentUser.value?.id;
        return (id != null && id > 0) ? id : null;
      }
    } catch (_) {}
    return null;
  }

  /// إضافة عملية كتابة فاشلة إلى الطابور لتُعاد لاحقاً مع منع التكرار (Deduplication).
  Future<int> enqueue({
    required String method,
    required String endpoint,
    dynamic body,
    String? entityType,
    int? entityId,
    int? ownerUserId,
  }) async {
    final now = DateTime.now().toIso8601String();
    final db = await _db;
    await _ensureSyncedUuidsTable(db);
    await _ensureOwnerColumn(db);
    final effectiveOwnerId = ownerUserId ?? _currentOwnerUserId();
    final clientUuid = _extractClientUuid(body);

    // إذا تم تأكيد مزامنة هذا الـ client_uuid مسبقاً فلا يُعاد إدراجه أبداً
    if (clientUuid != null) {
      final alreadySynced = await db.query(
        'synced_client_uuids',
        where: 'client_uuid = ?',
        whereArgs: [clientUuid],
        limit: 1,
      );
      if (alreadySynced.isNotEmpty) {
        return 0;
      }
    }

    final bodyJson = body != null ? jsonEncode(body) : null;

    // إذا كانت العملية خاصة بتوقيع مستخدم، فإن أي عملية pending سابقة لنفس المستخدم
    // (سواء كانت POST أو DELETE) تصبح ملغاة أمام العملية الأحدث منعاً لتضارب الترتيب
    // مثل مسح توقيع جديد بحذف قديم متأخر عند إعادة المحاولة.
    if (entityType == 'user_signature' && entityId != null) {
      return await db.transaction((txn) async {
        await txn.delete(
          table,
          where:
              "entity_type = ? AND entity_id = ? AND status IN ('pending', 'failed')",
          whereArgs: [entityType, entityId],
        );
        return await txn.insert(table, {
          'method': method.toUpperCase(),
          'endpoint': endpoint,
          'body_json': bodyJson,
          'entity_type': entityType,
          'entity_id': entityId,
          'owner_user_id': effectiveOwnerId,
          'status': 'pending',
          'attempts': 0,
          'last_error': null,
          'created_at': now,
          'next_retry_at': now,
        });
      });
    }

    // ندمج مع الصفوف في حالة 'pending' فقط (ولا نعدّل صفوف 'processing' قيد الإرسال
    // لمنع فقدان التعديلات الأحدث عند اكتمال الطلب الأقدم وحذفه).
    final existing = await db.query(
      table,
      where: effectiveOwnerId != null
          ? "method = ? AND endpoint = ? AND status = 'pending' AND owner_user_id = ?"
          : "method = ? AND endpoint = ? AND status = 'pending' AND owner_user_id IS NULL",
      whereArgs: effectiveOwnerId != null
          ? [method.toUpperCase(), endpoint, effectiveOwnerId]
          : [method.toUpperCase(), endpoint],
    );

    for (final row in existing) {
      final existingBody = row['body_json'] as String?;
      final existingEntityType = row['entity_type'] as String?;
      final existingEntityId = row['entity_id'] as int?;

      bool isMatch = false;
      if (entityType != null && entityId != null &&
          existingEntityType == entityType && existingEntityId == entityId) {
        isMatch = true;
      } else if (bodyJson != null && existingBody != null && bodyJson == existingBody) {
        isMatch = true;
      } else if (clientUuid != null && existingBody != null) {
        try {
          final decoded = jsonDecode(existingBody);
          if (decoded is Map && decoded['client_uuid']?.toString() == clientUuid) {
            isMatch = true;
          }
        } catch (_) {}
      }

      if (isMatch) {
        final existingId = row['id'] as int;
        await db.update(
          table,
          {
            'body_json': bodyJson,
            'next_retry_at': now,
            'status': 'pending',
          },
          where: 'id = ?',
          whereArgs: [existingId],
        );
        return existingId;
      }
    }

    return await db.insert(table, {
      'method': method.toUpperCase(),
      'endpoint': endpoint,
      'body_json': bodyJson,
      'entity_type': entityType,
      'entity_id': entityId,
      'owner_user_id': effectiveOwnerId,
      'status': 'pending',
      'attempts': 0,
      'last_error': null,
      'created_at': now,
      'next_retry_at': now,
    });
  }

  /// حجز وجلب العمليات المعلّقة الجاهزة للإرسال مع تعليمها فوراً كـ 'processing'
  /// ومقيّدة بالمستخدم الحالي لمنع إرسال عمليات مستخدم سابق بتوكن مستخدم آخر.
  Future<List<Map<String, dynamic>>> claimPending({
    int limit = 20,
    int? ownerUserId,
  }) async {
    final db = await _db;
    await _ensureOwnerColumn(db);
    final now = DateTime.now().toIso8601String();
    final effectiveOwnerId = ownerUserId ?? _currentOwnerUserId();
    if (effectiveOwnerId == null) {
      return [];
    }

    return await db.transaction((txn) async {
      final rows = await txn.query(
        table,
        where: "status = 'pending' AND next_retry_at <= ? AND owner_user_id = ?",
        whereArgs: [now, effectiveOwnerId],
        orderBy: 'created_at ASC',
        limit: limit,
      );

      if (rows.isNotEmpty) {
        final ids = rows.map((r) => r['id'] as int).toList();
        final placeholders = List.filled(ids.length, '?').join(',');
        await txn.rawUpdate(
          "UPDATE $table SET status = 'processing' WHERE id IN ($placeholders)",
          ids,
        );
      }
      return rows;
    });
  }

  /// استعادة أي عمليات علقت كـ 'processing' عند بدء التطبيق
  Future<void> recoverStuckProcessing() async {
    try {
      final db = await _db;
      await db.update(
        table,
        {'status': 'pending'},
        where: "status = 'processing'",
      );
    } catch (_) {}
  }

  /// جلب العمليات المعلّقة (للعرض في الواجهة).
  Future<List<Map<String, dynamic>>> getPending({int limit = 20}) async {
    final db = await _db;
    return await db.query(
      table,
      where: "status IN ('pending', 'processing')",
      orderBy: 'created_at ASC',
      limit: limit,
    );
  }

  /// عدد العمليات المعلّقة حالياً في الطابور.
  Future<int> pendingCount() async {
    final db = await _db;
    final result = await db.rawQuery("SELECT COUNT(*) AS cnt FROM $table WHERE status IN ('pending', 'processing')");
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// نجاح العملية → تسجيل client_uuid كمنتهٍ وحذف الطلب من الطابور.
  Future<void> markDone(int id, {String? clientUuid}) async {
    final db = await _db;
    if (clientUuid != null && clientUuid.trim().isNotEmpty) {
      await _ensureSyncedUuidsTable(db);
      await db.insert(
        'synced_client_uuids',
        {
          'client_uuid': clientUuid.trim(),
          'synced_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    await db.delete(table, where: 'id = ?', whereArgs: [id]);
  }

  /// فشل العملية → تُحفظ مع زيادة المحاولات وتأخير الإعادة (exponential backoff).
  /// بعد [maxAttempts] محاولات تُعلّم كـ 'failed' لتبقى للمراجعة اليدوية.
  Future<void> markFailed(
    int id,
    String error, {
    bool isNetworkError = false,
    bool isTimeout = false,
    int maxAttempts = 5,
  }) async {
    final db = await _db;
    final rows = await db.query(table, where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return;

    final currentAttempts = rows.first['attempts'] as int? ?? 0;
    final method = (rows.first['method'] as String? ?? '').toUpperCase();

    // عند انتهاء مهلة طلب POST (Timeout)، قد يكون السيرفر استلم التقرير وحفظه فعلاً،
    // لذا نحدّد المحاولات بحد أقصى (مرتين) بدلاً من التكرار اللانهائي لمنع تدبيل التقارير.
    if (isTimeout && method == 'POST') {
      final attempts = currentAttempts + 1;
      if (attempts >= 2) {
        await db.update(
          table,
          {
            'status': 'failed',
            'attempts': attempts,
            'last_error': 'انتهت المهلة أثناء الإرسال — أُوقفت الإعادة التلقائية منعاً للتكرار: $error',
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        return;
      }
      final nextRetry = DateTime.now().add(const Duration(seconds: 10)).toIso8601String();
      await db.update(
        table,
        {
          'status': 'pending',
          'attempts': attempts,
          'last_error': error,
          'next_retry_at': nextRetry,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return;
    }

    // انقطاع الاتصال الصريح (SocketException) قبل وصول الطلب للسيرفر: آمن لإعادة المحاولة مع Backoff أسي فعلي.
    if (isNetworkError && !isTimeout) {
      final nextAttempts = currentAttempts + 1;
      final backoffStep = (nextAttempts < 8) ? nextAttempts : 8;
      final delaySeconds = (1 << backoffStep).clamp(2, 300);
      final nextRetry = DateTime.now().add(Duration(seconds: delaySeconds)).toIso8601String();
      await db.update(
        table,
        {
          'status': 'pending',
          'attempts': nextAttempts,
          'last_error': error,
          'next_retry_at': nextRetry,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return;
    }

    final attempts = currentAttempts + 1;

    if (attempts >= maxAttempts) {
      await db.update(
        table,
        {'status': 'failed', 'attempts': attempts, 'last_error': error},
        where: 'id = ?',
        whereArgs: [id],
      );
      return;
    }

    // backoff أُسّي: 2، 4، 8، 16 ثانية... (1 << attempts = 2^attempts)
    final delaySeconds = 1 << attempts;
    final nextRetry = DateTime.now().add(Duration(seconds: delaySeconds)).toIso8601String();

    await db.update(
      table,
      {
        'status': 'pending', // إعادة الحالة إلى pending لإعادة المحاولة لاحقاً
        'attempts': attempts,
        'last_error': error,
        'next_retry_at': nextRetry,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// حذف أي عمليات معلّقة أو فاشلة سابقة لكيان معين بعد نجاح عملية أحدث مباشرة مع السيرفر.
  Future<int> clearPendingForEntity(String entityType, int entityId) async {
    final db = await _db;
    return await db.delete(
      table,
      where:
          "entity_type = ? AND entity_id = ? AND status IN ('pending', 'failed')",
      whereArgs: [entityType, entityId],
    );
  }

  /// تنظيف السجلات الفاشلة القديمة (أقدم من 30 يوماً) لمنع تضخّم الجدول.
  Future<void> purgeOldEntries() async {
    // تم إيقاف الحذف التلقائي للسجلات الفاشلة حفاظاً على بيانات المستخدم
    // ولإتاحة استعادتها أو مراجعتها يدوياً.
  }

  /// تحديث معرف كيان كان محلياً سالباً بعد نجاح مزامنته وحصوله على معرف سيرفر جديد،
  /// وتحديث كافة الطلبات المعلّقة في الطابور التي تشير إلى هذا الكيان أو مساره.
  Future<void> remapEntityId({
    required String entityType,
    required int oldLocalId,
    required int newServerId,
  }) async {
    final db = await _db;
    final oldPathSegment = '/$oldLocalId/';
    final newPathSegment = '/$newServerId/';
    final oldEndSegment = '/$oldLocalId';
    final newEndSegment = '/$newServerId';

    await db.transaction((txn) async {
      await txn.rawUpdate(
        'UPDATE $table SET entity_id = ? WHERE entity_type = ? AND entity_id = ?',
        [newServerId, entityType, oldLocalId],
      );

      // تقييد تحديث المسارات بنوع الكيان نفسه منعاً لإفساد مسارات كيانات أخرى تتشابه في المعرّف السالب
      final rows = await txn.rawQuery(
        'SELECT id, endpoint FROM $table WHERE entity_type = ? AND (endpoint LIKE ? OR endpoint LIKE ?)',
        [entityType, '%$oldPathSegment%', '%$oldEndSegment'],
      );
      for (final r in rows) {
        final rowId = r['id'] as int;
        var ep = r['endpoint'] as String;
        ep = ep.replaceAll(oldPathSegment, newPathSegment);
        if (ep.endsWith(oldEndSegment)) {
          ep = ep.substring(0, ep.length - oldEndSegment.length) + newEndSegment;
        }
        await txn.rawUpdate(
          'UPDATE $table SET endpoint = ? WHERE id = ?',
          [ep, rowId],
        );
      }
    });
  }
}
