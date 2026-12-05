import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../services/sync/sync_manager.dart';

/// شريط تنبيه يظهر في وضع عدم الاتصال لتوضيح أن الاستعراض متاح أونلاين فقط
/// وأن الوضع الحالي مخصص لإدخال وتعبئة التقارير والمزامنة لاحقاً.
class OfflineEntryOnlyBanner extends StatelessWidget {
  const OfflineEntryOnlyBanner({super.key, this.maxWidth = 1000});

  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final isOffline =
          Get.isRegistered<SyncManager>() && !SyncManager.to.isOnline.value;
      if (!isOffline) return const SizedBox.shrink();

      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.shade300),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  size: 18,
                  color: Colors.amber.shade900,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'وضع عدم الاتصال: استعراض التقارير السابقة متاح عند توفر الإنترنت فقط. يمكنك تعبئة تقرير جديد وسيتم مزامنته تلقائياً.',
                    style: TextStyle(
                      fontFamily: 'Tajawal',
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}
