// A complete, runnable swrly_hooks app in one file: a query, a mutation that
// invalidates it, and nothing else. Uses only `package:flutter/widgets.dart`
// so it runs against any design system (or none).
//
// For a fuller demo — hooks next to Provider, Riverpod and Bloc — see the
// example app in the swrly repository:
// https://github.com/redhotsixbull/swrly/tree/main/example/lib/patterns/hooks
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:swrly/swrly.dart';
import 'package:swrly_hooks/swrly_hooks.dart';

/// Stand-in for a real backend.
class FakeApi {
  final _todos = <String>['Read the swrly README'];

  Future<List<String>> getTodos() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return List.of(_todos);
  }

  Future<String> addTodo(String title) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _todos.add(title);
    return title;
  }
}

final api = FakeApi();

/// One definition per resource; every widget that reads it shares the cache
/// entry, so two of them mounted at once still make one request.
final todosQuery = Query<List<String>>(
  key: const ['todos'],
  fn: api.getTodos,
  staleTime: const Duration(seconds: 30),
);

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AddTodoButton(),
            SizedBox(height: 16),
            Expanded(child: TodoList()),
          ],
        ),
      ),
    );
  }
}

class TodoList extends HookWidget {
  const TodoList({super.key});

  @override
  Widget build(BuildContext context) {
    // Subscribes for as long as this widget is mounted: the first build
    // fetches, later ones are served from cache, and `invalidate()` refetches.
    final state = useSwrlyQuery(todosQuery);

    if (state.isLoading && !state.hasData) return const Text('Loading…');
    if (state.isError && !state.hasData) return Text('Failed: ${state.error}');

    return ListView(
      children: [
        for (final todo in state.data!) Text('• $todo'),
        if (state.isFetching) const Text('refreshing…'),
      ],
    );
  }
}

class AddTodoButton extends HookWidget {
  const AddTodoButton({super.key});

  @override
  Widget build(BuildContext context) {
    final add = useSwrlyMutation<String, String>(api.addTodo);
    final saving = add.state.isLoading;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: saving
              ? null
              : () async {
                  // `mutate` does not throw: a failed write lands in
                  // `add.state.error` (shown below).
                  await add.mutate('Try swrly_hooks');
                  // Refetch either way. After a success the list changed;
                  // after a failure the server may still have applied part of
                  // the write, and a refetch is the cheap way to find out.
                  todosQuery.invalidate();
                },
          child: Text(saving ? 'Saving…' : '+ Add a todo'),
        ),
        if (add.state.isError) Text('Could not save: ${add.state.error}'),
      ],
    );
  }
}
