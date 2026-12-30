import 'package:flutter/widgets.dart';

typedef DesktopAction = Future<bool> Function(String command);

/// Each modal has its own lifetime, even between two identical prompts.
final class DesktopRoutes extends NavigatorObserver {
  int revision = 0;
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    ++revision;
  }
}

/// Main-window command boundary. Native enablement is advisory; callbacks read
/// the current route, session and admission again. It owns no business resource.
final class DesktopCommands extends ChangeNotifier {
  final routes = DesktopRoutes();
  DesktopAction Function()? capture;
  DesktopAction? get dispatch => capture?.call();
  bool Function()? saveEnabled, settingsEnabled, cancelDialogEnabled;
  bool get canCancelDialog =>
      !sheetActive && (cancelDialogEnabled?.call() ?? false);
  int _sheetGeneration = 0;
  bool sheetActive = false;
  int? get activeSheetJob => sheetActive ? _sheetGeneration : null;
  (int, bool) get sheetScope => (_sheetGeneration, sheetActive);

  bool get canSave => !sheetActive && (saveEnabled?.call() ?? false);
  bool get canOpenSettings =>
      !sheetActive && (settingsEnabled?.call() ?? false);

  void sheetChanged(int job, bool active) {
    if (job < _sheetGeneration || (job == _sheetGeneration && active)) return;
    _sheetGeneration = job;
    sheetActive = active;
    refresh();
  }

  Future<bool> invoke(String command) async {
    if (sheetActive) return false;
    return await dispatch?.call(command) ?? false;
  }

  void refresh() => notifyListeners();
}
