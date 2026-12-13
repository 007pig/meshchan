import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshctl/meshctl.dart';
import 'package:meshctl/src/process_io.dart';

/// Hold the actual draft command's handle after open and before the first
/// repository read. Only the first stderr line is a coordination message.
Future<void> main(List<String> arguments) async {
  final path = arguments.single;
  if (!Directory(path).isAbsolute ||
      await FileSystemEntity.type(
            '$path/meshchan.sqlite',
            followLinks: false,
          ) !=
          FileSystemEntityType.file) {
    throw StateError('Expected an existing absolute fixture directory.');
  }
  Never unexpectedIo() => throw StateError('Unexpected device I/O.');
  CoreStorage? held;
  exitCode = await runCli(
    ['--data-dir', path, 'draft', 'list', '--json'],
    output: stdout,
    error: stderr,
    stopRequests: processStopRequests(),
    serialPorts: SerialPorts(
      listPaths: unexpectedIo,
      createHandle: (_) => unexpectedIo(),
    ),
    createTransport: (_) => unexpectedIo(),
    openStorage: (directory) async {
      if (directory.path != path || held != null) {
        throw StateError('Unexpected storage request.');
      }
      final storage = held = await CoreStorage.open(dataDirectory: directory);
      try {
        stderr.writeln(
          jsonEncode({'ready': true, 'pid': pid, 'directory': path}),
        );
        await stderr.flush();
        final commands = StreamIterator(
          stdin.transform(utf8.decoder).transform(const LineSplitter()),
        );
        try {
          if (!await commands.moveNext().timeout(const Duration(seconds: 90)) ||
              commands.current != 'release') {
            throw StateError('Missing release.');
          }
        } finally {
          await commands.cancel();
        }
        return storage;
      } catch (_) {
        await storage.close();
        rethrow;
      }
    },
  );
  if (exitCode == 0 && held?.state != StorageState.closed) {
    throw StateError('Storage release was not confirmed.');
  }
}
