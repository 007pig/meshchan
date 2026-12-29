import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/view.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';

import 'support/draft_runtime.dart';

Future<LeaveChoice> _discard({required bool unknown}) async =>
    LeaveChoice.discard;
const _lost = RuntimeFault(host: CoordinationFault.requestUnknown);

void main() {
  late DraftRuntime old, next;
  late DraftEditor source, editor;
  setUp(() {
    old = DraftRuntime();
    next = DraftRuntime();
    source = DraftEditor(old);
    editor = DraftEditor(next);
    old.records['one'] = draft('one', body: 'A');
    old.onSave = (_) => Future.error(_lost);
    old.onDelete = (_, _) => Future.error(_lost);
  });
  tearDown(() async {
    editor.dispose();
    source.dispose();
    await old.states.close();
    await next.states.close();
  });

  Future<void> loseSave([String submitted = 'B']) async {
    await source.select('one', _discard);
    source.body.text = submitted;
    expect(await source.save(), isFalse);
    source.body.text = 'C';
  }

  test('Discard follows the verified revision until the next edit', () async {
    await loseSave();
    expect(await source.leave(_discard), isTrue);
    expect(source.body.text, 'A');
    next.records['one'] = draft('one', revision: 2, body: 'B');
    await editor.recoverFrom(source);
    editor.captureFrom(source);
    expect(editor.body.text, 'B');
    expect(editor.baseline!.revision, 2);
    expect(editor.needsDecision, isFalse);
    expect(next.writes, isEmpty);

    // Typing the original value again is an intentional change.
    source.body.text = 'new';
    source.body.text = 'A';
    editor.captureFrom(source);
    expect(editor.body.text, 'A');
    expect(editor.dirty, isTrue);
  });

  test('Discard survives a failed verification and retry', () async {
    await loseSave();
    expect(await source.leave(_discard), isTrue);
    next.onRead = (_) =>
        Future.error(const RuntimeFault(core: CoreErrorCode.storageReadFailed));
    await editor.recoverFrom(source);
    expect(editor.canRetryReview, isTrue);
    next.onRead = null;
    next.records['one'] = draft('one', revision: 2, body: 'B');
    await editor.retryReview();
    expect(editor.body.text, 'B');
    expect(editor.needsDecision, isFalse);
    expect(next.writes, isEmpty);
  });

  test('A later edit survives a cross-page read and publication', () async {
    await loseSave();
    final arrived = Completer<String>();
    final reply = Completer<DraftSnapshot>();
    next.records['other'] = draft('other', body: 'B');
    next.onRead = (id) {
      arrived.complete(id);
      return reply.future;
    };
    final recovering = editor.recoverFrom(source);
    expect(await arrived.future, 'one');
    const value = TextEditingValue(
      text: '中文 \r\n ',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    source.body.value = value;
    reply.complete(draft('one', revision: 2, body: 'B'));
    await recovering;
    expect(editor.body.value, value);
    expect(editor.composing, isTrue);
    expect(await editor.save(), isFalse);
    source.body.value = value.copyWith(composing: TextRange.empty);
    source.title.text = ' \n';
    editor.captureFrom(source);
    expect(editor.body.value, source.body.value);
    expect(editor.title.value, source.title.value);
    expect(editor.dirty, isTrue);
    expect(editor.baseline!.revision, 2);
    expect(next.writes, isEmpty);
    expect(await editor.save(), isTrue);
    expect(next.writes.single.expectedRevision, 2);
    expect(next.writes.single.id, 'one');
  });

  for (final submitted in ['A', 'B']) {
    test(
      'Unchanged storage after submitting $submitted keeps revision 1',
      () async {
        await loseSave(submitted);
        next.records.addAll(old.records);
        await editor.recoverFrom(source);
        expect(
          editor.review,
          contains(submitted == 'A' ? 'matches' : 'unchanged'),
        );
        expect(editor.canSave, isTrue);
        expect(editor.body.text, 'C');
        expect(next.writes, isEmpty);
        expect(await editor.save(), isTrue);
        expect(next.writes.single.expectedRevision, 1);
      },
    );
  }

  test(
    'Read failure retains the submitted copy until a successful check',
    () async {
      await loseSave();
      next.onRead = (_) => Future.error(
        const RuntimeFault(core: CoreErrorCode.storageReadFailed),
      );
      await editor.recoverFrom(source);
      expect(editor.uncertainSave!.body, 'B');
      expect(editor.canRetryReview, isTrue);
      expect(editor.canCreateCopy, isFalse);
      expect(await editor.save(), isFalse);
      expect(await editor.delete(), isFalse);
      next.onRead = null;
      next.records['one'] = draft('one', revision: 2, body: 'B');
      await editor.retryReview();
      expect(editor.baseline!.revision, 2);
      expect(editor.unknown, isFalse);
      expect(editor.body.text, 'C');
      expect(next.writes, isEmpty);
    },
  );

  test('Missing after delete permits only an explicit new copy', () async {
    await source.select('one', _discard);
    source.body.text = '';
    expect(await source.delete(), isFalse);
    next.onRead = (_) =>
        Future.error(const RuntimeFault(core: CoreErrorCode.notFound));
    await editor.recoverFrom(source);
    expect(editor.uncertainDeleteId, 'one');
    expect(editor.review, contains('absent'));
    expect(await editor.save(), isFalse);
    expect(await editor.delete(), isFalse);
    editor.prepareCopy();
    expect(editor.body.text, isEmpty);
    expect(next.deletes, isEmpty);
    expect(next.writes, isEmpty);
    expect(await editor.save(), isTrue);
    expect(next.writes.single.id, isNull);
  });

  test(
    'A matching row without a returned ID remains unknown across recoveries',
    () async {
      await source.newDraft(_discard);
      source.title.text = 'new';
      expect(await source.save(), isFalse);
      next.records['same'] = draft('same', title: 'new');
      await editor.recoverFrom(source);
      final third = DraftEditor(next);
      addTearDown(third.dispose);
      await third.recoverFrom(editor);
      expect(third.baseline, isNull);
      expect(third.canSave, isFalse);
      expect(await third.save(), isFalse);
      expect(
        await third.leave(({required unknown}) async => LeaveChoice.save),
        isFalse,
      );
      expect(next.writes, isEmpty);
      expect(await third.select('same', _discard), isTrue);
      expect(third.baseline!.id, 'same');
      expect(third.unknown, isFalse);
    },
  );

  test('Keeping local edits authorizes only a later explicit Save', () async {
    await loseSave();
    next.records['one'] = draft('one', revision: 2, body: 'other');
    await editor.recoverFrom(source);
    expect(await editor.save(), isFalse);
    editor.keepLocalEdits(editor.storedVersion!);
    expect(editor.body.text, 'C');
    expect(editor.dirty, isTrue);
    expect(next.writes, isEmpty);
    expect(await editor.save(), isTrue);
    expect(next.writes.single.expectedRevision, 2);
  });

  testWidgets(
    'Only a current Reload confirmation adopts a conflicting revision',
    (tester) async {
      await loseSave();
      next.records['one'] = draft('one', revision: 3, body: 'B');
      await editor.recoverFrom(source);
      expect(editor.baseline!.revision, 1);
      expect(editor.body.text, 'C');
      expect(await editor.save(), isFalse);
      expect(await editor.delete(), isFalse);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DraftsView(editor: editor, prompt: _discard),
          ),
        ),
      );
      for (final stale in [true, false]) {
        await tester.tap(find.textContaining('Inspect stored revision'));
        await tester.pumpAndSettle();
        if (stale) editor.body.text = 'later';
        await tester.tap(find.text('Reload'));
        await tester.pumpAndSettle();
        expect(editor.body.text, stale ? 'later' : 'B');
        expect(editor.canSave, !stale);
        expect(editor.baseline!.revision, stale ? 1 : 3);
      }
      expect(next.writes, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
