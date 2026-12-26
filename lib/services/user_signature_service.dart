import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:get/get.dart';
import 'api/auth_api_service.dart';
import 'database_helper.dart';
import 'pdf/arabic_pdf_service.dart';
import 'user_database_service.dart';
import 'user_session_service.dart';

/// خدمة إدارة وتوليد التوقيعات المرئية المعتمدة
/// تتيح تخزين التوقيعات، وتوليد توقيعات افتراضية بخلفية شفافة،
/// وتجميد لقطات التوقيع وقت الاعتماد مع بصمة SHA-256 والتحقق من سلامتها
class UserSignatureService {
  static final UserSignatureService instance = UserSignatureService._init();
  UserSignatureService._init();

  /// الحد الأقصى المسموح به لحجم ملف التوقيع (2 ميجابايت)
  static const int maxSignatureFileBytes = 2 * 1024 * 1024;

  final Map<Object, Uint8List> _signatureCache = {};
  final Map<int, Set<Object>> _cacheKeysByUserId = {};
  final Set<int> _syncedUsersInSession = {};
  final Map<int, Future<void>> _inFlightSyncs = {};
  bool _signersSyncedInSession = false;
  Future<void>? _signersSyncFuture;

  void _storeCache(Object key, Uint8List bytes, {int? userId}) {
    _signatureCache[key] = bytes;
    if (userId != null) {
      _cacheKeysByUserId.putIfAbsent(userId, () => <Object>{}).add(key);
    }
  }

  /// مسح الكاش الخاص بمستخدم محدد فقط دون التأثير على كاش باقي المستخدمين
  void clearCacheForUser(int userId) {
    _signatureCache.remove(userId);
    final linkedKeys = _cacheKeysByUserId.remove(userId);
    if (linkedKeys != null) {
      for (final key in linkedKeys) {
        _signatureCache.remove(key);
      }
    }
    _syncedUsersInSession.remove(userId);
  }

  /// مسح الذاكرة المؤقتة للتواقيع لفرض جلب أحدث التواقيع المحدثة من السيرفر/قاعدة البيانات
  void clearCache() {
    _signatureCache.clear();
    _cacheKeysByUserId.clear();
    _syncedUsersInSession.clear();
    _inFlightSyncs.clear();
    _signersSyncedInSession = false;
  }

  /// التحقق من ترويسة ملف PNG (Magic Bytes)
  static bool isPngBytes(Uint8List bytes) {
    return bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  /// التحقق من ترويسة صور التوقيع المدعومة (PNG / JPEG / WebP)
  static bool isSupportedImageBytes(Uint8List bytes) {
    if (isPngBytes(bytes)) return true;
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    // WebP: "RIFF"...."WEBP"
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// مزامنة دليل الموقّعين المعتمدين من السيرفر مرة واحدة في الجلسة عند الحاجة
  Future<void> _ensureSignersSyncedFromServer() async {
    if (_signersSyncedInSession) return;
    if (!Get.isRegistered<AuthApiService>()) return;
    if (_signersSyncFuture != null) {
      await _signersSyncFuture;
      return;
    }
    _signersSyncFuture = () async {
      try {
        final signers = await AuthApiService.to.getSignerDirectory();
        if (signers.isNotEmpty) {
          await UserDatabaseService.instance.upsertSignerDirectory(signers);
          _signersSyncedInSession = true;
        }
      } catch (e) {
        debugPrint('Signer directory sync skipped (offline/error): $e');
      } finally {
        _signersSyncFuture = null;
      }
    }();
    await _signersSyncFuture;
  }

  /// توليد بصمة SHA-256 من مصفوفة بايتات
  String computeHash(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }

  /// التحقق من سلامة بايتات التوقيع مقارنةً ببصمة SHA-256 إن كانت متوفرة
  bool verifySignatureHash(List<int> bytes, String? expectedHash) {
    if (expectedHash == null || expectedHash.trim().isEmpty) return true;
    return computeHash(bytes).toLowerCase() == expectedHash.trim().toLowerCase();
  }

  /// توليد بصمة للتقرير وبياناته لحظة الاعتماد (Tamper-evidence Document Hash)
  String computeDocumentHash({
    required int recordId,
    required String? reportName,
    required Map<String, dynamic>? dataJson,
    required String actionAt,
    String? actionType,
    String? actionBy,
    int? actorUserId,
  }) {
    final payload = jsonEncode({
      'record_id': recordId,
      'report_name': reportName,
      'data_snapshot': dataJson,
      'action_at': actionAt,
      if (actionType != null) 'action_type': actionType,
      if (actionBy != null) 'action_by': actionBy,
      if (actorUserId != null) 'actor_user_id': actorUserId,
    });
    return sha256.convert(utf8.encode(payload)).toString();
  }

  /// توليد توقيع افتراضي رسمي معتمد بخلفية شفافة وانسيابية تامة
  Future<Uint8List> generateDefaultTransparentSignature({
    required String signerName,
    required String signerPosition,
    double width = 360,
    double height = 140,
    Color inkColor = const Color(0xFF003853),
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, width, height));

    final split = ArabicPdfService.splitNameAndRole(signerName);
    var cleanName = split.name.isNotEmpty ? split.name : signerName;
    cleanName = cleanName
        .replaceAll('(منفذ الفحص)', '')
        .replaceAll('(مدير الجودة)', '')
        .replaceAll('(مدير المصنع)', '')
        .replaceAll('(المفتش)', '')
        .replaceAll(RegExp(r'[\(\)\[\]]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final path = Path();
    final randomSeed =
        cleanName.isNotEmpty ? cleanName.codeUnits.reduce((a, b) => a + b) : 42;

    final linePaint = Paint()
      ..color = inkColor.withValues(alpha: 0.88)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final startY = height * 0.52;
    path.moveTo(width * 0.12, startY);

    for (int i = 1; i <= 6; i++) {
      final t = i / 6.0;
      final x = width * (0.12 + t * 0.62);
      final yOffset = ((randomSeed * (i * 13 + 7)) % 40) - 20.0;
      final cpX = x - width * 0.05;
      final cpY = startY + yOffset * 1.5;
      path.quadraticBezierTo(cpX, cpY, x, startY + yOffset * 0.6);
    }

    path.cubicTo(
      width * 0.78,
      height * 0.20,
      width * 0.85,
      height * 0.82,
      width * 0.62,
      height * 0.72,
    );
    path.quadraticBezierTo(
      width * 0.40,
      height * 0.65,
      width * 0.88,
      height * 0.68,
    );

    canvas.drawPath(path, linePaint);

    final underlinePaint = Paint()
      ..color = inkColor.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    final underlinePath = Path();
    underlinePath.moveTo(width * 0.10, height * 0.75);
    underlinePath.quadraticBezierTo(
      width * 0.50,
      height * 0.79,
      width * 0.85,
      height * 0.74,
    );
    canvas.drawPath(underlinePath, underlinePaint);

    final textPainter = TextPainter(
      text: TextSpan(
        text: cleanName,
        style: TextStyle(
          fontFamily: 'Tajawal',
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: inkColor.withValues(alpha: 0.90),
        ),
      ),
      textDirection: TextDirection.rtl,
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(width * 0.5 - textPainter.width / 2, height * 0.68),
    );

    final picture = recorder.endRecording();
    final img = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  }

  /// استرجاع توقيع المستخدم من قاعدة البيانات/السيرفر أو توليد توقيع افتراضي معتمد
  /// يدعم تمرير userId (الأكثر أماناً ودقة) أو المطابقة الدقيقة للاسم الكامل/اسم المستخدم،
  /// ولا ينسب توقيع مستخدم آخر أبداً عند عدم وجود تطابق دقيق.
  Future<Uint8List> getSignatureBytesForUser({
    int? userId,
    int? branchId,
    required String userName,
    String userPosition = 'أخصائي الجودة / منفذ الفحص',
    bool forceRefresh = false,
  }) async {
    final split = ArabicPdfService.splitNameAndRole(userName);
    var cleanName = split.name.isNotEmpty ? split.name : userName;
    cleanName = cleanName
        .replaceAll(RegExp(r'[\(\)\[\]]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    String effectiveName = cleanName.isNotEmpty ? cleanName : userName.trim();

    // تجريد الألقاب والبادئات لمطابقة دقيقة للأسماء بدون ألقاب
    final strippedOfTitles = effectiveName
        .replaceAll(
          RegExp(
            r'^(دكتور|د\.?|أستاذ|أ\.?|مهندس|م\.?|المهندس|الدكتور|الأستاذ)\s+',
            caseSensitive: false,
          ),
          '',
        )
        .trim();

    // التحقق مما إذا كان الاسم مجرد مسمى وظيفي عام وليس اسماً شخصياً
    final isGenericRole = effectiveName.isEmpty ||
        effectiveName == 'مدير الجودة' ||
        effectiveName == 'مدير المصنع' ||
        effectiveName == 'المدير العام' ||
        effectiveName == 'مشرف الجودة' ||
        effectiveName == 'مسؤول المختبر' ||
        effectiveName == 'مسئول المختبر' ||
        effectiveName == 'مفتش الجودة' ||
        effectiveName == 'أخصائي الجودة' ||
        effectiveName == 'منفذ الفحص' ||
        effectiveName == 'مهندس سلامة الغذاء' ||
        effectiveName == 'مسؤول النظام';

    int? effectiveUserId = (userId != null && userId > 0) ? userId : null;

    final cacheKey = effectiveUserId ??
        ((branchId != null && branchId > 0 && isGenericRole)
            ? '${effectiveName}_$branchId'
            : effectiveName);

    if (!forceRefresh) {
      if (effectiveUserId != null && _signatureCache.containsKey(effectiveUserId)) {
        return _signatureCache[effectiveUserId]!;
      }
      if (!isGenericRole &&
          effectiveName.isNotEmpty &&
          _signatureCache.containsKey(effectiveName)) {
        return _signatureCache[effectiveName]!;
      }
      if (_signatureCache.containsKey(cacheKey)) {
        return _signatureCache[cacheKey]!;
      }
    }

    bool shouldCacheFallback = true;

    try {
      final db = await DatabaseHelper.instance.database;

      // إذا لم يُمرَّر userId نطابق بدقة تامة (دون contains أو LIKE الجزئي ودون نسبة الأدوار العامة للمستخدم الحالي)
      if (effectiveUserId == null && effectiveName.isNotEmpty && !isGenericRole) {
        final normEffective = effectiveName.toLowerCase();
        final normStripped = strippedOfTitles.toLowerCase();

        // 1. فحص المستخدم الحالي في الجلسة بالمطابقة التامة فقط
        try {
          if (Get.isRegistered<UserSessionService>()) {
            final sessionUser = UserSessionService.to.currentUser.value;
            if (sessionUser != null &&
                sessionUser.id != null &&
                sessionUser.id! > 0) {
              final sFullName = sessionUser.fullName.trim().toLowerCase();
              final sUsername = sessionUser.username.trim().toLowerCase();
              final matchesExact =
                  (sFullName.isNotEmpty &&
                      (sFullName == normEffective ||
                          (normStripped.isNotEmpty && sFullName == normStripped))) ||
                  (sUsername.isNotEmpty &&
                      (sUsername == normEffective ||
                          (normStripped.isNotEmpty && sUsername == normStripped)));
              if (matchesExact) {
                effectiveUserId = sessionUser.id;
                effectiveName = sessionUser.fullName.trim();
              }
            }
          }
        } catch (_) {}

        Future<void> resolveExactFromLocalDb() async {
          if (effectiveUserId != null) return;

          final candidateNames = <String>{
            normEffective,
            if (normStripped.isNotEmpty) normStripped,
          }.toList();

          final placeholders = List.filled(candidateNames.length, '?').join(',');
          // لا نستبعد الحسابات المعطّلة (is_active = 0) عند البحث عن موقّع تاريخي
          // حتى تبقى التواقيع الأصلية ظاهرة على التقارير المعتمدة قبل تعطيل الحساب.
          final userRows = await db.rawQuery(
            '''
            SELECT id, full_name, branch_id, is_active
            FROM Users
            WHERE LOWER(TRIM(full_name)) IN ($placeholders)
               OR LOWER(TRIM(username)) IN ($placeholders)
            ORDER BY id ASC
            ''',
            [...candidateNames, ...candidateNames],
          );

          if (userRows.isNotEmpty) {
            final rows = List<Map<String, Object?>>.from(userRows);
            // ترتيب آمن برمجياً: الفرع المطابق أولاً، ثم الحساب النشط عند تشابه الاسم، ثم المعرّف
            rows.sort((a, b) {
              if (branchId != null && branchId > 0) {
                final aBranch = (a['branch_id'] == branchId) ? 0 : 1;
                final bBranch = (b['branch_id'] == branchId) ? 0 : 1;
                if (aBranch != bBranch) return aBranch.compareTo(bBranch);
              }
              final aActive = (a['is_active'] == 1 || a['is_active'] == true) ? 0 : 1;
              final bActive = (b['is_active'] == 1 || b['is_active'] == true) ? 0 : 1;
              if (aActive != bActive) return aActive.compareTo(bActive);
              return ((a['id'] as int?) ?? 0).compareTo((b['id'] as int?) ?? 0);
            });
            effectiveUserId = rows.first['id'] as int?;
            final dbFullName = rows.first['full_name'] as String?;
            if (dbFullName != null && dbFullName.trim().isNotEmpty) {
              effectiveName = dbFullName.trim();
            }
          }
        }

        await resolveExactFromLocalDb();
        if (effectiveUserId == null && !_signersSyncedInSession) {
          await _ensureSignersSyncedFromServer();
          await resolveExactFromLocalDb();
        }
      }

      // 2. البحث عن التوقيع المخصص للمعرّف المحدد بدقة
      final resolvedUserId = effectiveUserId;
      if (resolvedUserId != null) {
        final lookup = await _fetchCustomSignatureInternal(
          resolvedUserId,
          forceRefresh: forceRefresh,
        );
        if (lookup.bytes != null) {
          _storeCache(resolvedUserId, lookup.bytes!, userId: resolvedUserId);
          if (!isGenericRole && effectiveName.isNotEmpty) {
            _storeCache(effectiveName, lookup.bytes!, userId: resolvedUserId);
          }
          _storeCache(cacheKey, lookup.bytes!, userId: resolvedUserId);
          return lookup.bytes!;
        }
        // إذا كان فشل الشبكة هو السبب في عدم العثور على التوقيع، لا نخزّن التوقيع
        // الافتراضي المولّد في الكاش حتى يُجلب التوقيع الحقيقي عند عودة الاتصال.
        if (lookup.hadNetworkError) {
          shouldCacheFallback = false;
        }
      }
    } catch (e) {
      shouldCacheFallback = false;
      debugPrint('Error loading signature from DB: $e');
    }

    // توليد توقيع افتراضي شفاف رسمي عند عدم وجود توقيع مخصص محفوظ
    final generated = await generateDefaultTransparentSignature(
      signerName: effectiveName,
      signerPosition: userPosition,
    );
    if (shouldCacheFallback) {
      final resolvedUserIdForCache = effectiveUserId;
      if (resolvedUserIdForCache != null) {
        _storeCache(resolvedUserIdForCache, generated, userId: resolvedUserIdForCache);
      }
      if (!isGenericRole && effectiveName.isNotEmpty) {
        _storeCache(effectiveName, generated, userId: resolvedUserIdForCache);
      }
      _storeCache(cacheKey, generated, userId: resolvedUserIdForCache);
    }
    return generated;
  }

  /// التحقق من صلاحية إدارة التوقيع للمستخدم الحالي (دفاع متعمق داخل الخدمة - fail-closed)
  void _assertCanManageOwnSignature(int userId) {
    if (!Get.isRegistered<UserSessionService>()) return;
    final session = UserSessionService.to;
    final current = session.currentUser.value;
    if (current == null || current.id == null || current.id! <= 0) {
      throw Exception('يجب تسجيل الدخول أولاً لإدارة التوقيع الرقمي');
    }
    if (current.id != userId) {
      throw Exception('لا يمكنك تعديل أو حذف توقيع مستخدم آخر');
    }
    if (!session.canManageSignature) {
      throw Exception('لا تملك صلاحية إدارة التوقيع الرقمي في حسابك الحالي');
    }
  }

  /// حفظ أو تحديث توقيع يدوي لمستخدم مع إرجاع نتيجة المزامنة الدقيقة
  Future<SignatureWriteResult> saveUserSignatureWithResult({
    required int userId,
    required Uint8List pngBytes,
    String signatureType = 'drawn_png',
  }) async {
    _assertCanManageOwnSignature(userId);

    if (pngBytes.isEmpty) {
      throw Exception('ملف التوقيع فارغ');
    }
    if (pngBytes.length > maxSignatureFileBytes) {
      throw Exception('حجم صورة التوقيع يتجاوز الحد المسموح به (2 ميجابايت)');
    }
    if (!isPngBytes(pngBytes)) {
      throw Exception('صيغة التوقيع غير صالحة — يجب أن تكون صورة PNG سليمة');
    }

    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toIso8601String();
    final base64Str = base64Encode(pngBytes);
    final hash = computeHash(pngBytes);

    // ضمان وجود صف المستخدم قبل بدء المعاملة لتفادي خرق قيد المفتاح الأجنبي
    await _ensureLocalUserRow(userId);

    // حفظ محلي ذري (Transaction) لضمان عدم ضياع التوقيع القديم إذا فشل الإدراج الجديد
    await db.transaction((txn) async {
      await txn.update(
        'user_signatures',
        {'is_active': 0, 'updated_at': now},
        where: 'user_id = ?',
        whereArgs: [userId],
      );

      await txn.insert('user_signatures', {
        'user_id': userId,
        'signature_type': signatureType,
        'signature_data': base64Str,
        'signature_hash': hash,
        'is_active': 1,
        'created_at': now,
        'updated_at': now,
      });

      final savedRows = await txn.query(
        'user_signatures',
        columns: ['id'],
        where: 'user_id = ? AND is_active = 1',
        whereArgs: [userId],
        orderBy: 'id DESC',
        limit: 1,
      );
      if (savedRows.isEmpty) {
        throw Exception('تعذر التحقق من حفظ التوقيع الرقمي في قاعدة البيانات المحلية');
      }
    });

    // تحديث كاش هذا المستخدم فقط
    clearCacheForUser(userId);
    _storeCache(userId, pngBytes, userId: userId);
    _syncedUsersInSession.add(userId);

    // مزامنة التوقيع مع السيرفر
    return await _uploadSignatureToServerWithResult(
      userId: userId,
      base64Str: base64Str,
      signatureHash: hash,
      signatureType: signatureType,
    );
  }

  /// حفظ أو تحديث توقيع يدوي لمستخدم
  /// يُرجع `true` فقط عند نجاح المزامنة الفعلية مع السيرفر.
  Future<bool> saveUserSignature({
    required int userId,
    required Uint8List pngBytes,
    String signatureType = 'drawn_png',
  }) async {
    final result = await saveUserSignatureWithResult(
      userId: userId,
      pngBytes: pngBytes,
      signatureType: signatureType,
    );
    return result.isSynced;
  }

  /// التأكد من وجود صف للمستخدم في الجدول المحلي Users قبل كتابة أي سجل مرتبط به
  Future<void> _ensureLocalUserRow(int userId) async {
    try {
      if (Get.isRegistered<UserSessionService>()) {
        final sessionUser = UserSessionService.to.currentUser.value;
        if (sessionUser != null && sessionUser.id == userId) {
          await UserDatabaseService.instance.upsertServerUser(sessionUser);
          return;
        }
      }
      await UserDatabaseService.instance.ensurePlaceholderUser(userId);
    } catch (e) {
      debugPrint('Error ensuring local user row for signature: $e');
    }
  }

  /// رفع توقيع المستخدم الحالي إلى السيرفر وإرجاع حالة المزامنة الدقيقة
  Future<SignatureWriteResult> _uploadSignatureToServerWithResult({
    required int userId,
    required String base64Str,
    required String signatureHash,
    required String signatureType,
  }) async {
    try {
      if (!Get.isRegistered<AuthApiService>() ||
          !Get.isRegistered<UserSessionService>()) {
        return const SignatureWriteResult(
          status: SignatureSyncStatus.failed,
          message: 'خدمة المزامنة غير مهيأة حالياً',
        );
      }
      final sessionUserId = UserSessionService.to.currentUser.value?.id;
      if (sessionUserId == null || sessionUserId <= 0 || sessionUserId != userId) {
        return const SignatureWriteResult(
          status: SignatureSyncStatus.failed,
          message: 'غير مسموح برفع توقيع لمستخدم آخر',
        );
      }
      return await AuthApiService.to.saveSignatureWithResult(
        base64Str,
        signatureType: signatureType,
        signatureHash: signatureHash,
        userId: userId,
      );
    } catch (e) {
      debugPrint('Failed to upload signature to server: $e');
      return SignatureWriteResult(
        status: SignatureSyncStatus.failed,
        message: 'فشلت مزامنة التوقيع مع السيرفر',
      );
    }
  }

  /// مزامنة توقيع المستخدم من السيرفر وحفظه (أو تعطيل النسخة المحلية إذا حُذف على السيرفر)
  Future<void> syncUserSignatureFromServer(int userId) async {
    if (userId <= 0 || !Get.isRegistered<AuthApiService>()) return;

    final existing = _inFlightSyncs[userId];
    if (existing != null) {
      await existing;
      return;
    }

    final future = () async {
      try {
        final result = await AuthApiService.to.getUserSignatureResult(userId);
        if (result.isFound) {
          final clean = result.signatureData!.contains(',')
              ? result.signatureData!.split(',').last.trim()
              : result.signatureData!.trim();
          final bytes = base64Decode(clean);
          if (!isSupportedImageBytes(bytes)) {
            debugPrint('Rejected invalid signature bytes from server for user $userId');
            return;
          }
          if (!verifySignatureHash(bytes, result.signatureHash)) {
            debugPrint('Signature hash mismatch from server for user $userId');
            return;
          }
          await _cacheServerSignatureLocally(
            userId,
            clean,
            bytes,
            signatureType: result.signatureType ?? 'drawn_png',
          );
          clearCacheForUser(userId);
          _storeCache(userId, bytes, userId: userId);
          _syncedUsersInSession.add(userId);
        } else if (result.isNotFound) {
          // السيرفر أكد عدم وجود توقيع نشط — نعطّل النسخة المحلية القديمة
          await _deactivateLocalSignature(userId);
          clearCacheForUser(userId);
          _syncedUsersInSession.add(userId);
        }
      } catch (e) {
        debugPrint('Error syncing user signature from server: $e');
      } finally {
        _inFlightSyncs.remove(userId);
      }
    }();

    _inFlightSyncs[userId] = future;
    await future;
  }

  Future<void> _deactivateLocalSignature(int userId) async {
    try {
      final db = await DatabaseHelper.instance.database;
      final now = DateTime.now().toIso8601String();
      await db.update(
        'user_signatures',
        {'is_active': 0, 'updated_at': now},
        where: 'user_id = ? AND is_active = 1',
        whereArgs: [userId],
      );
    } catch (e) {
      debugPrint('Error deactivating local signature: $e');
    }
  }

  /// جلب التوقيع المخصص المحفوظ للمستخدم فقط إن وُجد (دون توليد افتراضي)
  Future<Uint8List?> getCustomUserSignatureBytes(
    int userId, {
    bool forceRefresh = false,
  }) async {
    final res = await _fetchCustomSignatureInternal(
      userId,
      forceRefresh: forceRefresh,
    );
    return res.bytes;
  }

  Future<_SignatureLookupResult> _fetchCustomSignatureInternal(
    int userId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _signatureCache.containsKey(userId)) {
      return _SignatureLookupResult(bytes: _signatureCache[userId]);
    }

    bool hadNetworkError = false;
    final bool shouldCheckServer =
        (forceRefresh || !_syncedUsersInSession.contains(userId)) &&
        Get.isRegistered<AuthApiService>();

    // 1. التحقق من السيرفر أولاً (للمستخدم الحالي وللمستخدمين الآخرين) لضمان أحدث حالة
    if (shouldCheckServer) {
      try {
        final result = await AuthApiService.to.getUserSignatureResult(userId);
        if (result.isFound) {
          final clean = result.signatureData!.contains(',')
              ? result.signatureData!.split(',').last.trim()
              : result.signatureData!.trim();
          final bytes = base64Decode(clean);
          if (isSupportedImageBytes(bytes) &&
              verifySignatureHash(bytes, result.signatureHash)) {
            await _cacheServerSignatureLocally(
              userId,
              clean,
              bytes,
              signatureType: result.signatureType ?? 'drawn_png',
            );
            _storeCache(userId, bytes, userId: userId);
            _syncedUsersInSession.add(userId);
            return _SignatureLookupResult(bytes: bytes);
          } else {
            debugPrint('Server signature failed validation/hash for user $userId');
            hadNetworkError = true;
          }
        } else if (result.isNotFound) {
          // السيرفر أكد حذف/عدم وجود التوقيع: نعطل المحلي ولا نعرضه أبداً
          await _deactivateLocalSignature(userId);
          clearCacheForUser(userId);
          _syncedUsersInSession.add(userId);
          return const _SignatureLookupResult(bytes: null, confirmedNotFound: true);
        } else {
          hadNetworkError = true;
        }
      } catch (e) {
        hadNetworkError = true;
        debugPrint('Server signature check skipped (offline/error): $e');
      }
    }

    // 2. البحث في قاعدة البيانات المحلية SQLite (عند انقطاع الاتصال أو إذا تم التحقق مسبقاً)
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        'user_signatures',
        where: 'user_id = ? AND is_active = 1',
        whereArgs: [userId],
        orderBy: 'id DESC',
        limit: 1,
      );

      if (rows.isNotEmpty) {
        final dataStr = rows.first['signature_data'] as String;
        final storedHash = rows.first['signature_hash'] as String?;
        final clean = dataStr.contains(',')
            ? dataStr.split(',').last.trim()
            : dataStr.trim();
        final bytes = base64Decode(clean);

        if (!isSupportedImageBytes(bytes)) {
          debugPrint('Local signature has invalid image header for user $userId');
          return _SignatureLookupResult(bytes: null, hadNetworkError: hadNetworkError);
        }
        if (!verifySignatureHash(bytes, storedHash)) {
          debugPrint('Local signature SHA-256 mismatch for user $userId — possible tampering');
          return _SignatureLookupResult(bytes: null, hadNetworkError: hadNetworkError);
        }

        _storeCache(userId, bytes, userId: userId);
        return _SignatureLookupResult(bytes: bytes, hadNetworkError: hadNetworkError);
      }
    } catch (e) {
      debugPrint('Error loading custom signature from DB: $e');
    }

    return _SignatureLookupResult(bytes: null, hadNetworkError: hadNetworkError);
  }

  /// تحديث التوقيع المحفوظ في SQLite المحلي بنسخة السيرفر الحديثة داخل Transaction
  Future<void> _cacheServerSignatureLocally(
    int userId,
    String cleanBase64,
    Uint8List bytes, {
    String signatureType = 'drawn_png',
  }) async {
    try {
      final db = await DatabaseHelper.instance.database;
      final now = DateTime.now().toIso8601String();
      final hash = computeHash(bytes);
      await _ensureLocalUserRow(userId);
      await db.transaction((txn) async {
        await txn.update(
          'user_signatures',
          {'is_active': 0, 'updated_at': now},
          where: 'user_id = ?',
          whereArgs: [userId],
        );
        await txn.insert('user_signatures', {
          'user_id': userId,
          'signature_type': signatureType,
          'signature_data': cleanBase64,
          'signature_hash': hash,
          'is_active': 1,
          'created_at': now,
          'updated_at': now,
        });
      });
    } catch (e) {
      debugPrint('Error caching signature to local SQLite: $e');
    }
  }

  /// التحقق مما إذا كان المستخدم يملك توقيعاً مخصصاً محفوظاً
  Future<bool> hasCustomSignature(int userId) async {
    final bytes = await getCustomUserSignatureBytes(userId);
    return bytes != null;
  }

  /// حذف أو استعادة التوقيع الافتراضي للمستخدم مع إرجاع نتيجة المزامنة الدقيقة
  Future<SignatureWriteResult> deleteUserSignatureWithResult(int userId) async {
    _assertCanManageOwnSignature(userId);

    await _deactivateLocalSignature(userId);
    clearCacheForUser(userId);
    _syncedUsersInSession.add(userId);

    try {
      if (Get.isRegistered<AuthApiService>() &&
          Get.isRegistered<UserSessionService>()) {
        final sessionUserId = UserSessionService.to.currentUser.value?.id;
        if (sessionUserId != null && sessionUserId == userId) {
          return await AuthApiService.to.deleteSignatureWithResult(userId: userId);
        }
      }
      return const SignatureWriteResult(
        status: SignatureSyncStatus.failed,
        message: 'خدمة المزامنة غير مهيأة حالياً',
      );
    } catch (e) {
      debugPrint('Failed to delete signature from server: $e');
      return const SignatureWriteResult(
        status: SignatureSyncStatus.failed,
        message: 'فشلت مزامنة حذف التوقيع مع السيرفر',
      );
    }
  }

  /// حذف أو استعادة التوقيع الافتراضي للمستخدم
  Future<bool> deleteUserSignature(int userId) async {
    final result = await deleteUserSignatureWithResult(userId);
    return result.isSynced;
  }

  /// فحص وتحجيم أي صورة توقيع مرفوعة إلى أبعاد قياسية (أقصى 600×240) بصيغة PNG
  Future<Uint8List?> _normalizeSignaturePngBytes(
    Uint8List rawBytes, {
    bool requirePng = false,
  }) async {
    if (rawBytes.isEmpty) {
      throw Exception('ملف الصورة فارغ');
    }
    if (rawBytes.length > maxSignatureFileBytes) {
      throw Exception('حجم الصورة يتجاوز الحد المسموح به (2 ميجابايت)');
    }
    if (requirePng ? !isPngBytes(rawBytes) : !isSupportedImageBytes(rawBytes)) {
      throw Exception(
        requirePng
            ? 'الملف المحدد ليس صورة PNG صالحة'
            : 'صيغة الصورة غير مدعومة (المسموح: PNG / JPG / WebP)',
      );
    }

    try {
      final codec = await ui.instantiateImageCodec(rawBytes);
      final frame = await codec.getNextFrame();
      final srcImage = frame.image;

      const int maxWidth = 600;
      const int maxHeight = 240;

      if (srcImage.width <= maxWidth && srcImage.height <= maxHeight) {
        final byteData = await srcImage.toByteData(format: ui.ImageByteFormat.png);
        final out = byteData?.buffer.asUint8List();
        return (out != null && out.isNotEmpty) ? out : rawBytes;
      }

      final double scaleX = maxWidth / srcImage.width;
      final double scaleY = maxHeight / srcImage.height;
      final double scale = scaleX < scaleY ? scaleX : scaleY;
      final int targetW = (srcImage.width * scale).round().clamp(1, maxWidth);
      final int targetH = (srcImage.height * scale).round().clamp(1, maxHeight);

      final resizedCodec = await ui.instantiateImageCodec(
        rawBytes,
        targetWidth: targetW,
        targetHeight: targetH,
      );
      final resizedFrame = await resizedCodec.getNextFrame();
      final byteData = await resizedFrame.image.toByteData(format: ui.ImageByteFormat.png);
      final out = byteData?.buffer.asUint8List();
      return (out != null && out.isNotEmpty) ? out : rawBytes;
    } catch (e) {
      debugPrint('Invalid or corrupt signature image file: $e');
      throw Exception('ملف الصورة تالف أو غير صالح للقراءة');
    }
  }

  /// رفع صورة توقيع بصيغة PNG من ملفات الجهاز
  Future<Uint8List?> pickSignaturePngFromDevice() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;

    final file = result.files.first;
    if (file.size > maxSignatureFileBytes) {
      throw Exception('حجم الصورة يتجاوز الحد المسموح به (2 ميجابايت)');
    }
    Uint8List? rawBytes;
    if (file.bytes != null) {
      rawBytes = file.bytes!;
    } else if (file.path != null) {
      final f = File(file.path!);
      if (await f.length() > maxSignatureFileBytes) {
        throw Exception('حجم الصورة يتجاوز الحد المسموح به (2 ميجابايت)');
      }
      rawBytes = await f.readAsBytes();
    }
    if (rawBytes == null) return null;
    return await _normalizeSignaturePngBytes(rawBytes, requirePng: true);
  }

  /// اختيار صورة التوقيع من معرض الصور بالجهاز
  Future<Uint8List?> pickSignatureImageFromGallery() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 800,
      maxHeight: 400,
    );
    if (picked == null) return null;

    final rawBytes = await picked.readAsBytes();
    return await _normalizeSignaturePngBytes(rawBytes, requirePng: false);
  }
}

class _SignatureLookupResult {
  final Uint8List? bytes;
  final bool hadNetworkError;
  final bool confirmedNotFound;

  const _SignatureLookupResult({
    this.bytes,
    this.hadNetworkError = false,
    this.confirmedNotFound = false,
  });
}
