import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show CompanionTransportKind, TcpTarget, UsbSerialTarget;

import '../widgets/dialog.dart';
import '../drafts/view.dart';
import '../profiles/choice.dart';
import '../profiles/write_review.dart';
import '../runtime/controller.dart';
import '../widgets/selectable_label.dart';
import 'connection_editor.dart';
import 'model.dart';

extension on CompanionTransportKind {
  String get label => switch (this) {
    CompanionTransportKind.usbSerial => 'USB',
    CompanionTransportKind.tcp => 'TCP',
    CompanionTransportKind.ble => 'BLE',
  };
}

class SavedConnections extends StatefulWidget {
  const SavedConnections({super.key, required this.model, this.onOpen});
  final DeviceModel model;
  final VoidCallback? onOpen;

  @override
  State<SavedConnections> createState() => _SavedConnectionsState();
}

class _SavedConnectionsState extends State<SavedConnections> {
  DeviceModel get model => widget.model;
  ConnectionSession get session => model.connections!;
  ConnectionEditor get editor => model.connectionEditor;
  bool get enabled => editor.available && model.allowAction();
  bool get canBrowse =>
      enabled ||
      editor.unknown &&
          !editor.quitting &&
          !model.composing &&
          model.runtime.ordinaryAdmissionOpen;
  bool _requested = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(SavedConnections oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (model != oldWidget.model) _requested = false;
    _load();
  }

  void _load() {
    if (_requested || !model.runtime.ordinaryAdmissionOpen) return;
    _requested = true;
    final owner = editor;
    if (owner.recoveredCatalog) {
      owner.recoveredCatalog = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && owner == editor) {
        unawaited(owner.refresh());
      }
    });
  }

  Future<void> _review() async {
    final owner = editor;
    if (model.composing || owner.confirming || owner.quitting) return;
    owner.confirming = true;
    try {
      final result = await reviewChanges(
        context,
        description: owner.reviewDetails,
        canKeep: owner.canKeep,
        canDiscard: true,
        newCopy: owner.stored == null,
      );
      if (!mounted || owner != editor || result == null) return;
      owner.confirming = false;
      owner.resolveReview(result);
    } finally {
      owner.confirming = false;
    }
  }

  void _begin({SavedConnection? row, bool copy = false}) {
    if (!enabled) return;
    final type = switch (row?.content) {
      UsbConnectionContent() => CompanionTransportKind.usbSerial,
      TcpConnectionContent() => CompanionTransportKind.tcp,
      BleConnectionContent() => CompanionTransportKind.ble,
      null =>
        copy && model.mode == DeviceConnectionMode.tcp
            ? CompanionTransportKind.tcp
            : CompanionTransportKind.usbSerial,
    };
    editor.begin(
      type,
      row: row,
      manualPath: copy && type == CompanionTransportKind.usbSerial
          ? model.selected
          : null,
      manualHost: copy && type == CompanionTransportKind.tcp
          ? model.host.text
          : null,
      manualPort: copy && type == CompanionTransportKind.tcp
          ? model.port.text
          : null,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && editor.editing) Scrollable.ensureVisible(context);
    });
  }

  Future<void> _open(SavedConnection row) async {
    if (!enabled || !model.canChooseTarget || session.changing(row.id)) return;
    final request = session.read(row.id);
    // Reveal the loading state now. A later reply must not scroll a user
    // away from a different action or editor.
    widget.onOpen?.call();
    try {
      await request;
    } catch (_) {
      // Only the session knows whether a read failure is still current.
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = session.page;
    final copy =
        session.phase == ConnectionPhase.manual &&
        (model.selectedTarget is UsbSerialTarget ||
            model.selectedTarget is TcpTarget);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text(
          'Saved connections',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (editor.notice case final notice?)
          Semantics(liveRegion: true, child: Text(notice)),
        if (editor.review case final message?) ...[
          Text(message),
          if (editor.unknown)
            TextButton(
              onPressed:
                  !model.composing &&
                      !editor.quitting &&
                      model.runtime.ordinaryAdmissionOpen
                  ? _review
                  : null,
              child: const Text('Review stored data'),
            ),
        ],
        if (editor.editing) _form(),
        if (!editor.editing && editor.pending)
          const Text('Deleting connection…'),
        if (!editor.pending && (!editor.editing || editor.unknown)) ...[
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonal(
                key: const ValueKey('connection-new'),
                onPressed: enabled && !session.creating ? () => _begin() : null,
                child: const Text('New connection'),
              ),
              if (copy)
                TextButton(
                  key: const ValueKey('connection-copy'),
                  onPressed: enabled && !session.creating
                      ? () => _begin(copy: true)
                      : null,
                  child: const Text('Save manual settings as new'),
                ),
            ],
          ),
          if (editor.loading || !_requested)
            const Text('Loading saved connections…')
          else if (editor.listFailed || page == null) ...[
            Text(
              editor.listFailed
                  ? 'Could not refresh the saved list.'
                  : 'Saved list unavailable.',
            ),
            TextButton(
              key: const ValueKey('connection-retry'),
              onPressed: canBrowse ? editor.refresh : null,
              child: const Text('Retry list'),
            ),
          ] else if (page.items.isEmpty)
            const Text('No saved connections yet.')
          else ...[
            if (editor.pageNumber > 1 || page.nextCursor != null)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    key: const ValueKey('connection-previous'),
                    onPressed: canBrowse && editor.pageNumber > 1
                        ? () => editor.refresh(previous: true)
                        : null,
                    child: const Text('Previous'),
                  ),
                  Text('Page ${editor.pageNumber}'),
                  TextButton(
                    key: const ValueKey('connection-next'),
                    onPressed: canBrowse && page.nextCursor != null
                        ? () => editor.refresh(next: true)
                        : null,
                    child: const Text('Next'),
                  ),
                ],
              ),
            for (final (index, row) in page.items.indexed) _row(row, index + 1),
          ],
        ],
      ],
    );
  }

  Widget _row(SavedConnection row, int number) {
    final content = row.content;
    final detail = connectionDetail(content);
    final label = connectionPosition(number, editor.pageNumber);
    final active = session.candidate?.id == row.id;
    final editable = enabled && !session.changing(row.id);
    Widget action(String name, VoidCallback? callback) => TextButton(
      key: ValueKey('connection-${name.toLowerCase()}-${row.id.value}'),
      onPressed: callback,
      child: Text(
        name,
        semanticsLabel: '$name ${content.name}, $detail, $label',
      ),
    );
    return Padding(
      key: ValueKey('connection-row-${row.id.value}'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableLabel('$number. ${content.name}'),
          SelectableLabel(detail),
          if (row.id == editor.saved) const Text('Just saved'),
          if (active)
            Text(
              session.source == null
                  ? 'Current configuration'
                  : 'Current selection',
            ),
          Wrap(
            children: [
              action(
                'Open',
                editable && model.canChooseTarget ? () => _open(row) : null,
              ),
              action('Edit', editable ? () => _begin(row: row) : null),
              action(
                'Delete',
                editable
                    ? () {
                        if (enabled) {
                          unawaited(
                            editor.delete(
                              row,
                              () => _confirm(row, label, detail),
                            ),
                          );
                        }
                      }
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<bool> _confirm(
    SavedConnection row,
    String label,
    String detail,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Delete saved connection?'),
          content: Text(
            '$label\n${row.content.name}\n$detail\n\n'
            'Deleting clears this configuration from the current selection and next launch if it matches. Active tasks continue.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('connection-cancel-delete'),
              autofocus: true,
              onPressed: () => closeCurrentDialog(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('connection-confirm-delete'),
              onPressed: () => closeCurrentDialog(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ) ??
      false;

  Widget _form() {
    final e = editor;
    final session = e.session;
    Widget field(
      String key,
      String label,
      TextEditingController input,
      String? error,
    ) => Padding(
      key: ValueKey('connection-$key-field'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextField(
        key: ValueKey('connection-$key'),
        controller: input,
        autocorrect: false,
        enableSuggestions: false,
        onTapOutside: (_) {},
        readOnly: e.quitting || e.deciding || e.confirming || e.pending,
        minLines: 1,
        maxLines: 3,
        decoration: InputDecoration(
          labelText: label,
          errorText: error,
          errorMaxLines: 4,
          border: const OutlineInputBorder(),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(e.baseline == null ? 'New connection' : 'Edit connection'),
        const Text(
          'Saving does not connect. Changing the current configuration requires a new confirmation.',
        ),
        GuardedChoice<CompanionTransportKind>(
          key: const ValueKey('connection-type'),
          label: 'Type: ${e.kind.label}',
          choices: [
            for (final type in CompanionTransportKind.values)
              (value: type, label: type.label),
          ],
          enabled: enabled,
          allowOpen: () => enabled && e == editor && e.editing,
          onSelected: e.changeType,
        ),
        field('name', 'Name', e.name, e.nameError),
        if (e.kind == CompanionTransportKind.usbSerial)
          field('path', 'USB port path', e.path, e.pathError)
        else if (e.kind == CompanionTransportKind.tcp) ...[
          field('host', 'Host', e.host, e.hostError),
          field('port', 'Port', e.port, e.portError),
        ] else
          field('hint', 'Recognition hint (optional)', e.hint, e.hintError),
        if (e.composing) const Text('Finish composing text before continuing.'),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              key: const ValueKey('connection-save'),
              onPressed: enabled && e.canSave
                  ? () {
                      if (mounted && session == e.session && enabled) {
                        unawaited(e.save());
                      }
                    }
                  : null,
              child: Text(e.pending ? 'Saving…' : 'Save connection'),
            ),
            TextButton(
              key: const ValueKey('connection-cancel'),
              onPressed:
                  model.composing || e.pending || e.deciding || e.quitting
                  ? null
                  : () {
                      if (mounted && session == e.session && !model.composing) {
                        unawaited(
                          e.leave(
                            ({required bool unknown}) => showDraftLeaveDialog(
                              context,
                              unknown: unknown,
                              saveUnavailable:
                                  !model.runtime.ordinaryAdmissionOpen,
                              subject: 'connection',
                            ),
                          ),
                        );
                      }
                    },
              child: const Text('Cancel'),
            ),
          ],
        ),
      ],
    );
  }
}
