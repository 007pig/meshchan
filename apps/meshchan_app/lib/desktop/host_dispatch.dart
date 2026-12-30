import 'package:flutter/services.dart';

import '../export/coordinator.dart';
import 'commands.dart';

/// One inbound platform dispatcher, including the original termination request.
final class HostPlatformDispatch {
  const HostPlatformDispatch(this.canQuit, {this.commands, this.currentJob});
  final Future<bool> Function() canQuit;
  final DesktopCommands? commands;
  final ExportJob? Function()? currentJob;

  Future<Object?> handle(MethodCall call) async {
    if (call.method == 'requestQuit') return canQuit();
    if (call.method == 'desktopCommand' && call.arguments is String) {
      return commands?.invoke(call.arguments as String) ?? false;
    }
    if (call.method == 'nativeSheetChanged' &&
        commands != null &&
        call.arguments is Map) {
      final args = call.arguments as Map;
      if (args['job'] is int &&
          (args['job'] as int) > 0 &&
          args['active'] is bool) {
        final active = args['active'] as bool;
        final id = args['job'] as int;
        final job = currentJob?.call();
        // The panel result may settle and its coordinator may be replaced
        // before the corresponding close notification reaches Dart.
        final closingActive = !active && commands!.activeSheetJob == id;
        if (currentJob != null &&
            !closingActive &&
            (job?.id != id || active && job?.phase != ExportPhase.choosing)) {
          return false;
        }
        commands!.sheetChanged(id, active);
        return true;
      }
      return false;
    }
    throw MissingPluginException();
  }
}
