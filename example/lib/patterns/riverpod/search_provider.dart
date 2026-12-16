import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Pure **client state** — the current search filter. Riverpod owns this.
///
/// Deliberately NOT a `FutureProvider<List<Post>>` — server state lives in
/// swrly (`postsQuery`), and the two systems coexist without either
/// wrapping the other.
///
/// A `Notifier` rather than the older `StateProvider`: Riverpod 3 moved
/// `StateProvider` to `package:flutter_riverpod/legacy.dart`.
class SearchFilter extends Notifier<String> {
  @override
  String build() => '';

  void set(String value) => state = value;
}

final searchProvider = NotifierProvider<SearchFilter, String>(SearchFilter.new);
