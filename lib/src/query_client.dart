import 'dart:async';

import 'package:flutter/foundation.dart';

import 'query_key.dart';
import 'query_state.dart';

typedef QueryFn<T> = Future<T> Function();

/// Computes the delay before retry attempt [attempt] (1-based: `1` is the first
/// retry). Return [Duration.zero] for an immediate retry.
typedef RetryDelay = Duration Function(int attempt);

/// Default backoff: exponential from 1s, doubling each attempt, capped at 30s
/// (1s, 2s, 4s, 8s, …). Mirrors TanStack Query's default.
Duration defaultRetryDelayFn(int attempt) {
  final exp = attempt <= 0 ? 0 : (attempt - 1).clamp(0, 30);
  final ms = (1000 * (1 << exp)).clamp(0, 30000);
  return Duration(milliseconds: ms);
}

/// A single cache slot for one [QueryKey]. Holds the current [state], the
/// broadcast [stream] that widgets subscribe to, the in-flight request (for
/// deduplication), a monotonic freshness stamp and a garbage-collection timer.
class QueryEntry<T> {
  QueryEntry(this.key);

  final QueryKey key;
  QueryState<T> state = const QueryState<Never>.idle() as QueryState<T>;

  /// The current shared request, if any. Concurrent [QueryClient.fetchQuery]
  /// calls await the same future instead of firing the [QueryFn] twice.
  Future<T>? _inflight;

  /// Cancels the entry after the last subscriber leaves (see cacheTime).
  Timer? _gcTimer;

  /// Fires a periodic refetch while this entry has ≥1 subscriber. Armed when
  /// [_intervalDuration] is set and the entry has subscribers; cancelled when
  /// subscribers hit zero or the interval is cleared. See
  /// [QueryClient.fetchQuery]'s `refetchInterval`.
  Timer? _intervalTimer;

  /// Current polling interval captured from the last `fetchQuery` /
  /// `primeRefetcher`. `null` means "not polling"; a change re-arms the timer.
  Duration? _intervalDuration;

  /// Number of live [QueryBuilder]s (or manual subscribers) for this key.
  int subscribers = 0;

  /// The rate each live claimant wants this entry polled at — one entry per
  /// claim, so duplicates are meaningful. A claimant is anything that wants
  /// polling to continue: an `enabled` `QueryBuilder` with a non-null
  /// `refetchInterval`, or a mounted `useSwrlyQuery` on a polling `Query`.
  /// Distinct from [subscribers]: a builder can be subscribed but disabled.
  ///
  /// The rates are tracked, not just counted, so that when the claimant that
  /// last set the rate departs the timer falls back to a **surviving**
  /// claimant's rate instead of stranding it at the departed one's.
  final List<Duration> claimedIntervals = <Duration>[];

  /// Monotonic elapsed time (from the owning client's clock) at which [state]
  /// last became a fresh success. Compared against `staleTime`. `null` means
  /// "no fresh data" — either never fetched or explicitly invalidated.
  Duration? freshAt;

  /// Monotonically increasing token identifying the newest fetch. A resolving
  /// request only writes its result back if its token still matches, so a slow
  /// stale response can never clobber newer data (see [QueryClient._runFetch]).
  int generation = 0;

  /// Re-runs the most recently captured [QueryFn] with its original type
  /// argument. Populated by [QueryClient.fetchQuery] and
  /// [QueryClient.primeRefetcher]; used by `invalidateQueries` to actively
  /// refetch active subscribers.
  ///
  /// Semantics are **last-writer-wins**: the entry keeps whichever `queryFn`
  /// was captured most recently. If two subscribers share one key with
  /// genuinely different `queryFn`s (an anti-pattern — one key should map to one
  /// data source), an invalidation refetch runs the last one captured. See
  /// SPEC §6.
  void Function()? refetcher;

  final _controller = StreamController<QueryState<T>>.broadcast();

  Stream<QueryState<T>> get stream => _controller.stream;

  void _emit(QueryState<T> next) {
    state = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  void dispose() {
    _gcTimer?.cancel();
    _gcTimer = null;
    _intervalTimer?.cancel();
    _intervalTimer = null;
    _controller.close();
  }
}

/// In-memory server-state cache. Create one per app (or use [instance]) and
/// drive it through [QueryBuilder] / [MutationBuilder], or imperatively via
/// [fetchQuery] / [setQueryData] / [invalidateQueries].
class QueryClient {
  QueryClient({
    this.defaultStaleTime = Duration.zero,
    this.defaultCacheTime = const Duration(minutes: 5),
    this.defaultRetry = 0,
    RetryDelay? defaultRetryDelay,
  }) : defaultRetryDelay = defaultRetryDelay ?? defaultRetryDelayFn;

  static final QueryClient instance = QueryClient();

  final Duration defaultStaleTime;
  final Duration defaultCacheTime;

  /// Default number of **retries** (attempts after the first) when a `queryFn`
  /// throws. `0` (the default) disables retry — errors surface immediately, as
  /// in 0.1.x. Override per query via [fetchQuery]/`QueryBuilder.retry`.
  final int defaultRetry;

  /// Default backoff between retries. See [defaultRetryDelayFn] (exponential,
  /// 1s→30s). Override per query via [fetchQuery]/`QueryBuilder.retryDelay`.
  final RetryDelay defaultRetryDelay;

  /// Monotonic clock used for freshness checks. Immune to wall-clock jumps
  /// (NTP sync, timezone/DST changes) that would corrupt `DateTime.now()`
  /// comparisons.
  final Stopwatch _clock = Stopwatch()..start();

  final Map<QueryKeyHash, QueryEntry<Object?>> _entries = {};

  @visibleForTesting
  int get entryCount => _entries.length;

  QueryEntry<T> _entryFor<T>(QueryKey key) {
    final hash = QueryKeyHash.of(key);
    final existing = _entries[hash];
    if (existing != null) {
      // Pause GC while the entry is being touched so it can never be disposed
      // out from under an imperative caller.
      existing._gcTimer?.cancel();
      existing._gcTimer = null;
      return existing as QueryEntry<T>;
    }
    final created = QueryEntry<T>(key);
    _entries[hash] = created as QueryEntry<Object?>;
    return created;
  }

  /// Schedules garbage collection for an entry that currently has no
  /// subscribers, so imperatively-created entries don't leak forever.
  void _armGcIfIdle(QueryEntry<Object?> entry) {
    if (entry.subscribers > 0) return;
    entry._gcTimer?.cancel();
    entry._gcTimer = Timer(defaultCacheTime, () {
      if (entry.subscribers > 0) return;
      final hash = QueryKeyHash.of(entry.key);
      if (identical(_entries[hash], entry)) _entries.remove(hash);
      entry.dispose();
    });
  }

  /// Broadcast stream of state changes for [key].
  ///
  /// Listening does **not** register a subscriber — only a mounted
  /// `QueryBuilder` (via `onSubscribe`) does that. Touching the entry cancels a
  /// pending GC, so this re-arms one afterwards: without it an `observe` on an
  /// unsubscribed key would disarm GC permanently and leak the entry.
  Stream<QueryState<T>> observe<T>(QueryKey key) {
    final entry = _entryFor<T>(key);
    _armGcIfIdle(entry);
    return entry.stream;
  }

  /// Synchronous read of the current state for [key]. Never fetches.
  ///
  /// Re-arms GC for the same reason as [observe] — reading an absent key
  /// creates an idle entry, which must not outlive `cacheTime`.
  QueryState<T> stateOf<T>(QueryKey key) {
    final entry = _entryFor<T>(key);
    _armGcIfIdle(entry);
    return entry.state;
  }

  /// Returns cached data if it is still fresh (within `staleTime`), otherwise
  /// fires [fn]. Concurrent calls for the same key share one in-flight request.
  ///
  /// [initialData] seeds an empty entry (never overwrites existing data);
  /// [initialDataUpdatedAt] tells the freshness clock how old the seed is.
  /// [refetchInterval] arms a periodic force-refetch while the entry has ≥1
  /// subscriber (see [_syncInterval]).
  Future<T> fetchQuery<T>({
    required QueryKey key,
    required QueryFn<T> fn,
    Duration? staleTime,
    int? retry,
    RetryDelay? retryDelay,
    T Function()? initialData,
    DateTime? initialDataUpdatedAt,
    Duration? refetchInterval,
  }) {
    final entry = _entryFor<T>(key);
    final effectiveStale = staleTime ?? defaultStaleTime;

    // Seed an empty entry with initialData before the freshness check, so a
    // seeded-and-fresh entry can short-circuit the fetch. Skipped once the
    // entry has any data — a mid-life seed would silently clobber real state.
    if (!entry.state.hasData && initialData != null) {
      final seed = initialData();
      final seededAt = initialDataUpdatedAt ?? DateTime.now();
      // freshAt is monotonic; the seed's age is (wall-clock now − seededAt),
      // clamped to zero for future timestamps (a user bug, but not our crash).
      final age = DateTime.now().difference(seededAt);
      final ageClamped = age.isNegative ? Duration.zero : age;
      entry.freshAt = _clock.elapsed - ageClamped;
      entry._emit(QueryState<T>(
        status: QueryStatus.success,
        data: seed,
        hasData: true,
        updatedAt: seededAt,
        isFetching: false,
      ));
    }

    // Capture the typed fn/entry so invalidateQueries can refetch with the
    // correct type argument later (last-writer-wins, see [QueryEntry.refetcher]).
    entry.refetcher = () {
      entry._inflight =
          _unawaited(_runFetch<T>(entry, fn, retry: retry, retryDelay: retryDelay));
    };

    _syncInterval(entry, refetchInterval);

    final fresh = entry.freshAt != null &&
        entry.state.isSuccess &&
        (_clock.elapsed - entry.freshAt!) < effectiveStale;
    // Note: does NOT require data != null — a successful query whose value is
    // legitimately null is still fresh.
    if (fresh) {
      _armGcIfIdle(entry);
      return Future.value(entry.state.data as T);
    }

    final inflight = entry._inflight;
    if (inflight != null) return inflight;

    final future = _runFetch<T>(entry, fn, retry: retry, retryDelay: retryDelay);
    entry._inflight = future;
    _armGcIfIdle(entry);
    return future;
  }

  /// Re-captures the [QueryFn]/[staleTime] used for future
  /// invalidation-driven refetches **without** triggering a fetch. Called by
  /// [QueryBuilder] when it rebuilds with a new `queryFn`/`staleTime` on the
  /// same key, so a later `invalidateQueries` refetch runs the current closure
  /// rather than a stale one. Inline closures change every build, so priming
  /// deliberately does not fetch.
  void primeRefetcher<T>({
    required QueryKey key,
    required QueryFn<T> fn,
    Duration? staleTime,
    int? retry,
    RetryDelay? retryDelay,
    Duration? refetchInterval,
  }) {
    final entry = _entryFor<T>(key);
    entry.refetcher = () {
      entry._inflight =
          _unawaited(_runFetch<T>(entry, fn, retry: retry, retryDelay: retryDelay));
    };
    _syncInterval(entry, refetchInterval);
    _armGcIfIdle(entry);
  }

  /// Reconciles [entry]'s polling timer with the newly-requested [interval]:
  /// arms a fresh timer when it changes and the entry has subscribers, cancels
  /// when [interval] is `null`, no-ops when the interval is unchanged. Called
  /// from every write-side path that captures options (`fetchQuery` /
  /// `primeRefetcher`), plus from `_onSubscribe` to arm on first subscriber.
  void _syncInterval(QueryEntry<Object?> entry, Duration? interval) {
    if (entry._intervalDuration == interval && entry._intervalTimer != null) {
      return;
    }
    entry._intervalTimer?.cancel();
    entry._intervalTimer = null;
    entry._intervalDuration = interval;
    if (interval == null || interval <= Duration.zero) return;
    if (entry.subscribers <= 0) return;
    entry._intervalTimer = Timer.periodic(interval, (_) {
      // Bail if the entry was disposed between arm and tick.
      if (entry._controller.isClosed) return;
      // Skip when no subscribers — belt-and-braces; _onUnsubscribe already
      // cancels the timer, but a paused-and-resumed timer could fire during
      // that window.
      if (entry.subscribers <= 0) return;
      // Dedupe against an in-flight fetch: a slow `queryFn` that takes longer
      // than the poll interval would otherwise supersede its own generation
      // every tick, so a continuously slow query would never commit a result.
      if (entry._inflight != null) return;
      // The refetcher marks its fetch as handled (see [_unawaited]).
      entry.refetcher?.call();
    });
  }

  /// Marks [fetch] as handled and returns it. A refetch started by the client
  /// itself — an invalidation, a polling tick — has no caller awaiting it, so
  /// a rejection would otherwise surface as an unhandled async error *as well
  /// as* in `state.error`, where `_runFetch` already puts it. Anyone who does
  /// await the returned future (a `fetchQuery` joining it in flight) still
  /// receives the error.
  Future<T> _unawaited<T>(Future<T> fetch) {
    fetch.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return fetch;
  }

  Future<T> _runFetch<T>(
    QueryEntry<T> entry,
    QueryFn<T> fn, {
    int? retry,
    RetryDelay? retryDelay,
  }) async {
    final token = ++entry.generation;
    final maxRetries = retry ?? defaultRetry;
    final delayFn = retryDelay ?? defaultRetryDelay;

    // True while this fetch is still the newest and the entry is alive. A
    // superseded (newer fetch / setQueryData / invalidate) or disposed entry
    // must silently drop its result and stop retrying.
    bool isCurrent() => token == entry.generation && !entry._controller.isClosed;

    // Entering a fetch clears any stale error/stackTrace so a loading state
    // never carries an error left over from a previous failure.
    entry._emit(entry.state.copyWith(
      status: entry.state.isSuccess ? entry.state.status : QueryStatus.loading,
      isFetching: true,
      error: null,
      stackTrace: null,
    ));

    var attempt = 0;
    while (true) {
      try {
        final result = await fn();
        // Only write back if we are still the newest fetch.
        if (isCurrent()) {
          entry.freshAt = _clock.elapsed;
          entry._emit(QueryState<T>(
            status: QueryStatus.success,
            data: result,
            hasData: true,
            updatedAt: DateTime.now(),
            isFetching: false,
          ));
          entry._inflight = null;
        }
        return result;
      } catch (e, st) {
        // Superseded/disposed while awaiting → drop silently, do not retry and
        // do not touch _inflight (a newer fetch now owns it).
        if (!isCurrent()) rethrow;

        if (attempt >= maxRetries) {
          // Retries exhausted → surface the error, retaining last-good data.
          entry._emit(entry.state.copyWith(
            status: QueryStatus.error,
            error: e,
            stackTrace: st,
            isFetching: false,
          ));
          entry._inflight = null;
          rethrow;
        }

        attempt += 1;
        await Future<void>.delayed(delayFn(attempt));
        // Re-check after the backoff: a supersede/dispose during the wait must
        // abort the retry.
        if (!isCurrent()) rethrow;
        // loop → next attempt (still isFetching, no error emitted yet)
      }
    }
  }

  /// Marks every entry whose key starts with [prefix] as stale. When [refetch]
  /// is true (the default), entries that currently have subscribers are
  /// actively refetched using their last [QueryFn]; entries without subscribers
  /// simply refetch the next time they are observed.
  void invalidateQueries(QueryKey prefix, {bool refetch = true}) {
    invalidateQueriesWhere(
      (key) => queryKeyStartsWith(key, prefix),
      refetch: refetch,
    );
  }

  /// Predicate form of [invalidateQueries]: marks every entry whose key
  /// satisfies [test] as stale (and, when [refetch] is true, actively refetches
  /// those with subscribers). Use this when a prefix can't express the set —
  /// e.g. invalidate every `['post', id]` regardless of position, or match on a
  /// map field inside the key.
  void invalidateQueriesWhere(
    bool Function(QueryKey key) test, {
    bool refetch = true,
  }) {
    for (final entry in _entries.values) {
      if (!test(entry.key)) continue;
      entry.freshAt = null;
      entry._emit(entry.state.copyWith(
        updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      ));
      if (refetch && entry.subscribers > 0) {
        entry.refetcher?.call();
      }
    }
  }

  void setQueryData<T>(QueryKey key, T data) {
    final entry = _entryFor<T>(key);
    // Supersede any in-flight fetch so its late result can't overwrite this.
    entry.generation++;
    entry._inflight = null;
    entry.freshAt = _clock.elapsed;
    entry._emit(QueryState<T>(
      status: QueryStatus.success,
      data: data,
      hasData: true,
      updatedAt: DateTime.now(),
      isFetching: false,
    ));
    _armGcIfIdle(entry);
  }

  T? getQueryData<T>(QueryKey key) {
    final entry = _entries[QueryKeyHash.of(key)];
    return entry?.state.data as T?;
  }

  void removeQueries(QueryKey prefix) {
    removeQueriesWhere((key) => queryKeyStartsWith(key, prefix));
  }

  /// Predicate form of [removeQueries]: drops every entry whose key satisfies
  /// [test]. Use it when a prefix can't express the set — notably to remove a
  /// single exact key without also removing entries nested under it (this is
  /// what `Query.remove()` uses).
  void removeQueriesWhere(bool Function(QueryKey key) test) {
    _entries.removeWhere((_, entry) {
      final match = test(entry.key);
      if (match) entry.dispose();
      return match;
    });
  }

  void clear() {
    for (final entry in _entries.values) {
      entry.dispose();
    }
    _entries.clear();
  }

  void _onSubscribe<T>(QueryKey key) {
    final entry = _entryFor<T>(key);
    entry.subscribers += 1;
    entry._gcTimer?.cancel();
    entry._gcTimer = null;
    // First subscriber arriving on an entry with a previously-configured
    // polling interval must arm the timer (it was cancelled when the last
    // subscriber left).
    if (entry.subscribers == 1 && entry._intervalTimer == null) {
      _syncInterval(entry, entry._intervalDuration);
    }
  }

  void _onUnsubscribe<T>(QueryKey key) {
    final entry = _entries[QueryKeyHash.of(key)];
    if (entry == null) return;
    entry.subscribers = (entry.subscribers - 1).clamp(0, 1 << 31);
    if (entry.subscribers == 0) {
      // No live subscriber to poll for — pause the timer without clearing
      // _intervalDuration so a future subscriber can re-arm at the same rate.
      entry._intervalTimer?.cancel();
      entry._intervalTimer = null;
      _armGcIfIdle(entry);
    }
  }
}

extension QueryClientInternal on QueryClient {
  void onSubscribe<T>(QueryKey key) => _onSubscribe<T>(key);
  void onUnsubscribe<T>(QueryKey key) => _onUnsubscribe<T>(key);

  /// Registers one claim that [key] should keep polling at [interval], and
  /// arms (or re-arms) the entry's timer to match. Balanced by
  /// [releaseInterval], which must be passed the same [interval].
  ///
  /// Claiming and arming are one operation on purpose: a claimant that only
  /// counted would leave polling dead whenever the entry had no live timer — a
  /// rate change whose release already cleared it, or an interval going null →
  /// non-null with nothing else calling `fetchQuery` to arm it.
  void retainInterval(QueryKey key, Duration? interval) {
    final entry = _entries[QueryKeyHash.of(key)];
    if (entry == null || interval == null) return;
    entry.claimedIntervals.add(interval);
    _syncInterval(entry, interval);
  }

  /// Drops the claim [interval] on [key], pausing the timer only once the
  /// **last** claimant leaves — the entry's other options are left intact and a
  /// later re-enable re-primes via `primeRefetcher`.
  ///
  /// Refcounted rather than unconditional: two `QueryBuilder`s can share a
  /// polling key, and flipping one to `enabled: false` must not stop the
  /// other's polling (SPEC §11).
  ///
  /// When claimants remain, the timer falls back to the most recent surviving
  /// claim rather than staying at the departing claimant's rate — otherwise a
  /// consumer that briefly slowed a shared key would strand the others there
  /// after it unmounted.
  void releaseInterval(QueryKey key, Duration? interval) {
    final entry = _entries[QueryKeyHash.of(key)];
    if (entry == null || interval == null) return;
    entry.claimedIntervals.remove(interval);
    _syncInterval(
      entry,
      entry.claimedIntervals.isEmpty ? null : entry.claimedIntervals.last,
    );
  }
}
