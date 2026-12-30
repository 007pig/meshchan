import 'package:material_ui/material_ui.dart';
import 'package:meshchan_core/meshchan_core.dart';

import '../runtime/protocol.dart';
import '../widgets/dialog.dart';
import 'connection_editor.dart';
import 'model.dart';

/// Native Escape should target this picker only while its route is on top.
final class SwitchDialogOpened extends Notification {
  SwitchDialogOpened(this.route);
  final DialogRoute<void> route;
}

/// Both pages use the same operation identity. Only the picker draft is local.
class TargetSwitch extends StatelessWidget {
  const TargetSwitch({
    super.key,
    required this.model,
    this.composing = false,
    this.onDevice = true,
  });

  final DeviceModel model;
  final bool composing, onDevice;

  @override
  Widget build(BuildContext context) {
    final identity = model.switchIdentity;
    final destination = onDevice
        ? model.switchDestination
        : model.destinationSummary;
    final version = model.switchVersion;
    final refreshing = model.switchAfterRefresh;
    final enabled = !composing && model.allowAction();
    if (identity == null && destination == null && model.switchNotice == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (destination != null) ...[
          Semantics(liveRegion: true, child: Text('Next: $destination')),
          Text(
            refreshing
                ? 'Canceling this switch leaves Refresh running.'
                : 'Canceling this switch will not restart the operation.',
          ),
        ],
        if (model.switchNotice case final notice?)
          Semantics(liveRegion: true, child: Text(notice)),
        Wrap(
          spacing: 8,
          children: [
            if (identity != null)
              TextButton(
                onPressed: !enabled
                    ? null
                    : () {
                        if (!context.mounted ||
                            ModalRoute.isCurrentOf(context) == false ||
                            model.switchIdentity != identity ||
                            !model.allowAction()) {
                          return;
                        }
                        final operation = onDevice
                            ? model.switchOperation
                            : 'Review the original target on Device.';
                        final route = DialogRoute<void>(
                          context: context,
                          builder: (_) => _Picker(
                            model: model,
                            onDevice: onDevice,
                            identity: identity,
                            operation: operation,
                            refreshing: refreshing,
                            changing: destination != null,
                          ),
                        );
                        Navigator.of(context).push(route);
                        SwitchDialogOpened(route).dispatch(context);
                      },
                child: Text(
                  destination != null
                      ? 'Change destination'
                      : refreshing
                      ? 'Switch after Refresh…'
                      : 'Stop and switch…',
                ),
              ),
            if (destination != null)
              TextButton(
                onPressed: enabled ? () => model.cancelSwitch(version) : null,
                child: const Text('Cancel switch'),
              ),
          ],
        ),
      ],
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({
    required this.model,
    required this.onDevice,
    required this.identity,
    required this.operation,
    required this.refreshing,
    required this.changing,
  });
  final DeviceModel model;
  final Record identity;
  final String operation;
  final bool refreshing, onDevice;
  final bool changing;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  DeviceModel get model => widget.model;
  late Future<ConnectionPage> _page = model.switchPage();
  final _cursors = <LocalId?>[null];
  DeviceConnectionMode? _manual;
  ({SavedConnection row, int? revision, String label, String position})? _saved;

  bool get _current => model.switchIdentity == widget.identity;

  int _revision = 0;

  void _confirm(int revision) {
    if (!mounted ||
        _revision != revision ||
        ModalRoute.isCurrentOf(context) != true ||
        !_current ||
        !model.allowAction()) {
      return;
    }
    final choice = _saved;
    final manual = _manual;
    Navigator.pop(context);
    model.stopAndSwitch(
      widget.identity,
      manual: manual,
      saved: choice?.row,
      revision: choice?.revision,
      savedLabel: choice == null
          ? null
          : '${choice.row.content.name} · ${connectionDetail(choice.row.content)}\n${choice.position}',
      position: choice?.position,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final selected = _saved != null || _manual != null;
      final revision = _revision;
      return AlertDialog(
        scrollable: true,
        title: Text(
          widget.changing
              ? 'Change destination'
              : widget.refreshing
              ? 'Switch after Refresh?'
              : 'Stop and switch?',
        ),
        content: SizedBox(
          width: 440,
          child: !_current
              ? const Text(
                  'This request has expired. Review the current operation.',
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.operation),
                    const SizedBox(height: 8),
                    if (selected) ...[
                      Text(
                        'Next: ${_saved?.label ?? _label(_manual!)}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      if (widget.refreshing)
                        const Text(
                          'USB Refresh cannot stop early. Wait for it to finish before changing the target.',
                        )
                      else
                        Text(
                          widget.changing
                              ? 'Only the destination changes. The stop request stays in effect.'
                              : 'Stop this operation and wait for cleanup. Commands already sent cannot be recalled.',
                        ),
                      const Text(
                        'Review the new choice on Device. Nothing connects or starts automatically.',
                      ),
                    ] else ...[
                      const Text('Choose a destination to review.'),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final mode in DeviceConnectionMode.values)
                            if (mode != DeviceConnectionMode.ble ||
                                model.supportsBleDiscovery)
                              TextButton(
                                onPressed: () => setState(() => _manual = mode),
                                child: Text(_label(mode)),
                              ),
                        ],
                      ),
                      if (model.connections != null)
                        FutureBuilder(
                          future: _page,
                          builder: (context, snapshot) {
                            if (snapshot.connectionState !=
                                ConnectionState.done) {
                              return const Text('Loading saved connections…');
                            }
                            if (snapshot.hasError) {
                              return TextButton(
                                onPressed: () => setState(_reload),
                                child: const Text(
                                  'Could not load saved connections. Try again',
                                ),
                              );
                            }
                            return _list(snapshot.requireData);
                          },
                        ),
                    ],
                  ],
                ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => closeCurrentDialog(context),
            child: const Text('Dismiss'),
          ),
          if (_current && selected) ...[
            TextButton(
              onPressed: () => setState(() {
                ++_revision;
                _manual = null;
                _saved = null;
              }),
              child: const Text('Back'),
            ),
            FilledButton(
              onPressed: () => _confirm(revision),
              child: Text(
                widget.changing
                    ? 'Update destination'
                    : widget.refreshing
                    ? 'Switch after Refresh'
                    : 'Stop and switch',
              ),
            ),
          ],
        ],
      );
    },
  );

  void _reload() => _page = model.switchPage(after: _cursors.last);

  Widget _list(ConnectionPage page) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Divider(),
      Text(
        page.items.isEmpty ? 'No saved connections here.' : 'Saved connections',
      ),
      if (_cursors.length > 1 || page.nextCursor != null)
        Wrap(
          children: [
            if (_cursors.length > 1)
              TextButton(
                onPressed: () => setState(() {
                  _cursors.removeLast();
                  _reload();
                }),
                child: const Text('Previous'),
              ),
            if (page.nextCursor case final cursor?)
              TextButton(
                onPressed: () => setState(() {
                  _cursors.add(cursor);
                  _reload();
                }),
                child: const Text('Next'),
              ),
          ],
        ),
      for (final (index, row) in page.items.indexed)
        _row(row, page.revisions[row.id], index + 1),
    ],
  );

  Widget _row(SavedConnection row, int? revision, int number) {
    final position = connectionPosition(number, _cursors.length);
    final detail = widget.onDevice ? ' · ${connectionDetail(row.content)}' : '';
    final label = '${row.content.name}$detail\n$position';
    return TextButton(
      key: ValueKey('switch-${row.id.value}'),
      onPressed: () => setState(() {
        _saved = (
          row: row,
          revision: revision,
          label: label,
          position: position,
        );
      }),
      child: Text(label),
    );
  }

  String _label(DeviceConnectionMode mode) =>
      'Manual ${mode.name.toUpperCase()}';
}
