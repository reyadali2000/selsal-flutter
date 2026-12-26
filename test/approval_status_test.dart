import 'package:flutter_test/flutter_test.dart';
import 'package:wadialain/constants/approval_status.dart';

void main() {
  group('ApprovalStatus.canTransition', () {
    test('blocks skipping straight from Draft to Approved or Closed', () {
      expect(ApprovalStatus.canTransition(ApprovalStatus.draft, ApprovalStatus.approved), isFalse);
      expect(ApprovalStatus.canTransition(ApprovalStatus.draft, ApprovalStatus.closed), isFalse);
      expect(ApprovalStatus.canTransition('مسودة', ApprovalStatus.approved), isFalse);
    });

    test('allows Draft only into first review stages', () {
      expect(ApprovalStatus.canTransition(ApprovalStatus.draft, ApprovalStatus.pendingQS), isTrue);
      expect(ApprovalStatus.canTransition(ApprovalStatus.draft, ApprovalStatus.pendingQM), isTrue);
      expect(ApprovalStatus.canTransition(ApprovalStatus.draft, ApprovalStatus.pendingGM), isFalse);
    });

    test('enforces sequential multi-level approval flow', () {
      expect(ApprovalStatus.canTransition(ApprovalStatus.pendingQS, ApprovalStatus.pendingQM), isTrue);
      expect(ApprovalStatus.canTransition(ApprovalStatus.pendingQS, ApprovalStatus.approved), isFalse);
      expect(ApprovalStatus.canTransition(ApprovalStatus.pendingQM, ApprovalStatus.pendingGM), isTrue);
      expect(ApprovalStatus.canTransition(ApprovalStatus.pendingGM, ApprovalStatus.approved), isTrue);
    });

    test('locks terminal rejection states against any further transitions', () {
      for (final terminal in [ApprovalStatus.rejectedByGM, ApprovalStatus.rejectedFinal]) {
        expect(ApprovalStatus.canTransition(terminal, terminal), isFalse);
        expect(ApprovalStatus.canTransition(terminal, ApprovalStatus.draft), isFalse);
        expect(ApprovalStatus.canTransition(terminal, ApprovalStatus.pendingQM), isFalse);
        expect(ApprovalStatus.canTransition(terminal, ApprovalStatus.approved), isFalse);
        expect(ApprovalStatus.canTransition(terminal, ApprovalStatus.closed), isFalse);
      }
    });

    test('locks Closed state except into pending micro flow', () {
      expect(ApprovalStatus.canTransition(ApprovalStatus.closed, ApprovalStatus.closed), isFalse);
      expect(ApprovalStatus.canTransition(ApprovalStatus.closed, ApprovalStatus.draft), isFalse);
      expect(ApprovalStatus.canTransition(ApprovalStatus.closed, ApprovalStatus.pendingMicroQM), isTrue);
      expect(ApprovalStatus.canTransition(ApprovalStatus.closed, ApprovalStatus.awaitingMicroResults), isTrue);
    });

    test('keeps micro stage isolated from direct approval or GM rejection escape', () {
      expect(
        ApprovalStatus.canTransition(ApprovalStatus.awaitingMicroResults, ApprovalStatus.approved),
        isFalse,
      );
      expect(
        ApprovalStatus.canTransition(ApprovalStatus.awaitingMicroResults, ApprovalStatus.rejectedByGM),
        isFalse,
      );
      expect(
        ApprovalStatus.canTransition(ApprovalStatus.awaitingMicroResults, ApprovalStatus.pendingMicroQM),
        isTrue,
      );
    });
  });

  group('ApprovalStatus.rejectedByFactoryManager', () {
    test('returns false when gmDecisionBy explicitly names Quality Manager', () {
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.rejectedFinal,
          gmDecisionBy: 'أحمد سالم (مدير الجودة)',
        ),
        isFalse,
      );
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.correctiveInProgress,
          gmDecisionBy: 'Ali (Quality Manager)',
        ),
        isFalse,
      );
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.rejected,
          gmDecisionBy: 'سارة علي (QM)',
        ),
        isFalse,
      );
    });

    test('returns true for Rejected_By_GM or explicit factory manager label', () {
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.rejectedByGM,
        ),
        isTrue,
      );
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.rejectedFinal,
          gmDecisionBy: 'محمد خالد (مدير المصنع)',
        ),
        isTrue,
      );
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.rejectedFinal,
          rejectedBy: 'المدير العام',
        ),
        isTrue,
      );
    });

    test('returns false for non-rejected statuses even if gmDecisionBy is set', () {
      expect(
        ApprovalStatus.rejectedByFactoryManager(
          status: ApprovalStatus.approved,
          gmDecisionBy: 'محمد خالد (مدير المصنع)',
        ),
        isFalse,
      );
    });
  });
}
