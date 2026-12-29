part of 'editor.dart';

/// The candidate owns fresh controllers. Only editable values cross generations;
/// the original remains the live input source until publication.
extension DraftRecovery on DraftEditor {
  Future<void> recoverFrom(DraftEditor old) async {
    await old._mutation;
    documentGeneration = old.documentGeneration;
    hasDocument = old.hasDocument;
    baseline = old.baseline;
    selectedId = baseline?.id;
    reviewKey = old.reviewKey;
    uncertainSave = old.uncertainSave;
    uncertainDeleteId = old.uncertainDeleteId;
    await refresh();
    if (listError case final error?) throw error;
    if (baseline != null) {
      await _verifyDraft();
    } else if (uncertainSave != null) {
      unknown = true;
      review =
          'No ID was returned. Check the draft list before creating a copy. '
          'The earlier save may have created a duplicate.';
    }
    captureFrom(old);
  }

  /// Invoke again synchronously when the entire candidate is ready.
  void captureFrom(DraftEditor old) {
    if (_disposed ||
        old._disposed ||
        old.documentGeneration != documentGeneration ||
        old.baseline?.id != baseline?.id ||
        old.hasDocument != hasDocument) {
      throw StateError('The source draft changed during recovery.');
    }
    editGeneration = old.editGeneration;
    _discardedSave = old._discardedSave && unknown;
    if (old._discardedSave && !unknown) {
      _loadText(baseline);
      return;
    }
    _replacing = true;
    title.value = old.title.value;
    body.value = old.body.value;
    _lastTitle = title.text;
    _lastBody = body.text;
    _bodyBytes = utf8.encode(body.text).length;
    _replacing = false;
  }

  bool get canCreateCopy =>
      review != null && unknown && (baseline == null || _missing);
  bool get canRetryReview =>
      review != null &&
      unknown &&
      baseline != null &&
      !_missing &&
      storedVersion == null;

  void _clearReview() {
    review = null;
    _discardedSave = false;
    reviewKey = null;
    uncertainSave = null;
    uncertainDeleteId = null;
    _missing = false;
    unknown = false;
  }

  /// Only available after the user explicitly accepts the duplication risk.
  void prepareCopy() {
    if (!canOperate || !canCreateCopy || composing) return;
    _clearReview();
    documentGeneration++;
    selectedId = null;
    baseline = null;
    notice = 'Local copy ready. Choose Save to create a new draft.';
    _notify();
  }

  /// Resolve a conflict after inspection without writing or replacing text.
  void keepLocalEdits(DraftSnapshot inspected) {
    if (!unknown ||
        !canOperate ||
        composing ||
        !identical(inspected, storedVersion)) {
      return;
    }
    _clearReview();
    baseline = inspected;
    storedVersion = null;
    notice =
        'Local edits retained. Save will update revision ${inspected.revision}.';
    _notify();
  }

  Future<void> retryReview() async {
    if (!canRetryReview ||
        !canOperate ||
        reading ||
        deferDepartureForComposition()) {
      return;
    }
    await _verifyDraft();
  }

  Future<void> _verifyDraft() async {
    final prior = baseline!;
    final submitted = uncertainSave;
    final generation = documentGeneration;
    final token = ++_storedGeneration;
    bool current() =>
        !_disposed &&
        generation == documentGeneration &&
        token == _storedGeneration;
    unknown = true;
    reading = true;
    _notify();
    try {
      final stored = await runtime.readDraft(prior.id);
      if (!current()) return;
      final sameDocument =
          stored.id == prior.id && stored.createdAt == prior.createdAt;
      if (!sameDocument) {
        review = 'The stored draft identity changed. Local text is retained.';
        return;
      }
      final unchanged =
          stored.revision == prior.revision &&
          stored.title == prior.title &&
          stored.body == prior.body;
      // Core returns the original revision for a no-op update.
      final matches =
          submitted != null &&
          submitted.baseline?.id == prior.id &&
          submitted.baseline?.revision == prior.revision &&
          stored.title == submitted.title &&
          stored.body == submitted.body &&
          stored.revision ==
              prior.revision +
                  (prior.title == submitted.title &&
                          prior.body == submitted.body
                      ? 0
                      : 1);
      if (!unchanged && !matches) {
        storedVersion = stored;
        review = 'Draft conflict. Inspect the stored version before replacing local text.';
        return;
      }
      baseline = stored;
      if (_discardedSave) {
        _loadText(stored);
        _discardedSave = false;
      }
      unknown = false;
      review = matches
          ? 'Stored revision ${stored.revision} matches the submitted draft.'
          : uncertainDeleteId != null
          ? 'The draft is still present at revision ${stored.revision}.'
          : 'Stored revision ${stored.revision} is unchanged.';
      uncertainSave = null;
      uncertainDeleteId = null;
    } catch (e) {
      if (!current()) return;
      final fault = RuntimeFault.from(e);
      _missing = fault.code == 'not_found';
      review = _missing
          ? 'The saved draft is absent. This does not confirm a delete. Local text is retained.'
          : 'Draft verification failed (${fault.code}). Local text is retained.';
    } finally {
      if (current()) {
        reading = false;
        _notify();
      }
    }
  }
}
