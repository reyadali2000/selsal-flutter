import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import '../sync/sync_queue.dart';
import '../../models/user_model.dart';
import '../../models/role_model.dart';

/// خدمة المصادقة السحابية عبر API (Auth API Service)
class AuthApiService extends GetxService {
  static AuthApiService get to => Get.find<AuthApiService>();

  final ApiClient _client = ApiClient.to;

  static const String _offlineCacheKey = 'offline_auth_cache_v1';

  String _hashCredentials(String username, String password) {
    final normalized = '${username.trim().toLowerCase()}::$password';
    return sha256.convert(utf8.encode(normalized)).toString();
  }

  Future<void> _saveOfflineCredentials({
    required String username,
    required String password,
    required Map<String, dynamic> userMap,
    required List<String> permissions,
    String? token,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_offlineCacheKey);
      final Map<String, dynamic> cache = raw != null && raw.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
          : {};
      final key = username.trim().toLowerCase();
      cache[key] = {
        'passwordHash': _hashCredentials(username, password),
        'userMap': userMap,
        'permissions': permissions,
        'token': token,
        'cachedAt': DateTime.now().toIso8601String(),
      };
      await prefs.setString(_offlineCacheKey, jsonEncode(cache));
    } catch (_) {}
  }

  static const Duration _maxOfflineSessionAge = Duration(days: 7);

  Future<void> clearOfflineCache({String? username}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (username == null || username.trim().isEmpty) {
        await prefs.remove(_offlineCacheKey);
        return;
      }
      final raw = prefs.getString(_offlineCacheKey);
      if (raw == null || raw.isEmpty) return;
      final Map<String, dynamic> cache = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      cache.remove(username.trim().toLowerCase());
      await prefs.setString(_offlineCacheKey, jsonEncode(cache));
    } catch (_) {}
  }

  Future<AuthApiResult?> _tryOfflineLogin(
    String username,
    String password,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_offlineCacheKey);
      if (raw == null || raw.isEmpty) return null;

      final cache = jsonDecode(raw);
      if (cache is! Map) return null;
      final entry = cache[username.trim().toLowerCase()];
      if (entry is! Map) return null;

      // التحقق من عدم انتهاء صلاحية جلسة الدخول بدون اتصال
      final cachedAtStr = entry['cachedAt']?.toString();
      final cachedAt = cachedAtStr != null ? DateTime.tryParse(cachedAtStr) : null;
      if (cachedAt == null || DateTime.now().difference(cachedAt) > _maxOfflineSessionAge) {
        await clearOfflineCache(username: username);
        return null;
      }

      final expectedHash = entry['passwordHash']?.toString() ?? '';
      if (expectedHash != _hashCredentials(username, password)) {
        return AuthApiResult(
          isSuccess: false,
          message: 'كلمة المرور غير صحيحة (وضع عدم الاتصال)',
        );
      }

      final userMapRaw = entry['userMap'];
      final permsRaw = entry['permissions'] as List?;
      final permissions = permsRaw?.map((e) => e.toString()).toList() ?? [];
      UserModel? user;
      if (userMapRaw is Map) {
        user = UserModel.fromMap(
          Map<String, dynamic>.from(userMapRaw),
          permissions: permissions,
        );
      }
      if (user == null || !user.isActive) return null;

      final token = entry['token']?.toString();
      if (token != null && token.isNotEmpty) {
        await _client.setToken(token);
      }

      return AuthApiResult(
        isSuccess: true,
        isOfflineLogin: true,
        message: 'تم تسجيل الدخول في وضع عدم الاتصال',
        token: token,
        user: user,
        permissions: permissions,
      );
    } catch (_) {
      return null;
    }
  }

  /// تسجيل الدخول واستلام الـ JWT Token وبيانات المستخدم (مع دعم الدخول أوفلاين)
  Future<AuthApiResult> login(String username, String password) async {
    final response = await _client.post('/Auth/login', body: {
      'username': username,
      'password': password,
    });

    if (!response.isSuccess) {
      if (response.isNetworkError) {
        final offlineResult = await _tryOfflineLogin(username, password);
        if (offlineResult != null) {
          return offlineResult;
        }
      }
      return AuthApiResult(
        isSuccess: false,
        message: response.message,
      );
    }

    final raw = response.rawJson ?? {};
    final String? token = raw['token'] ?? (raw['data'] is Map ? raw['data']['token'] : null);
    final userMap = raw['user'] ?? (raw['data'] is Map ? raw['data']['user'] : null);
    final List<dynamic>? permsRaw = raw['permissions'] ?? (raw['data'] is Map ? raw['data']['permissions'] : null);

    final List<String> permissions = permsRaw?.map((e) => e.toString()).toList() ?? [];

    if (token != null) {
      await _client.setToken(token);
    }

    UserModel? user;
    if (userMap is Map<String, dynamic>) {
      user = UserModel.fromMap(userMap, permissions: permissions);
      await _saveOfflineCredentials(
        username: username,
        password: password,
        userMap: userMap,
        permissions: permissions,
        token: token,
      );
    }

    return AuthApiResult(
      isSuccess: true,
      message: response.message,
      token: token,
      user: user,
      permissions: permissions,
    );
  }

  /// جلب بيانات المستخدم النشط حالياً
  Future<UserModel?> getCurrentUser() async {
    final response = await _client.get('/Auth/me');
    if (response.isSuccess && response.data is Map<String, dynamic>) {
      return UserModel.fromMap(response.data);
    }
    return null;
  }

  /// تغيير كلمة المرور
  Future<bool> changePassword(String currentPassword, String newPassword) async {
    final response = await _client.post('/Auth/change-password', body: {
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
    return response.isSuccess;
  }

  /// جلب التوقيع الرقمي للمستخدم الحالي مع تمييز حالة عدم الوجود عن الخطأ الشبكي
  Future<SignatureFetchResult> getSignatureResult() async {
    final response = await _client.get('/Auth/signature');
    return _parseSignatureFetchResponse(response);
  }

  /// جلب التوقيع الرقمي للمستخدم
  Future<String?> getSignature() async {
    final res = await getSignatureResult();
    return res.isFound ? res.signatureData : null;
  }

  SignatureFetchResult _parseSignatureFetchResponse(ApiResponse response) {
    if (response.isNetworkError ||
        response.statusCode == 0 ||
        response.statusCode == 401 ||
        response.statusCode == 403 ||
        response.statusCode >= 500) {
      return SignatureFetchResult(
        status: SignatureFetchStatus.error,
        message: response.message,
      );
    }

    if (response.statusCode == 404) {
      return SignatureFetchResult(
        status: SignatureFetchStatus.notFound,
        message: response.message,
      );
    }

    if (response.isSuccess) {
      if (response.data == null) {
        return const SignatureFetchResult(status: SignatureFetchStatus.notFound);
      }
      if (response.data is Map) {
        final data = response.data as Map;
        final rawSig = data['signatureData'] ?? data['signature_data'];
        final sigStr = rawSig?.toString().trim() ?? '';
        if (sigStr.isEmpty) {
          return const SignatureFetchResult(status: SignatureFetchStatus.notFound);
        }
        final sigHash = (data['signatureHash'] ?? data['signature_hash'])?.toString().trim();
        final sigType = (data['signatureType'] ?? data['signature_type'])?.toString().trim();
        return SignatureFetchResult(
          status: SignatureFetchStatus.found,
          signatureData: sigStr,
          signatureHash: (sigHash != null && sigHash.isNotEmpty) ? sigHash : null,
          signatureType: (sigType != null && sigType.isNotEmpty) ? sigType : null,
        );
      }
    }

    return SignatureFetchResult(
      status: SignatureFetchStatus.error,
      message: response.message,
    );
  }

  /// حفظ التوقيع الرقمي مع تمييز المزامنة الفعلية عن التأجيل أوفلاين أو الفشل
  Future<SignatureWriteResult> saveSignatureWithResult(
    String signatureData, {
    String signatureType = 'drawn_png',
    String? signatureHash,
    int? userId,
  }) async {
    final response = await _client.writeQueued(
      'POST',
      '/Auth/signature',
      body: {
        if (userId != null && userId > 0) 'userId': userId,
        'signatureData': signatureData,
        'signatureType': signatureType,
        if (signatureHash != null && signatureHash.isNotEmpty) 'signatureHash': signatureHash,
      },
      entityType: 'user_signature',
      entityId: userId,
    );

    if (response.wasQueuedOffline) {
      return SignatureWriteResult(
        status: SignatureSyncStatus.queuedOffline,
        message: response.message,
      );
    }
    if (response.isSuccess) {
      if (userId != null && userId > 0) {
        await SyncQueue.instance.clearPendingForEntity('user_signature', userId);
      }
      return SignatureWriteResult(
        status: SignatureSyncStatus.synced,
        message: response.message,
      );
    }
    return SignatureWriteResult(
      status: SignatureSyncStatus.failed,
      message: response.message,
    );
  }

  /// حفظ التوقيع الرقمي (يدعم طابور المزامنة التلقائية دون اتصال)
  Future<bool> saveSignature(
    String signatureData, {
    String signatureType = 'drawn_png',
    String? signatureHash,
    int? userId,
  }) async {
    final result = await saveSignatureWithResult(
      signatureData,
      signatureType: signatureType,
      signatureHash: signatureHash,
      userId: userId,
    );
    return result.isSynced;
  }

  /// جلب التوقيع الرقمي لمستخدم محدد مع تمييز وجود التوقيع عن عدم وجوده وعن الخطأ
  Future<SignatureFetchResult> getUserSignatureResult(int userId) async {
    final response = await _client.get('/Auth/users/$userId/signature');
    return _parseSignatureFetchResponse(response);
  }

  /// جلب التوقيع الرقمي لمستخدم محدد (لمزامنة وعرض التوقيعات عبر مختلف الأجهزة)
  Future<String?> getUserSignature(int userId) async {
    final res = await getUserSignatureResult(userId);
    return res.isFound ? res.signatureData : null;
  }

  /// حذف التوقيع الرقمي للمستخدم الحالي مع تمييز المزامنة الفعلية عن التأجيل أو الفشل
  Future<SignatureWriteResult> deleteSignatureWithResult({int? userId}) async {
    final endpoint = (userId != null && userId > 0) ? '/Auth/signature?userId=$userId' : '/Auth/signature';
    final response = await _client.writeQueued(
      'DELETE',
      endpoint,
      entityType: 'user_signature',
      entityId: userId,
    );

    if (response.wasQueuedOffline) {
      return SignatureWriteResult(
        status: SignatureSyncStatus.queuedOffline,
        message: response.message,
      );
    }
    if (response.isSuccess) {
      if (userId != null && userId > 0) {
        await SyncQueue.instance.clearPendingForEntity('user_signature', userId);
      }
      return SignatureWriteResult(
        status: SignatureSyncStatus.synced,
        message: response.message,
      );
    }
    return SignatureWriteResult(
      status: SignatureSyncStatus.failed,
      message: response.message,
    );
  }

  /// حذف التوقيع الرقمي للمستخدم الحالي (استعادة التوقيع الافتراضي للنظام - يدعم المزامنة)
  Future<bool> deleteSignature({int? userId}) async {
    final result = await deleteSignatureWithResult(userId: userId);
    return result.isSynced;
  }

  /// جلب دليل الموقّعين المعتمدين (متاح لأي مستخدم نشط لمزامنة التواقيع)
  Future<List<Map<String, dynamic>>> getSignerDirectory() async {
    final response = await _client.get('/Auth/signers');
    if (response.isSuccess && response.data is List) {
      return (response.data as List)
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }
    return [];
  }

  /// جلب جميع المستخدمين (لإدارة المستخدمين)
  Future<List<UserModel>> getAllUsers() async {
    final response = await _client.get('/Auth/users');
    if (response.isSuccess && response.data is List) {
      return (response.data as List).map((m) => UserModel.fromMap(m as Map<String, dynamic>)).toList();
    }
    return [];
  }

  /// حفظ أو إنشاء مستخدم جديد عبر السيرفر
  Future<bool> saveUser(Map<String, dynamic> userData) async {
    final response = await _client.post('/Auth/users', body: userData);
    return response.isSuccess;
  }

  /// تفعيل أو تعطيل حساب مستخدم
  Future<bool> toggleUserStatus(int userId, bool isActive) async {
    final response = await _client.put('/Auth/users/$userId/toggle-active', body: {'isActive': isActive});
    return response.isSuccess;
  }

  /// جلب جميع الأدوار المخصصة والصلاحيات
  Future<List<RoleModel>> getAllRoles() async {
    final response = await _client.get('/Auth/roles');
    if (response.isSuccess && response.data is List) {
      return (response.data as List).map((m) => RoleModel.fromMap(m as Map<String, dynamic>)).toList();
    }
    return [];
  }

  /// حفظ دور مخصص وصلاحياته
  Future<bool> saveRole(Map<String, dynamic> roleData) async {
    final response = await _client.post('/Auth/roles', body: roleData);
    return response.isSuccess;
  }

  /// حذف دور مخصص من السيرفر
  Future<bool> deleteRole(int roleId) async {
    final response = await _client.delete('/Auth/roles/$roleId');
    return response.isSuccess;
  }

  /// جلب صلاحيات دور معين مباشرة
  Future<List<String>> getPermissionsForRole(String roleKey) async {
    try {
      final roles = await getAllRoles();
      final cleanKey = roleKey.trim().toLowerCase();
      final normKey = cleanKey.replaceAll('_', '').replaceAll(' ', '');
      final target = roles.firstWhereOrNull((r) {
        final rCode = r.code.trim().toLowerCase();
        final rCodeNorm = rCode.replaceAll('_', '').replaceAll(' ', '');
        final rTitle = r.title.trim().toLowerCase();
        final rTitleNorm = rTitle.replaceAll('_', '').replaceAll(' ', '');
        return rCode == cleanKey || rTitle == cleanKey || rCodeNorm == normKey || rTitleNorm == normKey;
      });
      return target?.permissions ?? [];
    } catch (_) {
      return [];
    }
  }
}

/// نتيجة عملية المصادقة عبر API
class AuthApiResult {
  final bool isSuccess;
  final bool isOfflineLogin;
  final String message;
  final String? token;
  final UserModel? user;
  final List<String> permissions;

  AuthApiResult({
    required this.isSuccess,
    this.isOfflineLogin = false,
    required this.message,
    this.token,
    this.user,
    this.permissions = const [],
  });
}

enum SignatureFetchStatus { found, notFound, error }

/// نتيجة جلب التوقيع الرقمي من السيرفر مع تمييز حالة عدم الوجود عن الخطأ الشبكي
class SignatureFetchResult {
  final SignatureFetchStatus status;
  final String? signatureData;
  final String? signatureHash;
  final String? signatureType;
  final String? message;

  const SignatureFetchResult({
    required this.status,
    this.signatureData,
    this.signatureHash,
    this.signatureType,
    this.message,
  });

  bool get isFound =>
      status == SignatureFetchStatus.found &&
      signatureData != null &&
      signatureData!.trim().isNotEmpty;
  bool get isNotFound => status == SignatureFetchStatus.notFound;
  bool get isError => status == SignatureFetchStatus.error;
}

enum SignatureSyncStatus { synced, queuedOffline, failed }

/// نتيجة حفظ أو حذف التوقيع الرقمي عبر الـ API
class SignatureWriteResult {
  final SignatureSyncStatus status;
  final String message;

  const SignatureWriteResult({
    required this.status,
    required this.message,
  });

  bool get isSynced => status == SignatureSyncStatus.synced;
  bool get isQueuedOffline => status == SignatureSyncStatus.queuedOffline;
  bool get isFailed => status == SignatureSyncStatus.failed;
  bool get isSavedLocallyOrSynced => isSynced || isQueuedOffline;
}
