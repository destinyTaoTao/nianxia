import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../domain/ports.dart';
import '../domain/local_job.dart';
import 'inference_runtime.dart';
import 'notebook.dart';
import 'diagnostics.dart';
import '../domain/diagnostic_event.dart';

class BackgroundTasks {
  BackgroundTasks(this.book, this.models, {this.diagnostics}) {
    book.addListener(schedule);
    book.captureChanges.addListener(schedule);
    models.addListener(_modelsChanged);
    schedule();
  }
  final Notebook book;
  final InferenceRuntime models;
  final LocalDiagnostics? diagnostics;
  static const _wakeDelay = Duration(milliseconds: 250);
  static const _jobKinds = {
    InferenceCapability.speech: JobKind.transcription,
    InferenceCapability.semantic: JobKind.embedding,
  };
  final _clock = Stopwatch()..start();
  final _readinessRetries =
      <InferenceCapability, ({int nextMs, int delayMs})>{};
  final _modelReadiness = <InferenceCapability, bool>{};
  final _checkingModels = <InferenceCapability>{};
  final _exhaustedKinds = <JobKind>{};
  int? _nextJobAttemptMs;
  bool _refreshReadiness = true;
  int _modelSignal = 0;
  int? _wakeAtMs;
  bool _running = false, _disposed = false, _again = false;
  Timer? _timer;
  void schedule() {
    _refreshReadiness = true;
    _requestDrain();
  }

  void _requestDrain([Duration delay = _wakeDelay]) {
    if (_disposed || book.isClosed) return;
    if (_running) {
      _again = true;
      return;
    }
    _wakeAfter(delay);
  }

  void _wakeAfter(Duration delay) {
    final due = _clock.elapsedMilliseconds + delay.inMilliseconds;
    final scheduled = _wakeAtMs;
    if (scheduled != null && scheduled <= due) return;
    _timer?.cancel();
    _wakeAtMs = due;
    _timer = Timer(delay, () {
      _wakeAtMs = null;
      _timer = null;
      unawaited(_drain());
    });
  }

  void _modelsChanged() {
    _modelSignal++;
    _modelReadiness.clear();
    _readinessRetries.clear();
    schedule();
  }

  int? get _nextReadinessCheck {
    int? next;
    for (final entry in _readinessRetries.entries) {
      if (_checkingModels.contains(entry.key)) continue;
      final retry = entry.value;
      if (next == null || retry.nextMs < next) next = retry.nextMs;
    }
    return next;
  }

  void _checkModel(InferenceCapability capability, int signal) {
    if (_modelReadiness.containsKey(capability) ||
        _checkingModels.contains(capability)) {
      return;
    }
    final retry = _readinessRetries[capability];
    if (retry != null && retry.nextMs > _clock.elapsedMilliseconds) {
      return;
    }
    _checkingModels.add(capability);
    unawaited(_readModel(capability, signal, retry?.delayMs ?? 500));
  }

  Future<void> _readModel(
    InferenceCapability capability,
    int signal,
    int previousDelay,
  ) async {
    bool current() => !_disposed && !book.isClosed && signal == _modelSignal;
    try {
      final ready = await models.ready(capability);
      if (!current()) return;
      _readinessRetries.remove(capability);
      _modelReadiness[capability] = ready;
    } catch (error) {
      if (!current()) return;
      final delay = (previousDelay * 2).clamp(1000, 30000);
      _readinessRetries[capability] = (
        nextMs: _clock.elapsedMilliseconds + delay,
        delayMs: delay,
      );
      try {
        diagnostics?.record(
          DiagnosticEvent(
            kind: capability == InferenceCapability.speech
                ? DiagnosticKind.transcription
                : DiagnosticKind.embedding,
            phase: DiagnosticPhase.prepare,
            result: DiagnosticResult.deferred,
            errorCode: switch (error) {
              FileSystemException() => DiagnosticErrorCode.ioFailure,
              TimeoutException() => DiagnosticErrorCode.timeout,
              _ => DiagnosticErrorCode.unknown,
            },
          ),
        );
      } catch (_) {}
    } finally {
      _checkingModels.remove(capability);
      _requestDrain(Duration.zero);
    }
  }

  Future<void> _drain() async {
    if (_disposed || _running || book.isClosed) return;
    _running = true;
    _again = false;
    if (_refreshReadiness) {
      _modelReadiness.clear();
      _exhaustedKinds.clear();
      _refreshReadiness = false;
    }
    final jobAttempt = _nextJobAttemptMs;
    if (jobAttempt != null && jobAttempt <= _clock.elapsedMilliseconds) {
      _nextJobAttemptMs = null;
      _exhaustedKinds.clear();
    }
    var retry = false;
    DateTime? next;
    final kinds = <JobKind>{};
    try {
      models.setCaptureActive(book.captureActive);
      if (book.captureActive) return;
      final configured = models.searchModelVersion;
      if (configured != null) {
        final stored = await book.repository.indexModelVersion;
        if (_disposed || book.isClosed) return;
        if (models.searchModelVersion != configured) {
          _again = true;
          return;
        }
        if (stored != configured) await book.setSearchModelVersion(configured);
      }
      final signal = _modelSignal;
      if (_disposed || book.isClosed || book.captureActive) return;
      for (final capability in InferenceCapability.values) {
        _checkModel(capability, signal);
      }
      // Yield to foreground between bounded claims. Original commits happen
      // before the sidecar acknowledgement; reconciliation makes that idempotent.
      while (!_disposed &&
          !book.isClosed &&
          !book.captureActive &&
          signal == _modelSignal) {
        final recheckAt = _nextReadinessCheck;
        if (recheckAt != null && _clock.elapsedMilliseconds >= recheckAt) break;
        for (final entry in _jobKinds.entries) {
          if (_modelReadiness[entry.key] == true &&
              !_exhaustedKinds.contains(entry.value)) {
            kinds.add(entry.value);
          }
        }
        if (kinds.isEmpty) break;
        final speech = models.speechModelVersion ?? 'unversioned';
        bool modelStateChanged() =>
            models.searchModelVersion != configured ||
            (models.speechModelVersion ?? 'unversioned') != speech ||
            signal != _modelSignal;
        final job = await book.claimLocalJob(
          kinds: kinds,
          speechModelVersion: speech,
        );
        if (job == null) {
          final queue = await book.repository.localJobSchedule(kinds);
          next = queue.nextAttempt;
          // A readiness-only wake need not rediscover sources for kinds that
          // were already checked. A notebook event or queue deadline resets it.
          if (!_refreshReadiness) _exhaustedKinds.addAll(kinds);
          final notice = switch (queue.availability) {
            JobQueueAvailability.ready => null,
            JobQueueAvailability.busy => '后台任务暂被另一实例占用，释放后会自动继续。',
            JobQueueAvailability.spaceBlocked => '后台处理暂因存储空间不足，空间恢复后会自动继续。',
            JobQueueAvailability.unavailable =>
              '后台处理暂不可用，可在记录详情手动重试，重新打开应用后再检查。',
          };
          if (book.backgroundNotice != notice) {
            book.setBackgroundNotice(notice);
            if (notice != null) {
              try {
                diagnostics?.record(
                  DiagnosticEvent(
                    kind: DiagnosticKind.startup,
                    phase: DiagnosticPhase.prepare,
                    result: DiagnosticResult.deferred,
                    errorCode:
                        queue.availability == JobQueueAvailability.spaceBlocked
                        ? DiagnosticErrorCode.space
                        : DiagnosticErrorCode.unavailable,
                  ),
                );
              } catch (_) {}
            }
          }
          retry = true;
          break;
        }
        if (book.isClosed) return;
        final readinessChanged = !_disposed && modelStateChanged();
        if (_disposed || book.captureActive || readinessChanged) {
          if (readinessChanged) _again = true;
          await _defer(job);
          break;
        }
        var outcome = JobOutcome.stale;
        try {
          Future<bool> action() => job.kind == JobKind.transcription
              ? book.transcribe(
                  job.sourceId,
                  _BackgroundTranscriber(models),
                  expectedRevision: job.sourceRevision,
                  canPublish: () =>
                      !_disposed &&
                      (models.speechModelVersion ?? 'unversioned') == speech,
                )
              : book.index(
                  job.sourceId,
                  models,
                  expectedRevision: job.sourceRevision,
                  expectedModelVersion: job.modelGeneration,
                  canPublish: () =>
                      !_disposed && models.searchModelVersion == configured,
                );
          final accepted =
              await (diagnostics?.trace(
                    job.kind == JobKind.transcription
                        ? DiagnosticKind.transcription
                        : DiagnosticKind.embedding,
                    action,
                    resultOf: (accepted) => accepted
                        ? DiagnosticResult.succeeded
                        : DiagnosticResult.stale,
                    sourceRevision: job.sourceRevision,
                    attempt: job.attempt,
                    modelGeneration: job.modelGeneration == 'unversioned'
                        ? 0
                        : int.parse(
                            sha256
                                .convert(utf8.encode(job.modelGeneration))
                                .toString()
                                .substring(0, 7),
                            radix: 16,
                          ),
                  ) ??
                  action());
          outcome = accepted ? JobOutcome.succeeded : JobOutcome.stale;
        } on NotebookException {
          outcome = JobOutcome.failedPermanent;
        } on FileSystemException {
          outcome = JobOutcome.failedPermanent;
        } catch (_) {
          outcome = JobOutcome.failedTransient;
          retry = true;
        }
        if (book.isClosed) return;
        if (outcome != JobOutcome.succeeded &&
            (_disposed || modelStateChanged())) {
          if (!_disposed) _again = true;
          await _defer(job);
          break;
        }
        await book.finishLocalJob(job, outcome: outcome);
        await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      retry = true;
    } finally {
      if (retry && next == null && !_again && !_disposed && !book.isClosed) {
        try {
          next = await book.repository.nextLocalJobAttempt(kinds);
        } catch (_) {}
      }
      final pendingAttempt = _nextJobAttemptMs;
      if (next != null) {
        // Queue recovery exports its remaining monotonic delay as a wall time.
        // Convert it once so a clock correction cannot postpone an armed wake.
        final deadline =
            _clock.elapsedMilliseconds +
            next.difference(DateTime.now().toUtc()).inMilliseconds;
        if (pendingAttempt == null || deadline < pendingAttempt) {
          _nextJobAttemptMs = deadline;
        }
      }
      _running = false;
      if (!_disposed && !book.isClosed && !book.captureActive) {
        if (_again) {
          _requestDrain();
        } else {
          var nextWakeAt = _nextJobAttemptMs;
          final recheckAt = _nextReadinessCheck;
          if (recheckAt != null &&
              (nextWakeAt == null || recheckAt < nextWakeAt)) {
            nextWakeAt = recheckAt;
          }
          if (nextWakeAt != null) {
            final delayMs = nextWakeAt - _clock.elapsedMilliseconds;
            _wakeAfter(
              delayMs <= 0 ? _wakeDelay : Duration(milliseconds: delayMs),
            );
          }
        }
      }
    }
  }

  Future<void> _defer(LocalJob job) async {
    await book.finishLocalJob(job, outcome: JobOutcome.deferred);
    // A replacement scheduler may have found the queue empty while this
    // scheduler still owned the lease.
    if (_disposed && !book.isClosed) book.changed(content: false);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    book.removeListener(schedule);
    book.captureChanges.removeListener(schedule);
    models.removeListener(_modelsChanged);
  }
}

class _BackgroundTranscriber implements Transcriber {
  _BackgroundTranscriber(this.models);
  final InferenceRuntime models;
  @override
  Future<String> transcribe(String path) =>
      models.transcribe(path, foreground: false);
}
