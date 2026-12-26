/// What to do with a queued change after trying to send it.
enum SendOutcome {
  /// It reached the server. Take it off the queue.
  done,

  /// The server turned it down for good. Sending it again cannot help.
  refused,

  /// The server failed on this one. Leave it, and anything that depends on it,
  /// for the next run, but carry on with the rest.
  skip,

  /// Nothing will get through at the moment. End the run, losing nothing.
  stop,
}

/// Reads the server's answer to a queued change.
///
/// [status] is null when there was no answer at all: offline, timed out, or the
/// account changed before it was sent. None of the "not now" answers use the
/// change up, because the queue is the only route to the server: giving up on a
/// change here loses it.
SendOutcome sendOutcome({required String operationType, int? status}) {
  if (status == null) return SendOutcome.stop;
  if (status < 400) return SendOutcome.done;
  // Already gone, which is what was asked for: the reply to an earlier attempt
  // was lost, or another device got there first.
  if (status == 404 && operationType == 'DELETE') return SendOutcome.done;
  // Signed out, asked to wait, or slow: true of whatever is next as well.
  if (status == 401 || status == 408 || status == 429) return SendOutcome.stop;
  if (status >= 500) return SendOutcome.skip;
  return SendOutcome.refused;
}

/// How long to wait before trying again by itself, after [attempt] tries that
/// did not get everything through. Slows down, so a long outage does not have
/// every phone asking twice a minute.
Duration retryDelay(int attempt) => const [
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 2),
      Duration(minutes: 5),
      Duration(minutes: 15),
    ][attempt.clamp(0, 4)];
