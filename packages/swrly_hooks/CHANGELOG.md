# Changelog

## 0.4.1

**The first stable `swrly_hooks` on pub.dev.** `0.4.0` was tagged in the
repository but never published — pub.dev's newest version stayed
`0.4.0-dev.1` — so the two fixes listed under 0.4.0 below never reached anyone
installing the package. This release carries them. Released alongside
`swrly 0.4.1`.

- **New: `example/main.dart`** — a complete single-file app (a query, a
  mutation that invalidates it) on `package:flutter/widgets.dart` alone. The
  package had no example, which pub.dev scores. `test/example_test.dart` runs
  it: it has to load the list, add to it and show the refetch, not merely
  compile.
- **New: `test/design_system_neutral_test.dart`** — fails the suite if `lib/`
  or the example imports Material or Cupertino (in-framework or standalone),
  or if either becomes a runtime dependency.
- Tests import `package:material_ui/material_ui.dart` (a **dev** dependency):
  Flutter 3.50 deprecated `package:flutter/material.dart`. Running the tests
  needs Flutter 3.47 or newer; using the package does not, and the minimum SDK
  is unchanged.
- `flutter_lints` 5 → 6.

No source changes under `lib/` since 0.4.0.

## 0.4.0

Stable release alongside `swrly 0.4.0`.

- **Fixed: `useSwrlyQuery` re-subscribes when the `QueryClient` changes.** The
  effect's dependency array held only the key hash, so replacing a `Query` with
  one on a different client but the same key left the hook subscribed to the old
  client — the new client never received `fetch()`, and `invalidate()` and the
  unsubscribe cleanup stayed pointed at the old one. The resolved client is now
  a dependency alongside the key hash.
- **Fixed: `useSwrlyQuery` holds a polling claim.** On a `Query` with a
  `refetchInterval` the hook armed the interval via `fetch()` but never claimed
  it, so a `QueryBuilder` sharing the key going `enabled: false` cancelled the
  timer out from under the still-mounted hook. Claims are refcounted on the
  cache entry (`swrly` SPEC §11) and the hook now takes one, released on unmount
  and re-balanced when the interval changes. Changing `refetchInterval` on a
  mounted hook — including `null` → non-null — now re-arms the timer at the new
  rate instead of leaving polling dead.

## 0.4.0-dev.1

Lockstep bump alongside `swrly 0.4.0-dev.1`. No hook-side source changes —
the new `Query` options (`initialData` / `initialDataUpdatedAt` /
`refetchInterval`) flow through as `Query` fields, and `useSwrlyQuery` /
`useSwrlyMutation` already consume the definition object. The new
`MutationBuilder.retry` / `QueryBuilder.notifyOn` knobs are widget-local
and don't cross into the hooks surface.

## 0.3.1-dev.1

Lockstep bump alongside `swrly 0.3.1`. No source changes to the hook
package itself — this release exists so the compatibility rule (matching
`major.minor` = compatible) keeps holding after core moves to 0.3.1.

## 0.3.0-dev.2

- Widen `flutter_hooks` constraint from `^0.20.5` to
  `>=0.20.5 <0.22.0`. The narrow pin broke `flutter pub add swrly_hooks`
  for anyone on the current `flutter_hooks` release (0.21.x) — a
  regression caught during real-world skill verification against a
  fresh Flutter project after `0.3.0-dev.1` was published. The 8
  widget tests all pass on 0.21 (the useEffect / useState / useRef /
  useStream APIs used here are stable across both).

## 0.3.0-dev.1

Initial prerelease. Versioned lockstep with `swrly` (major.minor kept
in sync so `swrly X.Y.*` and `swrly_hooks X.Y.*` are always compatible
— same pattern as `flutter_riverpod` / `hooks_riverpod`).

- `useSwrlyQuery(query)` — subscribes a `HookWidget` to a swrly `Query`
  with correct subscriber lifecycle (invalidation refetches, `cacheTime`
  GC waits) and canonical key hashing.
- `useSwrlyMutation(fn)` — fire-and-forget mutation hook; returns
  `(state, mutate)`. For optimistic / rollback semantics, use swrly's
  built-in `MutationBuilder` instead.
