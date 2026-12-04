import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/handover_draft.dart';
import 'package:sales_app/services/handover_draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('交账草稿保留稳定幂等键、整数分和选择集合', () async {
    final draft = HandoverDraft.start()
      ..receiptIds = ['R2', 'R1']
      ..actualAmountCents = 12345
      ..remark = '现金已清点';
    final restored = HandoverDraft.fromJson(draft.toJson());
    expect(restored.clientRequestId, draft.clientRequestId);
    expect(restored.actualAmountCents, 12345);
    expect(restored.matchesSelection(['R1', 'R2']), isTrue);
    expect(restored.matchesSelection(['R1']), isFalse);

    final store = HandoverDraftStore();
    await store.save(draft);
    expect((await store.load())?.clientRequestId, draft.clientRequestId);
    await store.clear('OTHER');
    expect(await store.load(), isNotNull);
    await store.clear(draft.clientRequestId);
    expect(await store.load(), isNull);
  });

  test('损坏或非法交账草稿不作为真实业务事实恢复', () async {
    SharedPreferences.setMockInitialValues({
      HandoverDraftStore.storageKey: '{bad json',
    });
    expect(await HandoverDraftStore().load(), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(HandoverDraftStore.storageKey), isFalse);

    expect(
      () => HandoverDraft.fromJson({
        'clientRequestId': 'REQ-1',
        'receiptIds': ['R1', 'R1'],
        'actualAmountCents': 100,
      }),
      throwsFormatException,
    );
    expect(
      () => HandoverDraft.fromJson({
        'clientRequestId': 'REQ-1',
        'receiptIds': ['R1'],
        'actualAmountCents': -1,
      }),
      throwsFormatException,
    );
    expect(
      () => HandoverDraft.fromJson({
        'clientRequestId': 'REQ-1',
        'receiptIds': ['R1'],
        'actualAmountCents': 100.5,
      }),
      throwsFormatException,
    );
  });
}
