part of 'editor.dart';

extension ProfileRecovery on ProfilesEditor {
  // D is read before publication. C is copied again immediately before
  // switching generations, including disabled fields and selection offsets.
  void captureFrom(ProfilesEditor old) {
    _replacing = true;
    try {
      // An unresolved editor can itself become the next recovery source.
      if (unknown) {
        _discardedSave = old._discardedSave;
        _restoreSignature = old._restoreSignature;
      }
      // A late edit can supersede Restore or Discard before publication.
      final restored =
          old._restoreSignature != null && _same(settings, old.inFlight);
      if (!unknown && (old._discardedSave || restored)) {
        _loadFields();
        return;
      }
      for (final (index, field) in controllers.indexed) {
        field.value = old.controllers[index].value;
      }
      hintEnabled = old.hintEnabled;
      form.captureFrom(old.form);
    } finally {
      _replacing = false;
    }
  }

  bool _same(Object? a, Object? b) {
    if (a is AppSettings && b is AppSettings) {
      return a.defaultProfileId == b.defaultProfileId &&
          a.diagnosticHistoryLimit == b.diagnosticHistoryLimit;
    }
    if (a is ProfileContent && b is ProfileContent) {
      return a.name == b.name &&
          a.portHint == b.portHint &&
          a.parameters.operation == b.parameters.operation &&
          mapEquals(form.values(a.parameters), form.values(b.parameters));
    }
    return false;
  }

  Future<void> recoverFrom(ProfilesEditor old) async {
    await refresh();
    if (listError != null) {
      throw const RuntimeFault(host: CoordinationFault.observationFailed);
    }
    recoveredCatalog = true;
    final current = storedSettings = await runtime.readSettings();
    target = old.target;
    hasDocument = old.hasDocument;
    baseline = old.baseline;
    settings = old.settings;
    _baselineSignature = old._baselineSignature;
    final preset = target == EditorTarget.profile;
    final id = baseline?.id.value;
    if (old.unknown || old.pending) {
      inFlight = old.inFlight;
      _submittedSignature = old._submittedSignature;
      _deleteUnknown = old._deleteUnknown || old.deleting;
      reviewSource =
          old.reviewSource ??
          sourceFor(
            old.runtime,
            preset ? WriteKind.profile : WriteKind.settings,
            id,
          );
    }
    if (preset && id != null) {
      try {
        storedProfile = await runtime.readProfile(id);
        if (storedProfile!.id.value != id) {
          throw const RuntimeFault(host: CoordinationFault.staleRequest);
        }
      } catch (error) {
        if (RuntimeFault.from(error).core != CoreErrorCode.notFound) rethrow;
        storedProfile = null;
      }
    }
    _reconcile(old, preset, id, current);
    captureFrom(old);
  }

  void _reconcile(
    ProfilesEditor old,
    bool preset,
    String? id,
    AppSettings current,
  ) {
    if (!hasDocument) return;
    if (preset && id == null) {
      if (inFlight != null || old.unknown) {
        unknown = true;
        review = 'No preset ID returned. Check saved presets before creating a possible duplicate.';
      }
      return;
    }
    final Object? stored = preset ? storedProfile?.content : current;
    final Object? original = preset ? baseline?.content : settings;
    if (stored == null) {
      unknown = true;
      review = _deleteUnknown && current.defaultProfileId?.value != id
          ? 'Preset absent. No default points to it. The delete receipt is missing.'
          : 'Preset absent. Review local edits before creating another copy.';
      return;
    }
    if (_same(stored, inFlight)) {
      _baselineSignature = _submittedSignature!;
      review =
          'Stored values match the submitted values. The receipt is missing.';
    } else if (_same(stored, original)) {
      if (old.unknown || old.pending) {
        review = 'Stored values match the original. No change observed.';
      }
    } else {
      unknown = true;
      review = 'Stored values differ. Review both versions before saving.';
      return;
    }
    if (preset) {
      baseline = storedProfile;
    } else {
      settings = current;
    }
    _clearIntent();
  }

  void _clearIntent() {
    _discardedSave = false;
    inFlight = null;
    _submittedSignature = null;
    _restoreSignature = null;
    _deleteUnknown = false;
  }

  bool get newCopy => target == EditorTarget.profile && storedProfile == null;

  String presetDetails(ConnectionProfile p) => [
    'Stored preset: ${p.name}',
    'ID: ${p.id.value}',
    'Hint: ${p.portHint ?? "(none)"}',
    p.operation.name,
    for (final field in form.values(p.parameters).entries)
      '${field.key.name}: ${field.value}',
  ].join('\n');

  String get reviewDetails {
    final p = storedProfile;
    final s = storedSettings!;
    return [
      review!,
      if (p != null) presetDetails(p),
      'Default: ${s.defaultProfileId?.value ?? "(none)"}',
      'History limit: ${s.diagnosticHistoryLimit}',
      newCopy
          ? 'Saving later may create a duplicate.'
          : 'Keeping edits allows a later Save to overwrite stored values.',
      'Discarding edits loads the stored version if available.',
    ].join('\n');
  }

  void resolveReview(ReviewChoice choice) {
    if (_disposed ||
        !unknown ||
        review == null ||
        !available ||
        locked ||
        composing) {
      return;
    }
    unknown = false;
    review = null;
    reviewSource = null;
    _clearIntent();
    if (choice == ReviewChoice.useStored) {
      _replace(
        profile: storedProfile,
        value: target == EditorTarget.settings ? storedSettings : null,
        empty: newCopy,
      );
    } else {
      baseline = storedProfile;
      settings = target == EditorTarget.settings ? storedSettings : null;
      // No raw representation for the newly accepted baseline. Require an
      // explicit save even if the current form still looks like A.
      _baselineSignature = '';
      notify();
    }
  }
}
