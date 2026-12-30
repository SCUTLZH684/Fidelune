import 'package:fidelune/platform/request_id.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('newRequestId produces lowercase v4 identifiers', () {
    final ids = List<String>.generate(64, (_) => newRequestId());
    for (final id in ids) {
      expect(isRequestId(id), isTrue, reason: id);
      expect(id, id.toLowerCase());
    }
    expect(ids.toSet().length, ids.length);
  });

  test('isRequestId rejects malformed values', () {
    expect(isRequestId(''), isFalse);
    expect(isRequestId('not-a-uuid'), isFalse);
    expect(
      isRequestId('550E8400-E29B-41D4-A716-446655440000'),
      isFalse,
      reason: '大写不接受',
    );
    expect(
      isRequestId('550e8400-e29b-11d4-a716-446655440000'),
      isFalse,
      reason: '版本位必须为 4',
    );
    expect(
      isRequestId('550e8400-e29b-41d4-c716-446655440000'),
      isFalse,
      reason: '变体位必须为 8/9/a/b',
    );
    expect(isRequestId('550e8400e29b41d4a716446655440000'), isFalse);
  });
}
