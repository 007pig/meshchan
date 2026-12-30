import 'package:material_ui/material_ui.dart';

/// A retained button must not pop a newer dialog on the same Navigator.
void closeCurrentDialog<T extends Object?>(BuildContext context, [T? value]) {
  if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
    Navigator.pop(context, value);
  }
}
