import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshagent/room_server_client.dart';
import 'package:meshagent_flutter_dev/trace_viewer.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show ShadApp, LucideIcons;

Span span(
  String id, {
  String? parent,
  String name = 'span',
  String trace = 'trace',
}) => Span(
  traceId: trace,
  spanId: id,
  parentSpanId: parent,
  name: name,
  kind: SpanKind.internal,
  startTimeUnixNano: 10,
  endTimeUnixNano: 20,
);

SpanCollection collection(List<Span> nodes) {
  final spans = SpanCollection();
  for (final node in nodes) {
    spans.add(node);
  }
  return spans;
}

List<String> ids(SpanCollection spans) => spans.map((s) => s.spanId).toList();

Widget harness(Widget child) => ShadApp(home: Scaffold(body: child));

RoomLogEvent event(List<Span> spans) => RoomLogEvent(
  type: 'otel.trace',
  data: {
    'resourceSpans': [
      {
        'scopeSpans': [
          {'spans': spans.map((s) => s.toJson()).toList()},
        ],
      },
    ],
  },
);

void main() {
  test('self and multi-node parent cycles terminate', () {
    expect(
      ids(
        filterTraceSpans(
          collection([span('a', parent: 'a', name: 'needle')]),
          'needle',
        ),
      ),
      ['a'],
    );
    final spans = collection([
      span('a', parent: 'b', name: 'needle'),
      span('b', parent: 'a'),
      span('c', parent: 'b'),
    ]);
    expect(ids(filterTraceSpans(spans, 'needle')), ['a', 'b', 'c']);
  });

  test(
    'matched leaf can enter an ancestor cycle without unrelated descendants',
    () {
      final spans = collection([
        span('a', parent: 'b'),
        span('b', parent: 'a'),
        span('c', parent: 'b', name: 'needle'),
        span('d', parent: 'a'),
      ]);
      expect(ids(filterTraceSpans(spans, 'needle')), ['c', 'b', 'a']);
    },
  );

  test(
    'nonmatching cycles do not hide matches; empty query preserves identity',
    () {
      final spans = collection([
        span('a', parent: 'a'),
        span('root', name: 'needle'),
      ]);
      expect(identical(filterTraceSpans(spans, '  '), spans), isTrue);
      expect(filterTraceSpans(spans, 'absent'), isEmpty);
      expect(ids(filterTraceSpans(spans, ' NeEdLe ')), ['root']);
    },
  );

  test(
    'search preserves ancestor and descendant ordering without unrelated siblings',
    () {
      final spans = collection([
        span('root'),
        span('match', parent: 'root', name: 'needle'),
        span('first', parent: 'match'),
        span('grandchild', parent: 'first'),
        span('second', parent: 'match'),
        span('sibling', parent: 'root'),
      ]);
      expect(ids(filterTraceSpans(spans, 'needle')), [
        'match',
        'root',
        'first',
        'grandchild',
        'second',
      ]);
    },
  );

  test(
    'previously visited matching ancestors still expand their descendants',
    () {
      final spans = collection([
        span('leaf', parent: 'root', name: 'needle'),
        span('root', name: 'needle'),
        span('sibling', parent: 'root'),
      ]);
      expect(ids(filterTraceSpans(spans, 'needle')), [
        'leaf',
        'root',
        'sibling',
      ]);
    },
  );

  test('deep valid traces and overlapping matches do not recurse', () {
    final spans = SpanCollection();
    for (var i = 0; i < 12000; i++) {
      spans.add(
        span(
          '$i',
          parent: i == 0 ? null : '${i - 1}',
          name: i == 0 ? 'needle' : 'span',
        ),
      );
    }
    expect(filterTraceSpans(spans, 'needle').length, 12000);
    expect(filterTraceSpans(spans, 'trace').length, 12000);
  });

  test(
    'trace-scoped children preserve legacy lookups and replacement ordering',
    () {
      final first = span('a', parent: 'root', trace: 'one');
      final foreign = span('b', parent: 'root', trace: 'two');
      final second = span('c', parent: 'root', trace: 'one');
      final spans = collection([first, foreign, second]);
      final updated = span('a', parent: 'root', trace: 'one', name: 'updated');
      spans.add(updated);
      expect(spans.getChildren('root'), [updated, foreign, second]);
      expect(spans.getChildren('root', traceId: 'one'), [updated, second]);
      spans.add(span('a', parent: 'other', trace: 'one', name: 'updated'));
      expect(spans.getChildren('root', traceId: 'one'), [second]);
      expect(spans.getChildren('other', traceId: 'one').single.name, 'updated');
    },
  );

  testWidgets(
    'public live viewer searches cycles and remains usable on updates',
    (tester) async {
      final events = <RoomEvent>[
        event([
          span('a', parent: 'a', name: 'needle'),
          span('safe', name: 'needle safe'),
        ]),
      ];
      await tester.pumpWidget(
        harness(LiveTraceViewer(events: events, searchQuery: 'needle')),
      );
      expect(find.byType(SpanTreeNodeViewer), findsOneWidget);
      expect(tester.takeException(), isNull);
      events.add(event([span('safe', name: 'needle updated')]));
      await tester.pumpWidget(
        harness(LiveTraceViewer(events: events, searchQuery: 'needle')),
      );
      final row = tester.widget<SpanTreeNodeViewer>(
        find.byType(SpanTreeNodeViewer),
      );
      expect(row.node.name, 'needle updated');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tree expansion does not cross trace IDs', (tester) async {
    final spans = collection([
      span('a', trace: 'one'),
      span('child', parent: 'a', trace: 'one'),
      span('b', parent: 'a', trace: 'two'),
      span('a', parent: 'b', trace: 'two'),
    ]);
    await tester.pumpWidget(harness(TraceViewer(spans: spans, depth: 0)));
    await tester.tap(find.byIcon(LucideIcons.chevronRight));
    await tester.pump();
    final rows = tester.widgetList<SpanTreeNodeViewer>(
      find.byType(SpanTreeNodeViewer),
    );
    expect(rows.map((r) => r.node.spanId), ['a', 'child']);
    expect(rows.every((r) => r.node.traceId == 'one'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'explicit parent-filter entry into a cycle cannot repeat ancestors',
    (tester) async {
      final spans = collection([
        span('a', parent: 'b'),
        span('b', parent: 'a'),
      ]);
      await tester.pumpWidget(
        harness(TraceViewer(spans: spans, filterParent: 'b', depth: 0)),
      );
      await tester.tap(find.byIcon(LucideIcons.chevronRight));
      await tester.pump();
      expect(find.byType(SpanTreeNodeViewer), findsNWidgets(2));
      expect(find.byIcon(LucideIcons.chevronRight), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
