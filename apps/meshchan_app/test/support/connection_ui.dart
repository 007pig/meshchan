import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/desktop/commands.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_core/meshchan_core.dart' show LocalId;

/// Drives the same Device and Diagnostics models as the desktop app. Start
/// the isolate in runAsync so worker messages arrive on the real event loop.
final class ConnectionUi {
  ConnectionUi(this.tester, this.runtime)
    : quit = DraftQuitCoordinator(runtime);

  final WidgetTester tester;
  final RuntimeController runtime;
  final DraftQuitCoordinator quit;
  final commands = DesktopCommands();
  ConnectionSession get session => runtime.connections;

  Future<void> mount({
    bool waitForRestore = true,
    bool waitForPage = true,
  }) async {
    await tester.pumpWidget(
      MeshchanApp(
        runtime: runtime,
        quitCoordinator: quit,
        desktopCommands: commands,
        probe: (_) => throw StateError('Unexpected platform probe'),
      ),
    );
    if (waitForRestore) {
      await until(
        () =>
            runtime.pendingCount == 0 &&
            session.phase != ConnectionPhase.loading,
      );
    }
    await click(find.text('Device').first);
    if (waitForPage) await until(() => session.page != null);
  }

  /// Yield to isolate traffic and then flush UI microtasks. Only the predicate
  /// determines success, including when a different request is held open.
  Future<void> until(bool Function() done) async {
    final elapsed = Stopwatch()..start();
    do {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      // Real isolate latency must not consume the fake request deadline.
      // Tests that exercise timeouts advance the clock explicitly.
      await tester.pump();
      if (done()) {
        await tester.pump();
        return;
      }
    } while (elapsed.elapsed < const Duration(seconds: 5));
    fail(
      'Condition unmet: ${runtime.snapshot.phase}, ${session.phase}, '
      '${runtime.pendingCount} pending requests.',
    );
  }

  Finder control(String action, [LocalId? id]) => find.byKey(
    ValueKey(
      id == null ? 'connection-$action' : 'connection-$action-${id.value}',
    ),
  );

  Future<void> click(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> tap(String action, [LocalId? id]) => click(control(action, id));

  Future<void> enter(String field, String text) async {
    final finder = control(field);
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.enterText(finder, text);
    await tester.pump();
  }

  Future<void> type(String label) async {
    await tap('type');
    await tester.pumpAndSettle();
    await click(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> close() async {
    expect(await tester.runAsync(quit.requestQuit), isTrue);
    expect(runtime.pendingCount, 0);
    expect(runtime.openPortCount, 0);
    await unmount();
  }

  Future<void> unmount() async {
    await tester.pumpWidget(const SizedBox.shrink());
    quit.disposeEditors();
    commands.dispose();
  }
}
