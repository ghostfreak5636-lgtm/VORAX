import 'dart:async';

/// Runs one operation up to [maxAttempts] times when [shouldRetry] accepts
/// the thrown error. The attempt count includes the first call.
Future<T> retryBounded<T>({
  required Future<T> Function() action,
  required bool Function(Object error) shouldRetry,
  int maxAttempts = 2,
  Duration delay = const Duration(milliseconds: 250),
}) async {
  if (maxAttempts < 1) {
    throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be at least 1');
  }

  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      return await action();
    } catch (error, stackTrace) {
      if (attempt >= maxAttempts || !shouldRetry(error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (delay > Duration.zero) {
        await Future.delayed(delay * attempt);
      }
    }
  }

  throw StateError('retryBounded exhausted without a result');
}

/// Keeps a failing provider out of the next request briefly after transient network trouble.
Duration transientProviderCooldown({required bool onDevice}) =>
    Duration(seconds: onDevice ? 60 : 30);
