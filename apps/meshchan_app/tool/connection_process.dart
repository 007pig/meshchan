import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';

void check(bool condition) {
  if (!condition) throw StateError('Connection process assertion failed');
}

// Lose only the successful edit reply. The worker must still drain and release.
void dropEditReply(WorkerBootstrap bootstrap) {
  final commands = ReceivePort();
  int? edit;
  final dispatcher = WorkerDispatcher(
    bootstrap,
    send: (event) {
      if (event is RequestReply && event.id == edit && event.error == null) {
        return;
      }
      bootstrap.events.send(event);
    },
    finish: commands.close,
  );
  commands.listen((message) {
    if (message is RequestEnvelope &&
        message.request is WriteConnection &&
        edit == null) {
      edit = message.id;
    }
    dispatcher.receive(message);
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
}

TcpConnectionContent endpoint(String name) =>
    TcpConnectionContent(name: name, host: 'Fixture.Invalid.', port: 61837);

Future<LocalId?> pointer(RuntimeController runtime) async =>
    (await runtime.connections.lastUsed()).id;

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      !const {'hold', 'lost', 'delete', 'empty'}.contains(args.first) ||
      !args.last.startsWith('/')) {
    exitCode = 64;
    return;
  }
  final mode = args.first;
  final runtime = RuntimeController(
    resolveDirectory: () async => args.last,
    entry: mode == 'lost' ? dropEditReply : runtimeWorkerEntry,
    deadline: Duration(seconds: mode == 'lost' ? 3 : 30),
  );
  await runtime.start();
  try {
    check(runtime.snapshot.phase == RuntimePhase.ready);
    final connections = runtime.connections;
    final receipt = File('${args.last}/connection-receipt');
    final history = await runtime.historyRequest(
      const QueryHistory(HistorySelection()),
    ) as HistoryPageValue;
    check(history.page.items.isEmpty);
    await connections.restore();
    check(connections.target == null);
    final rows = (await connections.list()).items;
    if (mode == 'hold' || mode == 'empty') {
      check(rows.isEmpty && connections.candidate == null);
      check(await pointer(runtime) == null);
      if (mode == 'hold') {
        final saved = await connections.save(endpoint('Original'));
        await receipt.create(exclusive: true);
        await receipt.writeAsString(saved.id.value);
        await connections.read(saved.id);
        check(connections.target == null && await pointer(runtime) == null);
        await connections.confirmTcp();
        check(connections.target != null && await pointer(runtime) == saved.id);
        stdout.writeln(jsonEncode({'ready': true}));
        await stdout.flush();
        await stdin.first;
        // Submit Quit in the same event turn while the edit is outstanding.
        final edit = connections.save(
          endpoint('Edited 中文 🙂\u0000'),
          id: saved.id,
        );
        check(runtime.pendingCount > 0 && connections.target == null);
        final shutdown = runtime.shutdown();
        check((await edit).id == saved.id);
        check((await shutdown).canExit);
      }
    } else {
      final id = LocalId(await receipt.readAsString());
      check(await pointer(runtime) == id);
      final expected = endpoint(
        mode == 'lost' ? 'Edited 中文 🙂\u0000' : 'Lost reply',
      );
      for (final record in [rows.single, connections.candidate!]) {
        final content = record.content as TcpConnectionContent;
        check(
          record.id == id &&
              content.name == expected.name &&
              content.host == expected.host &&
              content.port == expected.port,
        );
      }
      if (mode == 'lost') {
        await connections.confirmTcp();
        check(connections.target != null);
        try {
          await connections.save(endpoint('Lost reply'), id: id);
          check(false);
        } on RuntimeFault catch (error) {
          check(
            error.host == CoordinationFault.requestUnknown &&
                error.cleanupUnconfirmed,
          );
        }
        check(
          connections.phase == ConnectionPhase.unknown &&
              connections.target == null &&
              !runtime.ordinaryAdmissionOpen,
        );
      } else {
        await connections.delete(id);
        check(await pointer(runtime) == null);
        check(connections.target == null && connections.candidate == null);
      }
    }
  } finally {
    final outcome = await runtime.shutdown();
    check(
      outcome.resourcesReleased &&
          outcome.workerExited &&
          runtime.pendingCount == 0 &&
          runtime.openPortCount == 0,
    );
  }
  stdout.writeln(jsonEncode({'passed': true, 'mode': mode}));
}
