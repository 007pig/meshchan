import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import 'widgets/selectable_label.dart';

import 'probe_request.dart';
import 'desktop/commands.dart';
import 'profiles/navigation.dart';

import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';

import 'drafts/editor.dart';
import 'device/view.dart';
import 'device/switch_view.dart';
import 'history/diagnostics_panel.dart';
import 'profiles/view.dart';
import 'drafts/view.dart';
import 'drafts/quit_coordinator.dart';
import 'runtime/controller.dart';
import 'runtime/protocol.dart';
import 'runtime/recovery.dart';

typedef PlatformProbe = Future<Map<String, Object?>> Function(
  ProbeRequest request,
);

/// Navigation owns no core resources. The injected boundary is invoked once,
/// only for an explicitly validated developer request.
class MeshchanApp extends StatelessWidget {
  const MeshchanApp({
    super.key,
    this.request,
    required this.probe,
    this.runtime,
    this.quitCoordinator,
    this.desktopCommands,
    this.recovery,
  });
  final RuntimeRecovery? recovery;
  final DesktopCommands? desktopCommands;
  final ProbeRequest? request;
  final PlatformProbe probe;
  final AppRuntime? runtime;
  final DraftQuitCoordinator? quitCoordinator;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Meshchan',
    navigatorObservers: [if (desktopCommands != null) desktopCommands!.routes],
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorSchemeSeed: const Color(0xff326b61),
      useMaterial3: true,
    ),
    home: recovery != null
        ? ListenableBuilder(
            listenable: recovery!,
            builder: (_, _) {
              final session = recovery!;
              return _Navigation(
                key: ObjectKey(session.documents),
                runtime: session.documents.runtime,
                quitCoordinator: session.documents,
                recovery: session,
                commands: desktopCommands,
              );
            },
          )
        : request == null
        ? _Navigation(
            runtime: runtime,
            quitCoordinator: quitCoordinator,
            commands: desktopCommands,
          )
        : _ProbeView(request: request!, probe: probe),
  );
}

class _Navigation extends StatefulWidget {
  const _Navigation({
    super.key,
    this.recovery,
    required this.runtime,
    this.quitCoordinator,
    this.commands,
  });
  final RuntimeRecovery? recovery;
  final DesktopCommands? commands;
  final AppRuntime? runtime;
  final DraftQuitCoordinator? quitCoordinator;
  @override
  State<_Navigation> createState() => _NavigationState();
}

class _NavigationState extends State<_Navigation> {
  var selected = 0;
  bool navigating = false;
  int _pageVersion = 0;
  bool get ownsCommands =>
      mounted &&
      commands.capture == _capture &&
      (widget.recovery == null || widget.recovery!.documents == quit);

  Record get _commandScope =>
      (commands.routes.revision, commands.sheetScope, _documentScope);

  Record get _documentScope => (
    _pageVersion,
    selected,
    auxiliary?.page,
    quit?.editor.documentGeneration,
    quit?.profiles.session,
    quit?.device.connectionEditor.session,
  );

  DesktopAction _capture() {
    final scope = _commandScope;
    return (command) async {
      if (!ownsCommands || commands.sheetActive || scope != _commandScope) {
        return false;
      }
      return dispatch(command);
    };
  }

  late final DesktopCommands commands;
  ProfilesNavigation? auxiliary;
  Listenable? commandSources;
  DialogRoute<void>? _switchDialog;
  bool get current =>
      ownsCommands &&
      widget.recovery?.quitting != true &&
      widget.recovery?.busy != true &&
      ModalRoute.of(context)?.isCurrent == true &&
      !commands.sheetActive;
  bool get canNavigate =>
      current &&
      !navigating &&
      auxiliary?.busy != true &&
      quit?.editor.quitting == false &&
      quit?.editor.deciding == false &&
      quit?.editor.confirming == false &&
      quit?.profiles.confirming == false &&
      quit?.profiles.deciding == false &&
      quit?.history.confirming == false &&
      quit?.device.connectionEditor.confirming == false &&
      quit?.device.connectionEditor.deciding == false &&
      quit != null;
  bool get canSave =>
      current &&
      !navigating &&
      auxiliary?.busy != true &&
      widget.runtime?.ordinaryAdmissionOpen == true &&
      quit != null &&
      switch (selected) {
        0 => quit!.editor.canSave && !quit!.editor.composing,
        1 => !quit!.device.composing && quit!.device.connectionEditor.canSave,
        3 =>
          auxiliary?.page != 2 &&
              quit!.profiles.hasDocument &&
              quit!.profiles.canOperate &&
              !quit!.profiles.composing,
        _ => false,
      };

  Future<bool> save() async {
    if (!current ||
        navigating ||
        auxiliary?.busy == true ||
        widget.runtime?.ordinaryAdmissionOpen != true) {
      return false;
    }
    // Existing editors handle marked text themselves and show a reminder.
    if (selected == 0 && quit!.editor.canSave) return quit!.editor.save();
    if (selected == 1 && !quit!.device.composing) {
      return quit!.device.connectionEditor.save();
    }
    if (selected == 3 &&
        auxiliary?.page != 2 &&
        quit!.profiles.hasDocument &&
        quit!.profiles.canOperate) {
      return quit!.profiles.save();
    }
    return false;
  }

  Future<bool> _leaveCurrent() =>
      quit!.leaveCurrent(prompt, draftVisible: selected == 0);

  Future<bool> dispatch(String command) async {
    if (command == 'save') return save();
    if (command == 'cancelDialog') {
      if (!mounted ||
          commands.sheetActive ||
          ModalRoute.of(context)?.isCurrent != false ||
          !commands.canCancelDialog) {
        return false;
      }
      Navigator.of(context)
          .pop(); // Null means Continue/Cancel in existing dialogs.
      return true;
    }
    if (command != 'settings' || !canNavigate) return false;
    navigating = true;
    commands.refresh();
    try {
      final source = selected;
      if (source != 3 && !await _leaveCurrent()) return false;
      if (!mounted || !current || quit!.editor.quitting) return false;
      final document = quit!.editor.documentGeneration;
      final draftId = quit!.editor.selectedId;
      if (!await auxiliary!.open(1, prompt)) return false;
      if (!mounted || !current || quit!.editor.quitting) return false;
      if (source != 3) {
        // The source page stays editable while Settings loads. A replacement
        // document cancels this navigation; new edits/composition require a new
        // live departure decision before the visible editor can be unmounted.
        if (selected != source ||
            (source == 0 &&
                (quit!.editor.documentGeneration != document ||
                    quit!.editor.selectedId != draftId ||
                    quit!.editor.reading))) {
          return false;
        }
        if (!await _leaveCurrent()) return false;
        if (!mounted || !current || quit!.editor.quitting) return false;
      }
      quit!.auxiliaryActive = true;
      ++_pageVersion;
      setState(() => selected = 3);
      return true;
    } finally {
      navigating = false;
      commands.refresh();
    }
  }

  StreamSubscription<RuntimeSnapshot>? states;
  RuntimeSnapshot? state;
  AppLifecycleListener? lifecycle;
  DraftQuitCoordinator? quit;
  LeavePrompt get prompt =>
      ({required bool unknown}) => showDraftLeaveDialog(
        context,
        unknown: unknown,
        saveUnavailable:
            state?.phase == RuntimePhase.fault &&
            state?.scanQuarantined != true,
        subject: quit?.device.connectionEditor.deciding == true
            ? 'connection'
            : quit?.profiles.deciding == true
            ? 'editor'
            : 'draft',
        hiddenReview:
            unknown &&
            (quit?.editor.deciding == true && selected != 0 ||
                quit?.profiles.deciding == true && selected != 3),
      );
  @override
  void initState() {
    super.initState();
    selected = widget.recovery?.page ?? 0;
    commands = widget.commands ?? DesktopCommands();
    commands.capture = _capture;
    commands.saveEnabled = () => canSave;
    commands.cancelDialogEnabled = () =>
        quit != null &&
        (_switchDialog?.isCurrent == true ||
            quit!.editor.deciding ||
            quit!.editor.confirming ||
            quit!.profiles.deciding ||
            quit!.profiles.confirming ||
            quit!.device.connectionEditor.deciding ||
            quit!.device.connectionEditor.confirming ||
            quit!.history.confirming);
    commands.settingsEnabled = () =>
        canNavigate &&
        !quit!.editor.composing &&
        !quit!.profiles.composing &&
        !quit!.preview.composing &&
        !quit!.device.composing &&
        !quit!.diagnostics.composing &&
        !quit!.history.composing;
    final runtime = widget.runtime;
    if (runtime == null) return;
    quit = widget.quitCoordinator ?? DraftQuitCoordinator(runtime);
    quit!.prompt = prompt;
    auxiliary = ProfilesNavigation(quit!.profiles, quit!.preview);
    final recovery = widget.recovery;
    // The preview has no review actions. Keep the editor's target page
    // when the recovered preset or settings need a decision.
    if (recovery != null && !quit!.profiles.unknown) {
      auxiliary!.page = recovery.auxiliaryPage;
    }
    commandSources = Listenable.merge([
      quit!.editor,
      quit!.profiles,
      quit!.preview,
      quit!.history,
      quit!.device,
      quit!.diagnostics,
      auxiliary,
    ]);
    commandSources!.addListener(_refreshCommands);
    state = runtime.snapshot;
    states = runtime.changes.listen((v) {
      if (!mounted) return;
      setState(() => state = v);
      _restoreWhenReady(runtime);
      commands.refresh();
    });
    lifecycle = AppLifecycleListener(
      onExitRequested: () async =>
          await (widget.recovery?.requestQuit() ?? quit!.requestQuit())
          ? AppExitResponse.exit
          : AppExitResponse.cancel,
    );
    if (recovery != null) {
      _restoreStarted = true;
      unawaited(recovery.startInitial());
    } else {
      unawaited(_start(runtime));
    }
  }

  void _refreshCommands() {
    // A newly mounted editor may synchronously start a read. Its shortcut
    // ancestor must not rebuild until that frame has finished.
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (ownsCommands) commands.refresh();
      });
    } else {
      commands.refresh();
    }
    if (mounted && widget.recovery?.owner.retirement.fault != null) {
      scheduleMicrotask(() {
        if (mounted) setState(() {});
      });
    }
  }

  void _recover(int generation) {
    final session = widget.recovery!;
    if (!canNavigate ||
        session.quitting ||
        !session.canRecover ||
        session.owner.generation != generation) {
      return;
    }
    session.page = selected;
    session.auxiliaryPage = auxiliary!.page;
    unawaited(
      session.recover(
        generation,
        stillCurrent: () =>
            mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            !commands.sheetActive &&
            !navigating &&
            auxiliary?.busy != true &&
            auxiliary?.page == session.auxiliaryPage,
      ),
    );
  }

  bool _restoreStarted = false;

  void _restoreWhenReady(AppRuntime runtime) {
    final session = quit?.device.connections;
    if (_restoreStarted || session == null || !runtime.ordinaryAdmissionOpen) {
      return;
    }
    _restoreStarted = true;
    // Never displace a choice made while startup was completing.
    if (session.discoveryGeneration == 0) {
      // The session publishes scoped read failures with the current choice.
      unawaited(session.restore().onError<RuntimeFault>((_, _) {}));
    }
  }

  Future<void> _start(AppRuntime runtime) async {
    await runtime.start();
    if (!mounted) return;
    _restoreWhenReady(runtime);
    if (runtime.snapshot.phase == RuntimePhase.ready) {
      await quit!.editor.refresh();
    }
  }

  Future<void> navigate(int value) async {
    if (selected == value || !canNavigate) return;
    navigating = true;
    commands.refresh();
    try {
      if (!await _leaveCurrent() ||
          !mounted ||
          !current ||
          quit!.editor.quitting) {
        return;
      }
      quit!.auxiliaryActive = value == 3;
      ++_pageVersion;
      setState(() => selected = value);
    } finally {
      navigating = false;
      commands.refresh();
    }
  }

  @override
  void dispose() {
    commandSources?.removeListener(_refreshCommands);
    if (commands.capture == _capture) {
      commands.capture = null;
      commands.saveEnabled = commands.settingsEnabled =
          commands.cancelDialogEnabled = null;
    }
    auxiliary?.dispose();
    if (widget.commands == null) commands.dispose();
    unawaited(states?.cancel());
    lifecycle?.dispose();
    quit?.prompt = null;
    // No owner/worker cleanup belongs to a Widget's dispose.
    if (widget.quitCoordinator == null ||
        widget.recovery != null && widget.recovery!.documents != quit) {
      quit?.disposeEditors();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) commands.refresh();
    });
    final session = widget.recovery;
    final generation = session?.owner.generation;
    final facts = session?.owner.retirement;
    final compact = MediaQuery.sizeOf(context).width < 680;
    Widget railLabel(String label) => compact
        ? SizedBox(
            width: 92,
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
          )
        : Text(label);
    final pageVersion = _pageVersion;
    Future<bool> invoke(String command) async {
      if (!ownsCommands || pageVersion != _pageVersion) return false;
      return commands.invoke(command);
    }

    final page = Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyS, meta: true): _SaveIntent(),
        SingleActivator(LogicalKeyboardKey.comma, meta: true):
            _SettingsIntent(),
      },
      child: ListenableBuilder(
        listenable: commands,
        builder: (_, child) {
          final document = _documentScope;
          CallbackAction<T> action<T extends Intent>(String command) =>
              CallbackAction<T>(
                onInvoke: (_) {
                  if (ownsCommands && document == _documentScope) {
                    unawaited(invoke(command));
                  }
                  return null;
                },
              );
          return Actions(
            actions: {
              _SaveIntent: action<_SaveIntent>('save'),
              _SettingsIntent: action<_SettingsIntent>('settings'),
            },
            child: child!,
          );
        },
        child: Scaffold(
          body: Row(
            children: [
              NavigationRail(
                labelType: NavigationRailLabelType.all,
                leading: compact
                    ? IconButton(
                        tooltip: 'Profiles and settings',
                        icon: const Icon(Icons.settings),
                        onPressed: () => navigate(3),
                      )
                    : Padding(
                        padding: const EdgeInsets.all(16),
                        child: TextButton(
                          onPressed: () => navigate(3),
                          child: const Text('Profiles and settings'),
                        ),
                      ),
                selectedIndex: selected == 3 ? null : selected,
                onDestinationSelected: navigate,
                destinations: [
                  NavigationRailDestination(
                    icon: const Icon(Icons.edit_note),
                    label: railLabel('Drafts'),
                  ),
                  NavigationRailDestination(
                    icon: const Icon(Icons.usb),
                    label: railLabel('Device'),
                  ),
                  NavigationRailDestination(
                    icon: const Icon(Icons.monitor_heart_outlined),
                    label: railLabel('Diagnostics'),
                  ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 156),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      const [
                                        'Drafts',
                                        'Device',
                                        'Diagnostics',
                                        'Profiles and settings',
                                      ][selected],
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineMedium,
                                    ),
                                  ),
                                  if (session != null &&
                                      (facts?.fault != null || session.busy))
                                    ListenableBuilder(
                                      listenable: commands,
                                      builder: (_, _) => FilledButton(
                                        onPressed:
                                            canNavigate && session.canRecover
                                            ? () => _recover(generation!)
                                            : null,
                                        child: Text(
                                          session.busy
                                              ? 'Recovering…'
                                              : 'Recover runtime',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (session != null && session.busy)
                                Text(
                                  session.stage,
                                  semanticsLabel: session.stage,
                                )
                              else if (session?.failure case final message?)
                                Text(message),
                              Semantics(
                                liveRegion: state?.phase == RuntimePhase.fault,
                                child: Text(
                                  _status(
                                    session?.owner.snapshot ?? state,
                                    session?.owner ?? widget.runtime,
                                  ),
                                ),
                              ),
                              if (facts?.fault != null &&
                                  session?.permitted() == false &&
                                  !session!.quitting)
                                const Text(
                                  'Recovery requires startup permission and the original data directory.',
                                ),
                              if (facts != null &&
                                  facts.fault != null &&
                                  !facts.canReplace)
                                Text(
                                  'Release unconfirmed · ${facts.blockers.map((b) => b.name).join(", ")}',
                                ),
                              if (session
                                      ?.owner
                                      .inheritedCommands
                                      ?.restricted ==
                                  true)
                                const Text(
                                  'Earlier commands are unresolved. Device commands remain blocked.',
                                ),
                              if (session != null)
                                for (final review
                                    in session.pointerReviews.values)
                                  Text(review),
                              if (state != null)
                                Text(
                                  'Owner: ${(facts?.owner ?? state!.owner).name}',
                                ),
                              if (state?.deviceCheck case final check?)
                                Text(
                                  'Device check ${check.id}: '
                                  '${state!.phase == RuntimePhase.fault ? 'last observed ' : ''}'
                                  '${check.state.name} · session cleanup ${check.sessionCleanup.name} · host cleanup ${check.observerCleanup.name}',
                                ),
                              if (state?.error case final error?)
                                Text(
                                  '${state!.phase == RuntimePhase.fault ? 'Runtime fault' : 'Last request error'}: ${error.code}',
                                ),
                              if ((state?.maintenance?.failureCount ?? 0) > 0)
                                const Text(
                                  'Maintenance warning: an unacknowledged failure is retained.',
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (selected == 0 && quit != null)
                        Expanded(
                          child: DraftsView(
                            editor: quit!.editor,
                            prompt: prompt,
                            onSave: () => invoke('save'),
                          ),
                        )
                      else if (selected == 3 && quit != null)
                        Expanded(
                          child: ProfilesView(
                            editor: quit!.profiles,
                            navigation: auxiliary,
                            onSave: () => invoke('save'),
                            preview: quit!.preview,
                            prompt: prompt,
                          ),
                        )
                      else if (selected == 2 && quit != null)
                        Expanded(
                          child: DiagnosticsPanel(
                            coordinator: quit!,
                            chooseDevice: () => navigate(1),
                          ),
                        )
                      else if (selected == 1 && quit != null)
                        Expanded(child: DeviceView(model: quit!.device))
                      else
                        Text(
                          selected == 1
                              ? 'Device access is not connected yet. No ports have been listed or opened.'
                              : selected == 2
                              ? 'Diagnostics are not connected yet. No checks have been started.'
                              : 'Storage is unavailable.',
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return AbsorbPointer(
      absorbing: session?.busy == true,
      child: NotificationListener<SwitchDialogOpened>(
        onNotification: (event) {
          _switchDialog = event.route;
          commands.refresh();
          event.route.popped.then((_) {
            if (!mounted || _switchDialog != event.route) return;
            _switchDialog = null;
            commands.refresh();
          });
          return true;
        },
        child: page,
      ),
    );
  }
}

class _SaveIntent extends Intent {
  const _SaveIntent();
}

class _SettingsIntent extends Intent {
  const _SettingsIntent();
}

String _status(RuntimeSnapshot? state, AppRuntime? runtime) =>
    switch (state?.phase) {
      RuntimePhase.starting || null => 'Starting',
      RuntimePhase.opening => 'Opening storage…',
      RuntimePhase.ready => 'Storage ready',
      RuntimePhase.busy => 'Directory in use',
      RuntimePhase.stopping => 'Stopping',
      RuntimePhase.closing => 'Closing',
      RuntimePhase.closed => 'Closed',
      RuntimePhase.fault when state?.scanQuarantined == true =>
        'Bluetooth scan cleanup is unconfirmed. Wait for release.',
      RuntimePhase.fault when runtime is RuntimeController => _faultStatus(
        runtime,
      ),
      RuntimePhase.fault => 'Runtime fault — resource release may be unknown',
    };

String _faultStatus(RuntimeController runtime) {
  final facts = runtime.retirement;
  final progress = switch (facts) {
    _ when facts.canReplace => 'Local resources released.',
    _ when facts.spawnPending => 'Worker startup is unresolved.',
    _ when facts.workerWasSpawned && !facts.workerExited =>
      'Worker exit is unconfirmed.',
    _ when !facts.writersSettled => 'Storage release is unconfirmed.',
    _ when !facts.nativeReleased => 'Device cleanup is unconfirmed.',
    _ => 'Waiting for local cleanup.',
  };
  return [
    'Runtime fault. $progress',
    if (facts.pendingWrites.isNotEmpty) 'Pending writes need verification.',
    if (facts.commands.restricted)
      'Earlier commands may still affect device access.',
    'Keep a copy of unsaved text.',
  ].join(' ');
}

class _ProbeView extends StatefulWidget {
  const _ProbeView({required this.request, required this.probe});
  final ProbeRequest request;
  final PlatformProbe probe;
  @override
  State<_ProbeView> createState() => _ProbeViewState();
}

class _ProbeViewState extends State<_ProbeView> {
  Map<String, Object?>? result;
  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    Map<String, Object?> report;
    try {
      report = await widget.probe(widget.request);
    } catch (_) {
      report = {'passed': false, 'error': 'probe_boundary_failed'};
    }
    if (mounted) setState(() => result = report);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Developer platform verification')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: SelectableLabel(
        result == null
            ? 'Running the finite fixture probe…'
            : const JsonEncoder.withIndent('  ').convert(result),
      ),
    ),
  );
}
