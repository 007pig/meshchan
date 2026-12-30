import 'package:material_ui/material_ui.dart';

import '../widgets/dialog.dart';
import '../runtime/controller.dart';

typedef ReviewSource = ({int generation, WriteReview write});

// Each editor serializes mutations and blocks the next one after an
// uncertain result. Never infer identity from display text or list order.
ReviewSource? sourceFor(AppRuntime runtime, WriteKind kind, String? id) {
  if (runtime is! RuntimeController) return null;
  final retirement = runtime.retirement;
  final write = retirement.pendingWrites
      .where((entry) => entry.kind == kind && entry.objectId == id)
      .singleOrNull;
  return write == null
      ? null
      : (generation: retirement.generation, write: write);
}

enum ReviewChoice { useStored, keepLocal }

Future<ReviewChoice?> reviewChanges(
  BuildContext context, {
  required String description,
  required bool canKeep,
  required bool canDiscard,
  required bool newCopy,
}) => showDialog<ReviewChoice>(
  context: context,
  builder: (context) => AlertDialog(
    scrollable: true,
    title: const Text('Review stored data'),
    content: SelectableText(description),
    actions: [
      TextButton(
        autofocus: true,
        onPressed: () => closeCurrentDialog(context),
        child: const Text('Cancel'),
      ),
      if (canDiscard)
        TextButton(
          onPressed: () => closeCurrentDialog(context, ReviewChoice.useStored),
          child: const Text('Discard local edits'),
        ),
      if (canKeep)
        FilledButton(
          onPressed: () => closeCurrentDialog(context, ReviewChoice.keepLocal),
          child: Text(newCopy ? 'Allow saving a new copy' : 'Keep local edits'),
        ),
    ],
  ),
);
