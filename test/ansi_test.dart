import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshagent/room_server_client.dart';
import 'package:meshagent_flutter_dev/ansi.dart' as dev;
import 'package:meshagent_flutter_dev/containers.dart';
import 'package:meshagent_flutter_dev/trace_viewer.dart';
import 'package:meshagent_flutter_shadcn/chat/ansi.dart' as chat;
import 'package:shadcn_ui/shadcn_ui.dart' show ShadApp;

final converters = <String, String Function(String)>{
  'developer plain': dev.ansiToPlainText,
  'developer rich': (s) => dev.ansiToTextSpan(s).toPlainText(),
  'chat rich': (s) => chat.ansiToTextSpan(s).toPlainText(),
};

// Historical display semantics as a small-input compatibility oracle. Keep
// large adversarial inputs out of this intentionally shifting reference model.
String referenceText(String source) {
  final result = <int>[];
  var cursor = 0;
  for (final code in source.codeUnits) {
    if (code == 13) {
      cursor = 0;
    } else if (code == 8) {
      if (cursor > 0) result.removeAt(--cursor);
    } else if ((code < 32 || code == 127) && code != 27) {
      final inserted = code == 9 || code == 10
          ? [code]
          : [94, code == 127 ? 63 : code + 64];
      for (final value in inserted) {
        result.insert(cursor++, value);
      }
    } else if (cursor < result.length) {
      result[cursor++] = code;
    } else {
      result.add(code);
      cursor++;
    }
  }
  return String.fromCharCodes(result);
}

class TestLogStream implements LogStream<void> {
  TestLogStream(this.stream);
  @override
  final Stream<String> stream;
  @override
  Stream<LogProgress> get progress => const Stream.empty();
  @override
  Future<void> get result => Future.value();
  @override
  Future<void> cancel() async {}
}

void main() {
  for (final converter in converters.entries) {
    group(converter.key, () {
      test('preserves cursor, insertion, deletion and Unicode behavior', () {
        final cases = <String, String>{
          'abc\rX': 'Xbc',
          'abc\r\tX': '\tXbc',
          'abc\r\x01X': '^AXbc',
          'abc\rXY\bZ': 'XZ',
          'ab\ncd\rX': 'Xb\ncd',
          'abc\r\nX': '\nXbc',
          'abc\r\t\bZ': 'Zbc',
          'abc\r\r\bX': 'Xbc',
          'abc\rXY\r\t\bZ': 'ZYc',
          '\x00\x7f': '^@^?',
          'a\t\n😀é': 'a\t\n😀é',
        };
        for (final entry in cases.entries) {
          expect(
            converter.value(entry.key),
            entry.value,
            reason: entry.key.codeUnits.toString(),
          );
        }
      });

      test('matches historical behavior on mixed control sequences', () {
        final random = Random(127);
        const alphabet = [
          0,
          1,
          8,
          9,
          10,
          13,
          27,
          31,
          32,
          65,
          66,
          127,
          0xD83D,
          0xDE00,
        ];
        for (var i = 0; i < 2000; i++) {
          final source = String.fromCharCodes(
            List.generate(
              random.nextInt(80),
              (_) => alphabet[random.nextInt(alphabet.length)],
            ),
          );
          expect(
            converter.value(source),
            referenceText(source),
            reason: source.codeUnits.toString(),
          );
        }
      });

      test(
        'long control insertions and backspaces do not shift retained suffixes',
        () {
          const n = 100000;
          final prefix = 'x' * n;
          final watch = Stopwatch()..start();
          for (final control in ['\t', '\n', '\x01']) {
            final renderedControl = control == '\x01' ? '^A' : control;
            expect(
              converter.value('$prefix\r${control * n}!'),
              '${renderedControl * n}!${'x' * (n - 1)}',
            );
          }
          expect(
            converter.value('$prefix\r${'\t\b' * n}!'),
            '!${'x' * (n - 1)}',
          );
          expect(
            converter.value('$prefix\r${'y\r' * n}!'),
            '!${'x' * (n - 1)}',
          );
          watch.stop();
          // The vulnerable first payload alone takes seconds even at N=32,000.
          // Leave ample headroom for slow CI/browser runners on the linear path.
          expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
        },
      );
    });
  }

  test('rich and plain helpers preserve ANSI formatting and stripping', () {
    const source = '\x1b[31mred\x1b[0m plain\x1b[2K';
    expect(dev.ansiToPlainText(source), 'red plain');
    for (final (rich, color) in [
      (dev.ansiToTextSpan(source), const Color(0xFFFF443E)),
      (chat.ansiToTextSpan(source), const Color(0xFF800000)),
    ]) {
      expect(rich.toPlainText(), 'red plain');
      final red = rich.children!.first as TextSpan;
      expect(red.style!.color, color);
    }
  });

  testWidgets('telemetry display and search normalize the same log body', (
    tester,
  ) async {
    final events = <RoomEvent>[
      RoomLogEvent(
        type: 'otel.log',
        data: {
          'resourceLogs': [
            {
              'scopeLogs': [
                {
                  'logRecords': [
                    {
                      'timeUnixNano': '10',
                      'body': {'stringValue': 'abc\r\tX'},
                    },
                  ],
                },
              ],
            },
          ],
        },
      ),
    ];
    Widget viewer(String query) => ShadApp(
      home: Scaffold(
        body: LiveLogViewer(events: events, searchQuery: query),
      ),
    );
    for (final query in ['', 'Xbc']) {
      await tester.pumpWidget(viewer(query));
      expect(find.text('\tXbc', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(viewer('absent'));
    expect(find.text('\tXbc', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'container log rendering preserves internal controls after trimming',
    (tester) async {
      final controller = StreamController<String>();
      await tester.pumpWidget(
        ShadApp(
          home: Scaffold(
            body: ContainerLogStream(logs: TestLogStream(controller.stream)),
          ),
        ),
      );
      controller.add('abc\r\tX\n');
      await tester.pump();
      expect(find.text('\tXbc', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(controller.close);
    },
  );
}
