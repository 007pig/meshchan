import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../widgets/dialog.dart';
import '../widgets/selectable_label.dart';

import 'package:flutter/services.dart';

import 'editor.dart';

class SaveDraftIntent extends Intent {
  const SaveDraftIntent();
}

enum _DraftChoice { keepLocal, reload }

Future<LeaveChoice> showDraftLeaveDialog(
  BuildContext context, {
  required bool unknown,
  bool saveUnavailable = false,
  String subject = 'draft',
  bool hiddenReview = false,
}) async =>
    await showDialog<LeaveChoice>(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: Text(
          hiddenReview
              ? 'Unresolved $subject changes'
              : unknown
              ? 'Write result unknown'
              : 'Leave this $subject?',
        ),
        content: Text(
          hiddenReview
              ? 'Choose Continue editing to review the preserved text in ${subject == "draft" ? "Drafts" : "Profiles and settings"}. Discard removes the local copy, which may be the only copy left.'
              : unknown
              ? 'The earlier save or delete may already have committed. Discard removes only local edits and cannot undo that write.'
              : saveUnavailable
              ? 'Saving is unavailable. Keep a copy of your text before discarding local edits.'
              : 'Save the current text, discard local edits, or continue editing. Any accepted write will finish first; Discard cannot undo a committed write.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () =>
                closeCurrentDialog(context, LeaveChoice.continueEditing),
            child: const Text('Continue editing'),
          ),
          TextButton(
            onPressed: () => closeCurrentDialog(context, LeaveChoice.discard),
            child: const Text('Discard'),
          ),
          if (!unknown && !saveUnavailable)
            FilledButton(
              onPressed: () => closeCurrentDialog(context, LeaveChoice.save),
              child: const Text('Save'),
            ),
        ],
      ),
    ) ??
    LeaveChoice.continueEditing;

class DraftsView extends StatelessWidget {
  const DraftsView({
    super.key,
    required this.editor,
    required this.prompt,
    this.onSave,
  });
  final DraftEditor editor;
  final LeavePrompt prompt;
  final Future<bool> Function()? onSave;

  Future<void> _prepareCopy(BuildContext context) async {
    if (!editor.beginConfirmation()) return;
    final document = editor.documentGeneration, edit = editor.editGeneration;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Prepare a new copy?'),
        content: const Text(
          'Check the saved drafts first. Saving a new copy may create a duplicate. '
          'You will still need to choose Save.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => closeCurrentDialog(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => closeCurrentDialog(context, true),
            child: const Text('Prepare copy'),
          ),
        ],
      ),
    );
    editor.endConfirmation();
    if (context.mounted &&
        confirmed == true &&
        document == editor.documentGeneration &&
        edit == editor.editGeneration) {
      editor.prepareCopy();
    }
  }

  Future<void> _delete(BuildContext context) async {
    if (!editor.beginConfirmation()) return;
    final generation = editor.documentGeneration, id = editor.baseline?.id;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete saved draft?'),
        content: Text(
          editor.dirty
              ? 'Permanently delete the saved draft and discard these unsaved local edits?'
              : 'Permanently delete this saved draft?',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => closeCurrentDialog(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => closeCurrentDialog(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    editor.endConfirmation();
    if (context.mounted &&
        confirmed == true &&
        generation == editor.documentGeneration &&
        id == editor.baseline?.id) {
      await editor.delete();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: editor,
    builder: (context, _) => Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyS, meta: true): SaveDraftIntent(),
      },
      child: Actions(
        actions: {SaveDraftIntent: _shortcut(context)},
        child: Focus(
          autofocus: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final list = _list(context);
              // EditableText owns its undo stack and throttled pushes. A new
              // document session must dispose that state, including its timer.
              // Ordinary saves/status updates keep this key and input state.
              final form = KeyedSubtree(
                key: ValueKey(editor.documentGeneration),
                child: _form(context),
              );
              final wide = constraints.maxWidth >= 680;
              return Flex(
                direction: wide ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: wide ? 240 : null,
                    height: wide ? null : 150,
                    child: list,
                  ),
                  SizedBox(
                    width: wide ? 16 : null,
                    height: wide ? null : 16,
                    child: wide ? const VerticalDivider() : const Divider(),
                  ),
                  Expanded(child: form),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _list(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: editor.canOperate ? () => editor.newDraft(prompt) : null,
            child: const Text('New'),
          ),
          TextButton(
            onPressed: editor.canOperate ? () => editor.refresh() : null,
            child: const Text('Refresh'),
          ),
        ],
      ),
      Text(
        '${editor.items.length} loaded • pages are separate snapshots',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      if (editor.loading) const LinearProgressIndicator(),
      if (editor.listError != null)
        Text(
          '${editor.items.isEmpty ? 'List read failed' : 'Refresh failed'}: ${editor.listError!.code}',
        ),
      if (!editor.loading && editor.items.isEmpty && editor.listError == null)
        const Text('No drafts in this page.'),
      Expanded(
        child: ListView(
          children: [
            for (final draft in editor.items)
              ListTile(
                key: ValueKey(draft.id),
                selected: editor.selectedId == draft.id,
                title: Text(
                  draft.title.isEmpty ? 'Untitled' : draft.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('Revision ${draft.revision}'),
                trailing: editor.canCreateCopy
                    ? IconButton(
                        tooltip: 'Inspect without replacing local text',
                        icon: const Icon(Icons.visibility_outlined),
                        onPressed: () async {
                          if (!editor.beginConfirmation()) return;
                          await showDialog<void>(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: Text('Stored revision ${draft.revision}'),
                              content: SizedBox(
                                width: 480,
                                child: SingleChildScrollView(
                                  child: SelectableLabel(
                                    '${draft.title}\n\n${draft.body}',
                                  ),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => closeCurrentDialog(context),
                                  child: const Text('Close'),
                                ),
                              ],
                            ),
                          );
                          editor.endConfirmation();
                        },
                      )
                    : null,
                onTap: editor.canOperate
                    ? () => editor.select(draft.id, prompt)
                    : null,
              ),
          ],
        ),
      ),
      if (editor.nextCursor != null)
        TextButton(
          onPressed: editor.canOperate && !editor.loading
              ? () => editor.refresh(more: true)
              : null,
          child: const Text('Load more'),
        ),
    ],
  );

  CallbackAction<SaveDraftIntent> _shortcut(BuildContext context) {
    final save = _save;
    return CallbackAction<SaveDraftIntent>(
      onInvoke: (_) {
        if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
          save?.call();
        }
        return null;
      },
    );
  }

  VoidCallback? get _save {
    if (!editor.canSave) return null;
    final document = editor.documentGeneration;
    return () {
      if (document == editor.documentGeneration && editor.canSave) {
        unawaited(onSave?.call() ?? editor.save());
      }
    };
  }

  Widget _form(BuildContext context) => ListView(
    children: [
      Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton(onPressed: _save, child: const Text('Save')),
          TextButton(
            onPressed:
                editor.canOperate &&
                    editor.baseline != null &&
                    !editor.pending &&
                    !editor.unknown &&
                    !editor.reading
                ? () => _delete(context)
                : null,
            child: const Text('Delete'),
          ),
          Text(editor.status),
        ],
      ),
      if (editor.baseline != null)
        Text('Revision ${editor.baseline!.revision}'),
      if (editor.reading) const LinearProgressIndicator(),
      if (editor.readError != null)
        Text('Document read failed: ${editor.readError!.code}'),
      if (editor.notice != null) Text(editor.notice!),
      if (editor.unknownNotice != null) Text(editor.unknownNotice!),
      if (editor.review case final result?) Text(result),
      if (editor.canRetryReview)
        TextButton(
          onPressed: editor.canOperate && !editor.reading
              ? editor.retryReview
              : null,
          child: const Text('Check stored draft again'),
        ),
      if (editor.canCreateCopy)
        TextButton(
          onPressed: editor.canOperate ? () => _prepareCopy(context) : null,
          child: const Text('Prepare a new copy'),
        ),
      if (editor.error?.code == 'conflict')
        Wrap(
          spacing: 8,
          children: [
            const Text('Version conflict. Your local text is retained.'),
            TextButton(
              onPressed: editor.canOperate ? editor.inspectStored : null,
              child: const Text('View stored version'),
            ),
          ],
        ),
      if (editor.error?.code == 'not_found')
        const Text(
          'This saved record no longer exists. Local text is retained.',
        ),
      if (editor.storedVersion case final stored?)
        TextButton(
          onPressed: () async {
            if (!editor.beginConfirmation()) return;
            final generation = editor.documentGeneration;
            final edit = editor.editGeneration;
            final choice = await showDialog<_DraftChoice>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text('Stored revision ${stored.revision}'),
                content: SizedBox(
                  width: 480,
                  child: SingleChildScrollView(
                    child: SelectableLabel(
                      [
                        stored.title,
                        stored.body,
                        'Reload replaces your local text and adopts this revision.',
                        if (editor.unknown) 'Keep local edits allows a later Save to overwrite the stored draft.',
                      ].join('\n\n'),
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    autofocus: true,
                    onPressed: () => closeCurrentDialog(context),
                    child: Text(editor.unknown ? 'Cancel' : 'Continue editing'),
                  ),
                  if (editor.unknown)
                    TextButton(
                      onPressed: () =>
                          closeCurrentDialog(context, _DraftChoice.keepLocal),
                      child: const Text('Keep local edits'),
                    ),
                  FilledButton(
                    onPressed: () =>
                        closeCurrentDialog(context, _DraftChoice.reload),
                    child: const Text('Reload'),
                  ),
                ],
              ),
            );
            editor.endConfirmation();
            if (context.mounted &&
                choice != null &&
                generation == editor.documentGeneration &&
                edit == editor.editGeneration) {
              if (choice == _DraftChoice.keepLocal) {
                editor.keepLocalEdits(stored);
              } else {
                editor.reloadInspected(stored);
              }
            }
          },
          child: Text('Inspect stored revision ${stored.revision} / Reload'),
        ),
      if (editor.hasDocument) ...[
        Text('Body UTF-8 bytes: ${editor.bodyUtf8Bytes}'),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('draft-title'),
          controller: editor.title,
          // Keep focus on outside pointer-down: buttons must check the current
          // marked text before any modal can take focus, even before a rebuild.
          onTapOutside: (_) {},
          readOnly:
              editor.deleting ||
              editor.deciding ||
              editor.quitting ||
              editor.reading,
          minLines: 1,
          maxLines: 3,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(
            labelText: 'Title',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          key: const ValueKey('draft-body-container'),
          height: 300,
          child: TextField(
            key: const ValueKey('draft-body'),
            controller: editor.body,
            onTapOutside: (_) {},
            readOnly:
                editor.deleting ||
                editor.deciding ||
                editor.quitting ||
                editor.reading,
            maxLines: null,
            expands: true,
            keyboardType: TextInputType.multiline,
            textAlignVertical: TextAlignVertical.top,
            decoration: const InputDecoration(
              labelText: 'Body',
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ],
    ],
  );
}
