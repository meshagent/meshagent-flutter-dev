import 'dart:math';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import 'package:meshagent/room_server_client.dart';
import 'package:meshagent_flutter_shadcn/meshagent_flutter_shadcn.dart';

import 'ansi.dart';
import 'typography.dart';

dynamic trimStrings(dynamic v) {
  if (v is String) {
    if (v.length > 128) {
      return "${v.substring(0, 128)}...";
    }
  }
  return v;
}

final DateFormat _traceViewerTimestampFormatter = DateFormat(
  'EEEE, MMMM d, y h:mm:ss.SSS a',
);
const double _traceTimelineBarHeight = 30.0;
const double _traceTimelineBarPadding = 8.0;
const double _traceTimelineRowHeight =
    _traceTimelineBarHeight + (_traceTimelineBarPadding * 2);

String formatTraceViewerTimestamp(DateTime timestamp) {
  return _traceViewerTimestampFormatter.format(timestamp);
}

String formatTraceViewerTimestampFromUnixNano(int unixNano) {
  return formatTraceViewerTimestamp(
    DateTime.fromMicrosecondsSinceEpoch(
      (unixNano / 1000).toInt(),
      isUtc: true,
    ).toLocal(),
  );
}

String formatTraceViewerDurationFromUnixNano({
  required int startTimeUnixNano,
  required int endTimeUnixNano,
}) {
  final durationNanos = max(0, endTimeUnixNano - startTimeUnixNano);
  final milliseconds = durationNanos / 1000000;
  var value = milliseconds.toStringAsFixed(3);
  value = value.replaceFirst(RegExp(r'\.?0+$'), '');
  return '$value ms';
}

class SpanCollection extends Iterable<Span> {
  SpanCollection();

  static const DeepCollectionEquality _spanEquality = DeepCollectionEquality();

  final List<Span> _spans = [];
  final List<Span> _rootSpans = [];
  final Map<String, List<Span>> _childSpans = {};
  final Map<String, Span> _spansById = {};

  static String _spanKey(Span span) => "${span.traceId}/${span.spanId}";

  bool add(Span span) {
    final key = _spanKey(span);
    final existing = _spansById[key];
    if (existing != null) {
      if (_spanEquality.equals(existing.toJson(), span.toJson())) {
        return false;
      }
      _replaceSpan(existing: existing, replacement: span);
      _spansById[key] = span;
      return true;
    }

    _spansById[key] = span;
    _spans.add(span);
    _insertIntoTree(span);
    return true;
  }

  void _insertIntoTree(Span span) {
    final parentSpanId = span.parentSpanId;
    if (parentSpanId == null) {
      _rootSpans.add(span);
      return;
    }

    _childSpans.putIfAbsent(parentSpanId, () => []).add(span);
  }

  void _removeFromTree(Span span) {
    final parentSpanId = span.parentSpanId;
    if (parentSpanId == null) {
      _rootSpans.remove(span);
      return;
    }

    final children = _childSpans[parentSpanId];
    if (children == null) {
      return;
    }
    children.remove(span);
    if (children.isEmpty) {
      _childSpans.remove(parentSpanId);
    }
  }

  void _replaceSpan({required Span existing, required Span replacement}) {
    final spanIndex = _spans.indexOf(existing);
    if (spanIndex == -1) {
      _spans.add(replacement);
    } else {
      _spans[spanIndex] = replacement;
    }

    if (existing.parentSpanId == replacement.parentSpanId) {
      final siblings = existing.parentSpanId == null
          ? _rootSpans
          : _childSpans[existing.parentSpanId!]!;
      final siblingIndex = siblings.indexOf(existing);
      if (siblingIndex == -1) {
        siblings.add(replacement);
      } else {
        siblings[siblingIndex] = replacement;
      }
      return;
    }

    _removeFromTree(existing);
    _insertIntoTree(replacement);
  }

  Iterable<Span> getRootSpans() {
    return _rootSpans.followedBy(
      _spans.where(
        (span) =>
            span.parentSpanId != null &&
            !_spansById.containsKey("${span.traceId}/${span.parentSpanId}"),
      ),
    );
  }

  Iterable<Span> getChildren(String parentSpanId, {String? traceId}) {
    final children = _childSpans[parentSpanId] ?? const <Span>[];
    return traceId == null
        ? children
        : children.where((span) => span.traceId == traceId);
  }

  void clear() {
    _spans.clear();
    _rootSpans.clear();
    _childSpans.clear();
    _spansById.clear();
  }

  @override
  Iterator<Span> get iterator {
    return _spans.iterator;
  }
}

class TraceViewer extends StatelessWidget {
  const TraceViewer({
    super.key,
    required this.spans,
    this.filterNames,
    this.filterParent,
    this.filterTraceId,
    this.ancestorSpanKeys = const {},
    required this.depth,
  });

  final Set<String>? filterNames;
  final String? filterParent;
  final String? filterTraceId;
  final Set<String> ancestorSpanKeys;
  final SpanCollection spans;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final List<Widget> children = [];

    int? start;
    int? end;
    for (final span in spans) {
      if (start == null || span.startTimeUnixNano < start) {
        start = span.startTimeUnixNano;
      }

      if (end == null || span.startTimeUnixNano > end) {
        end = span.startTimeUnixNano;
      }
    }

    start ??= DateTime.now().toUtc().microsecondsSinceEpoch * 1000;
    end ??= DateTime.now().toUtc().microsecondsSinceEpoch * 1000;

    for (final node
        in filterParent == null
            ? spans.getRootSpans()
            : spans.getChildren(filterParent!, traceId: filterTraceId)) {
      if (ancestorSpanKeys.contains(SpanCollection._spanKey(node))) {
        continue;
      }
      if (filterNames == null || filterNames!.contains(node.name)) {
        children.add(
          SpanTreeNodeViewer(
            node: node,
            spans: spans,
            start: start,
            end: end,
            depth: depth,
            ancestorSpanKeys: ancestorSpanKeys,
          ),
        );
      }
    }

    return Column(mainAxisSize: MainAxisSize.min, children: children);
  }
}

class SpanTreeNodeViewer extends StatefulWidget {
  const SpanTreeNodeViewer({
    super.key,
    required this.node,
    required this.spans,
    required this.start,
    required this.end,
    required this.depth,
    this.ancestorSpanKeys = const {},
  });

  final SpanCollection spans;
  final Span node;
  final int start;
  final int end;
  final int depth;
  final Set<String> ancestorSpanKeys;

  @override
  State<StatefulWidget> createState() {
    return _SpanTreeNodeViewer();
  }

  static final visualizers = <String, Widget Function(BuildContext, Span)>{
    "chatbot.thread.message": (context, span) => Container(
      padding: EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            "${span.attributes.where((a) => a.key == "from_participant_name").firstOrNull?.value.toString() ?? ""}:",
            style: ShadTheme.of(context).textTheme.p,
          ),

          ChatBubble(
            mine: false,
            text:
                span.attributes
                    .where((a) => a.key == "text")
                    .firstOrNull
                    ?.value
                    .toString() ??
                "",
          ),
        ],
      ),
    ),
  };
}

class _SpanTreeNodeViewer extends State<SpanTreeNodeViewer> {
  bool expanded = false;

  @override
  void didUpdateWidget(covariant SpanTreeNodeViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    setState(() {});
  }

  Widget visualize(Span node) {
    final borderColor = ShadTheme.of(context).colorScheme.border;
    if (SpanTreeNodeViewer.visualizers[node.name] != null) {
      return SpanTreeNodeViewer.visualizers[node.name]!(context, node);
    }
    return Container(
      width: double.infinity,
      margin: EdgeInsets.all(8),
      padding: EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        children: [
          for (final a in node.attributes) ...[
            Padding(
              padding: EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: ShadBadge(
                child: Text(
                  "${a.key} = ${trimStrings(a.value)}",
                  maxLines: 1,
                  textAlign: TextAlign.start,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget spanTooltip(Span node, Widget child) {
    return ShadTooltip(
      builder: (context) => SizedBox(
        width: 400,
        child: DefaultTextStyle(
          style: ShadTheme.of(context).textTheme.p,
          textAlign: TextAlign.left,
          child: visualize(node),
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ShadTheme.of(context).colorScheme;
    final node = widget.node;
    final duration = formatTraceViewerDurationFromUnixNano(
      startTimeUnixNano: node.startTimeUnixNano,
      endTimeUnixNano: node.endTimeUnixNano,
    );

    final totalDuration = widget.end - widget.start;
    final startPct =
        (node.startTimeUnixNano - widget.start) /
        (totalDuration == 0 ? 1 : totalDuration);
    final durationPct = min(
      1,
      (node.endTimeUnixNano - node.startTimeUnixNano) /
          (totalDuration == 0 ? 1 : totalDuration),
    );

    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: _traceTimelineRowHeight,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ShadGestureDetector(
                      cursor: SystemMouseCursors.click,
                      onTap: () {
                        setState(() {
                          expanded = !expanded;
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child:
                            (widget.spans
                                .getChildren(
                                  widget.node.spanId,
                                  traceId: widget.node.traceId,
                                )
                                .where(
                                  (span) =>
                                      !widget.ancestorSpanKeys.contains(
                                        SpanCollection._spanKey(span),
                                      ) &&
                                      SpanCollection._spanKey(span) !=
                                          SpanCollection._spanKey(widget.node),
                                )
                                .isNotEmpty)
                            ? Icon(
                                expanded
                                    ? LucideIcons.chevronDown
                                    : LucideIcons.chevronRight,
                                color: node.status?.code == "STATUS_CODE_ERROR"
                                    ? Colors.red
                                    : colorScheme.foreground,
                              )
                            : Icon(
                                LucideIcons.dot,
                                color: node.status?.code == "STATUS_CODE_ERROR"
                                    ? Colors.red
                                    : colorScheme.foreground,
                              ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(right: 10),
                      child: switch (node.status?.code) {
                        "STATUS_CODE_ERROR" => Icon(
                          LucideIcons.bug,
                          color: Colors.red,
                        ),
                        _ => Icon(
                          LucideIcons.clock,
                          color: ShadTheme.of(context).colorScheme.foreground,
                        ),
                      },
                    ),
                    SizedBox(
                      width: 300 - widget.depth * 20,
                      child: GestureDetector(
                        onTap: () {
                          showShadSheet(
                            side: ShadSheetSide.right,
                            context: context,
                            builder: (context) => ShadSheet(
                              title: Text("Span Details"),
                              constraints: BoxConstraints(
                                minWidth: 500,
                                maxWidth: 500,
                              ),
                              child: SelectionArea(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: "timestamp: ",
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(
                                            text:
                                                formatTraceViewerTimestampFromUnixNano(
                                                  node.startTimeUnixNano,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: "duration: ",
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(text: duration),
                                        ],
                                      ),
                                    ),
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: "name: ",
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(text: node.name),
                                        ],
                                      ),
                                    ),

                                    for (final attribute in node.attributes)
                                      Text.rich(
                                        TextSpan(
                                          children: [
                                            TextSpan(
                                              text: "${attribute.key}: ",
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            TextSpan(
                                              text: "${attribute.value}",
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                        child: Text(
                          "${node.name} ($duration)",
                          maxLines: 1,
                          textAlign: TextAlign.start,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.foreground,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.all(_traceTimelineBarPadding),
                    child: LayoutBuilder(
                      builder: (context, constraints) => SizedBox(
                        height: _traceTimelineBarHeight,
                        child: Stack(
                          children: [
                            Positioned(
                              top: 0,
                              bottom: 0,
                              left: startPct * constraints.maxWidth,
                              width: durationPct * constraints.maxWidth,
                              child: ShadTooltip(
                                builder: (context) {
                                  return Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          node.name,
                                          style: ShadTheme.of(context)
                                              .textTheme
                                              .muted
                                              .copyWith(
                                                color: colorScheme.foreground,
                                              ),
                                        ),
                                        Text(
                                          "Started: ${formatTraceViewerTimestampFromUnixNano(node.startTimeUnixNano)}",
                                        ),
                                        Text(
                                          "Ended: ${formatTraceViewerTimestampFromUnixNano(node.endTimeUnixNano)}",
                                        ),
                                        Text("Duration: $duration"),
                                      ],
                                    ),
                                  );
                                },
                                child: Container(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: Colors.green,
                                      width: 3,
                                    ),
                                    borderRadius: BorderRadius.circular(3),
                                    color: Colors.lightGreenAccent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  if (expanded && (node.status?.code == "STATUS_CODE_ERROR"))
                    Text(
                      node.status?.message ?? "an error was encountered",
                      style: TextStyle(color: Colors.red),
                    ),
                ],
              ),
            ),
          ],
        ),

        if (expanded)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 20),
              Expanded(
                child: TraceViewer(
                  spans: widget.spans,
                  filterParent: node.spanId,
                  filterTraceId: node.traceId,
                  ancestorSpanKeys: {
                    ...widget.ancestorSpanKeys,
                    SpanCollection._spanKey(node),
                  },
                  depth: widget.depth + 1,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class LiveLogViewer extends StatefulWidget {
  const LiveLogViewer({
    super.key,
    required this.events,
    this.searchQuery = "",
    this.levelFilter = LogLevelFilter.all,
    this.clearSignal = 0,
  });

  final List<RoomEvent> events;
  final String searchQuery;
  final LogLevelFilter levelFilter;
  final int clearSignal;

  @override
  State createState() => _LiveLogViewer();
}

class _LiveLogViewer extends State<LiveLogViewer> {
  final List<LogRecord> logs = [];
  final scrollController = ScrollController();
  int _processedEventCount = 0;

  @override
  void initState() {
    super.initState();
    _rebuildLogs();
  }

  @override
  void didUpdateWidget(covariant LiveLogViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldReset =
        widget.clearSignal != oldWidget.clearSignal ||
        !identical(widget.events, oldWidget.events) ||
        widget.events.length < _processedEventCount;
    if (shouldReset) {
      setState(_rebuildLogs);
      return;
    }

    if (widget.events.length > _processedEventCount) {
      final dirty = _processPendingEvents(autoScroll: true);
      if (dirty) {
        setState(() {});
      }
    }
  }

  String _renderedBody(LogRecord log) {
    return ansiToPlainText(log.body);
  }

  bool _matchesQuery(LogRecord log) {
    final query = widget.searchQuery.trim();
    if (query.isEmpty) {
      return true;
    }
    return _renderedBody(log).toLowerCase().contains(query.toLowerCase());
  }

  bool _matchesLevel(LogRecord log) {
    if (widget.levelFilter == LogLevelFilter.all) {
      return true;
    }
    return logLevelFilterForSeverity(log.severity) == widget.levelFilter;
  }

  InlineSpan _buildHighlightedBody({
    required String body,
    required TextStyle baseStyle,
    required String query,
    required Color highlightColor,
    required Color highlightTextColor,
  }) {
    if (query.isEmpty) {
      return TextSpan(text: body, style: baseStyle);
    }

    final queryLower = query.toLowerCase();
    final bodyLower = body.toLowerCase();

    final children = <InlineSpan>[];
    var start = 0;
    while (true) {
      final index = bodyLower.indexOf(queryLower, start);
      if (index < 0) {
        if (start < body.length) {
          children.add(TextSpan(text: body.substring(start), style: baseStyle));
        }
        break;
      }

      if (index > start) {
        children.add(
          TextSpan(text: body.substring(start, index), style: baseStyle),
        );
      }

      final matchEnd = index + query.length;
      children.add(
        TextSpan(
          text: body.substring(index, matchEnd),
          style: baseStyle.copyWith(
            backgroundColor: highlightColor,
            color: highlightTextColor,
            fontWeight: FontWeight.w700,
            decoration: TextDecoration.underline,
          ),
        ),
      );
      start = matchEnd;
    }

    return TextSpan(style: baseStyle, children: children);
  }

  void _rebuildLogs() {
    logs.clear();
    _processedEventCount = 0;
    _processPendingEvents(autoScroll: false);
  }

  bool _processPendingEvents({required bool autoScroll}) {
    var dirty = false;
    for (
      var index = _processedEventCount;
      index < widget.events.length;
      index += 1
    ) {
      dirty =
          _appendEvent(widget.events[index], autoScroll: autoScroll) || dirty;
    }
    _processedEventCount = widget.events.length;
    return dirty;
  }

  void _scheduleAutoScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollController.hasClients) {
        return;
      }
      if (scrollController.position.extentAfter < 100) {
        scrollController.jumpTo(scrollController.position.maxScrollExtent);
      }
    });
  }

  bool _appendEvent(RoomEvent event, {required bool autoScroll}) {
    if (event is! RoomLogEvent || event.name != "otel.log") {
      return false;
    }

    final export = OtlpLogExport.fromJson(event.data);
    var dirty = false;
    for (final resourceLogs in export.resourceLogs) {
      for (final scopeLogs in resourceLogs.scopeLogs) {
        if (scopeLogs.logRecords.isEmpty) {
          continue;
        }
        logs.addAll(scopeLogs.logRecords);
        dirty = true;
      }
    }

    if (dirty && autoScroll) {
      _scheduleAutoScroll();
    }

    return dirty;
  }

  @override
  void dispose() {
    scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.searchQuery.trim();
    final visibleLogs = logs
        .where((m) => _matchesLevel(m) && _matchesQuery(m))
        .toList();

    return SelectionArea(
      child: SuperListView(
        controller: scrollController,
        padding: const EdgeInsets.all(20.0),
        children: [
          for (final m in visibleLogs) ...[
            SizedBox(
              width: double.infinity,
              child: Row(
                crossAxisAlignment: .start,
                children: [
                  ShadGestureDetector(
                    cursor: SystemMouseCursors.click,
                    onTap: () {
                      showShadSheet(
                        side: ShadSheetSide.right,
                        context: context,
                        builder: (context) => ShadSheet(
                          title: Text("Log Details"),
                          constraints: BoxConstraints(
                            minWidth: 500,
                            maxWidth: 500,
                          ),
                          child: SelectionArea(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: "timestamp: ",
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      TextSpan(
                                        text:
                                            formatTraceViewerTimestampFromUnixNano(
                                              m.timeUnixNano,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: "severity: ",
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      TextSpan(text: m.severity.name),
                                    ],
                                  ),
                                ),

                                for (final attribute in m.attributes)
                                  Text.rich(
                                    TextSpan(
                                      children: [
                                        TextSpan(
                                          text: "${attribute.key}: ",
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        TextSpan(text: "${attribute.value}"),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 3),
                      child: Icon(LucideIcons.chevronRight),
                    ),
                  ),

                  SizedBox(width: 6),
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final baseStyle = meshagentDeveloperCodeTextStyle
                            .copyWith(
                              color: switch (m.severity) {
                                Severity.warn => Colors.orange,
                                Severity.warn2 => Colors.orange,
                                Severity.warn3 => Colors.orange,
                                Severity.warn4 => Colors.orange,
                                Severity.error => Colors.red,
                                Severity.error2 => Colors.red,
                                Severity.error3 => Colors.red,
                                Severity.error4 => Colors.red,
                                _ => ShadTheme.of(
                                  context,
                                ).colorScheme.foreground,
                              },
                              height: 1.5,
                            );
                        if (query.isEmpty) {
                          return Text.rich(
                            ansiToTextSpan(m.body, baseStyle: baseStyle),
                          );
                        }

                        final body = _renderedBody(m);
                        final isDark =
                            Theme.of(context).brightness == Brightness.dark;
                        final highlightColor = isDark
                            ? const Color(0xFF8A6A00)
                            : const Color(0xFFFFEB3B);
                        final highlightTextColor = isDark
                            ? Colors.white
                            : Colors.black;

                        return Text.rich(
                          _buildHighlightedBody(
                            body: body,
                            baseStyle: baseStyle,
                            query: query,
                            highlightColor: highlightColor,
                            highlightTextColor: highlightTextColor,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum LiveMetricKind { sum, histogram }

class LiveMetricSnapshot {
  const LiveMetricSnapshot({
    required this.key,
    required this.unit,
    required this.kind,
    this.value,
    this.count,
    this.sum,
    this.min,
    this.max,
    this.bucketCounts = const [],
    this.explicitBounds = const [],
  });

  final String key;
  final String unit;
  final LiveMetricKind kind;
  final num? value;
  final int? count;
  final num? sum;
  final num? min;
  final num? max;
  final List<int> bucketCounts;
  final List<num> explicitBounds;

  num? get average {
    final count = this.count;
    final sum = this.sum;
    if (count == null || count == 0 || sum == null) {
      return null;
    }
    return sum / count;
  }

  num? estimateQuantile(double quantile) {
    final count = this.count;
    if (count == null || count <= 0 || bucketCounts.isEmpty) {
      return null;
    }

    final target = count * quantile;
    var running = 0;
    for (var index = 0; index < bucketCounts.length; index += 1) {
      running += bucketCounts[index];
      if (running < target) {
        continue;
      }

      if (index < explicitBounds.length) {
        return explicitBounds[index];
      }
      return explicitBounds.isEmpty ? max : explicitBounds.last;
    }

    return max;
  }

  String format({Map<String, dynamic>? pricing}) {
    return switch (kind) {
      LiveMetricKind.sum =>
        "$key = ${_formatMetricNumber(value ?? 0)} $unit${_priceSuffix(pricing, key, value ?? 0)}",
      LiveMetricKind.histogram =>
        "$key count=${count ?? 0} avg=${_formatOptionalMetricNumber(average)} $unit "
            "min=${_formatOptionalMetricNumber(min)} max=${_formatOptionalMetricNumber(max)} "
            "p50=${_formatOptionalMetricNumber(estimateQuantile(0.50))} "
            "p95=${_formatOptionalMetricNumber(estimateQuantile(0.95))} "
            "buckets=${_formatBuckets(bucketCounts, explicitBounds)}",
    };
  }
}

class LiveMetricAccumulator {
  final Map<String, _LiveMetricEntry> _entries = {};

  List<LiveMetricSnapshot> get snapshots {
    final snapshots = _entries.values.map((entry) => entry.snapshot()).toList();
    snapshots.sort((left, right) => left.key.compareTo(right.key));
    return snapshots;
  }

  void clear() {
    _entries.clear();
  }

  bool addExport(OtlpMetricExport export) {
    var dirty = false;
    for (final rm in export.resourceMetrics) {
      for (final sm in rm.scopeMetrics) {
        for (final metric in sm.metrics) {
          dirty = _addMetric(metric) || dirty;
        }
      }
    }
    return dirty;
  }

  bool addSessionMetric(Map<String, dynamic> metric) {
    final metricName = metric['metric_name']?.toString() ?? "";
    if (metricName.isEmpty) {
      return false;
    }

    final unit = metric['metric_unit']?.toString() ?? "";
    final attributes = _stringMap(metric['metric_attributes']);
    final key = _metricKeyFromMap(metricName, attributes);
    final kind = metric['kind']?.toString() ?? "sum";

    if (kind == "histogram") {
      final entry = _entries.putIfAbsent(
        key,
        () => _LiveMetricEntry.histogram(key: key, unit: unit),
      );
      entry.addHistogramFields(
        count: _parseMetricInt(metric['count']) ?? 0,
        sum: _parseMetricNum(metric['sum']),
        min: _parseMetricNum(metric['min']),
        max: _parseMetricNum(metric['max']),
        bucketCounts: (metric['bucket_counts'] as List<dynamic>? ?? [])
            .map((value) => _parseMetricInt(value) ?? 0)
            .toList(),
        explicitBounds: (metric['explicit_bounds'] as List<dynamic>? ?? [])
            .map((value) => _parseMetricNum(value) ?? 0)
            .toList(),
      );
      return true;
    }

    final value = _parseMetricNum(metric['value']);
    if (value == null) {
      return false;
    }
    final entry = _entries.putIfAbsent(
      key,
      () => _LiveMetricEntry.sum(key: key, unit: unit),
    );
    entry.addNumber(value);
    return true;
  }

  bool _addMetric(Metric metric) {
    var dirty = false;
    final unit = metric.unit ?? "";

    for (final dp in metric.sum?.dataPoints ?? <NumberDataPoint>[]) {
      final key = _metricKey(metric.name, dp.attributes);
      final entry = _entries.putIfAbsent(
        key,
        () => _LiveMetricEntry.sum(key: key, unit: unit),
      );
      entry.addNumber(dp.value);
      dirty = true;
    }

    for (final dp in metric.gauge?.dataPoints ?? <NumberDataPoint>[]) {
      final key = _metricKey(metric.name, dp.attributes);
      final entry = _entries.putIfAbsent(
        key,
        () => _LiveMetricEntry.sum(key: key, unit: unit),
      );
      entry.addNumber(dp.value);
      dirty = true;
    }

    for (final dp in metric.histogram?.dataPoints ?? <HistogramDataPoint>[]) {
      final key = _metricKey(metric.name, dp.attributes);
      final entry = _entries.putIfAbsent(
        key,
        () => _LiveMetricEntry.histogram(key: key, unit: unit),
      );
      entry.addHistogram(dp);
      dirty = true;
    }

    return dirty;
  }
}

class _LiveMetricEntry {
  _LiveMetricEntry.sum({required this.key, required this.unit})
    : kind = LiveMetricKind.sum;

  _LiveMetricEntry.histogram({required this.key, required this.unit})
    : kind = LiveMetricKind.histogram;

  final String key;
  String unit;
  final LiveMetricKind kind;
  num value = 0;
  int count = 0;
  num sum = 0;
  num? min;
  num? max;
  List<int> bucketCounts = const [];
  List<num> explicitBounds = const [];

  void addNumber(num value) {
    this.value += value;
  }

  void addHistogram(HistogramDataPoint dataPoint) {
    addHistogramFields(
      count: dataPoint.count,
      sum: dataPoint.sum,
      min: dataPoint.min,
      max: dataPoint.max,
      bucketCounts: dataPoint.bucketCounts,
      explicitBounds: dataPoint.explicitBounds,
    );
  }

  void addHistogramFields({
    required int count,
    required num? sum,
    required num? min,
    required num? max,
    required List<int> bucketCounts,
    required List<num> explicitBounds,
  }) {
    this.count += count;
    this.sum += sum ?? 0;
    this.min = _minNullable(this.min, min);
    this.max = _maxNullable(this.max, max);

    if (explicitBounds.isNotEmpty) {
      this.explicitBounds = List<num>.of(explicitBounds);
    }

    if (this.bucketCounts.length != bucketCounts.length) {
      this.bucketCounts = List<int>.filled(bucketCounts.length, 0);
    }
    for (var index = 0; index < bucketCounts.length; index += 1) {
      this.bucketCounts[index] += bucketCounts[index];
    }
  }

  LiveMetricSnapshot snapshot() => LiveMetricSnapshot(
    key: key,
    unit: unit,
    kind: kind,
    value: kind == LiveMetricKind.sum ? value : null,
    count: kind == LiveMetricKind.histogram ? count : null,
    sum: kind == LiveMetricKind.histogram ? sum : null,
    min: kind == LiveMetricKind.histogram ? min : null,
    max: kind == LiveMetricKind.histogram ? max : null,
    bucketCounts: kind == LiveMetricKind.histogram
        ? List<int>.unmodifiable(bucketCounts)
        : const [],
    explicitBounds: kind == LiveMetricKind.histogram
        ? List<num>.unmodifiable(explicitBounds)
        : const [],
  );
}

String _metricKey(String metricName, List<Attribute> attributes) {
  final values = <String, String>{};
  for (final attr in attributes) {
    values[attr.key] = attr.value?.toString() ?? "";
  }
  return _metricKeyFromMap(metricName, values);
}

String _metricKeyFromMap(String metricName, Map<String, String> attributes) {
  final provider = attributes["provider"];
  final model = attributes["model"];
  if (model != null && provider != null) {
    return "$provider/$model/$metricName";
  }
  return metricName;
}

Map<String, String> _stringMap(dynamic value) {
  if (value is! Map) {
    return const {};
  }
  return value.map(
    (key, value) => MapEntry(key.toString(), value?.toString() ?? ""),
  );
}

num? _minNullable(num? left, num? right) {
  if (left == null) return right;
  if (right == null) return left;
  return min(left, right);
}

num? _maxNullable(num? left, num? right) {
  if (left == null) return right;
  if (right == null) return left;
  return max(left, right);
}

String _formatMetricNumber(num value) {
  if (value is int) {
    return value.toString();
  }
  return value.toStringAsFixed(value.abs() >= 10 ? 2 : 4);
}

String _formatOptionalMetricNumber(num? value) {
  return value == null ? "n/a" : _formatMetricNumber(value);
}

String _formatBuckets(List<int> bucketCounts, List<num> explicitBounds) {
  if (bucketCounts.isEmpty) {
    return "[]";
  }

  final parts = <String>[];
  for (var index = 0; index < bucketCounts.length; index += 1) {
    final label = index < explicitBounds.length
        ? "<=${_formatMetricNumber(explicitBounds[index])}"
        : ">${explicitBounds.isEmpty ? "inf" : _formatMetricNumber(explicitBounds.last)}";
    parts.add("$label:${bucketCounts[index]}");
  }
  return "[${parts.join(", ")}]";
}

String _priceSuffix(Map<String, dynamic>? data, String key, num value) {
  final parts = key.split("/");
  if (parts.length == 3) {
    final provider = parts[0];
    final model = parts[1];
    final unit = parts[2];

    final price = data?[provider]?[model]?[unit] as num?;

    if (price != null) {
      return " = \$${(value * price).toStringAsFixed(5)}";
    }
  }
  return "";
}

class LiveMetricsViewer extends StatefulWidget {
  const LiveMetricsViewer({super.key, required this.events, this.pricing});

  final Map<String, dynamic>? pricing;
  final List<RoomEvent> events;

  @override
  State createState() => _LiveMetricsViewer();
}

class _LiveMetricsViewer extends State<LiveMetricsViewer> {
  final LiveMetricAccumulator metrics = LiveMetricAccumulator();
  int _processedEventCount = 0;

  @override
  void initState() {
    super.initState();
    _rebuildMetrics();
  }

  @override
  void didUpdateWidget(covariant LiveMetricsViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldReset =
        !identical(widget.events, oldWidget.events) ||
        widget.events.length < _processedEventCount;
    if (shouldReset) {
      setState(_rebuildMetrics);
      return;
    }

    if (widget.events.length > _processedEventCount) {
      final dirty = _processPendingEvents();
      if (dirty) {
        setState(() {});
      }
    }
  }

  void _rebuildMetrics() {
    metrics.clear();
    _processedEventCount = 0;
    _processPendingEvents();
  }

  bool _processPendingEvents() {
    var dirty = false;
    for (
      var index = _processedEventCount;
      index < widget.events.length;
      index += 1
    ) {
      dirty = _appendEvent(widget.events[index]) || dirty;
    }
    _processedEventCount = widget.events.length;
    return dirty;
  }

  bool _appendEvent(RoomEvent event) {
    if (event is! RoomLogEvent || event.name != "otel.metric") {
      return false;
    }

    final export = OtlpMetricExport.fromJson(event.data);
    return metrics.addExport(export);
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.all(20.0), // Adjust padding as needed
          child: SelectableText.rich(
            TextSpan(
              style: meshagentDeveloperCodeTextStyle.copyWith(
                color: ShadTheme.of(context).colorScheme.foreground,
                height: 1.5,
              ),
              children: [
                for (final metric in metrics.snapshots)
                  TextSpan(text: "${metric.format(pricing: widget.pricing)}\n"),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

bool _matchesQuery(Span span, String query) {
  if (query.isEmpty) {
    return true;
  }

  if (span.name.toLowerCase().contains(query)) {
    return true;
  }
  if (span.traceId.toLowerCase().contains(query)) {
    return true;
  }
  if (span.spanId.toLowerCase().contains(query)) {
    return true;
  }
  if ((span.parentSpanId ?? "").toLowerCase().contains(query)) {
    return true;
  }
  if ((span.status?.message ?? "").toLowerCase().contains(query)) {
    return true;
  }

  for (final attribute in span.attributes) {
    if (attribute.key.toLowerCase().contains(query)) {
      return true;
    }
    if ("${attribute.value}".toLowerCase().contains(query)) {
      return true;
    }
  }

  return false;
}

/// Select matching spans and their ancestors/descendants without following cycles.
SpanCollection filterTraceSpans(SpanCollection spans, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty) {
    return spans;
  }

  final filteredSpans = SpanCollection();
  final spansByKey = <String, Span>{};
  final childrenByKey = <String, List<Span>>{};

  for (final span in spans) {
    spansByKey[SpanCollection._spanKey(span)] = span;
    final parentSpanId = span.parentSpanId;
    if (parentSpanId == null) {
      continue;
    }
    childrenByKey
        .putIfAbsent("${span.traceId}/$parentSpanId", () => <Span>[])
        .add(span);
  }

  final visitedAncestors = <String>{};
  final visitedDescendants = <String>{};
  for (final span in spans) {
    if (!_matchesQuery(span, query)) {
      continue;
    }

    Span? current = span;
    while (current != null &&
        visitedAncestors.add(SpanCollection._spanKey(current))) {
      filteredSpans.add(current);
      final parentSpanId = current.parentSpanId;
      if (parentSpanId == null) {
        break;
      }
      current = spansByKey["${current.traceId}/$parentSpanId"];
    }
    // Keep this separate from ancestor visitation: a matched ancestor's other
    // descendants still belong in the result. Use a stack for deep valid trees.
    final pending = <Span>[span];
    while (pending.isNotEmpty) {
      final descendant = pending.removeLast();
      final key = SpanCollection._spanKey(descendant);
      if (!visitedDescendants.add(key)) {
        continue;
      }
      filteredSpans.add(descendant);
      pending.addAll((childrenByKey[key] ?? const <Span>[]).reversed);
    }
  }

  return filteredSpans;
}

class LiveTraceViewer extends StatefulWidget {
  const LiveTraceViewer({
    super.key,
    required this.events,
    this.searchQuery = "",
  });

  final List<RoomEvent> events;
  final String searchQuery;

  @override
  State createState() => _LiveTraceViewerState();
}

class _LiveTraceViewerState extends State<LiveTraceViewer> {
  final spans = SpanCollection();
  int _processedEventCount = 0;

  @override
  void initState() {
    super.initState();
    _rebuildTraces();
  }

  @override
  void didUpdateWidget(covariant LiveTraceViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldReset =
        !identical(widget.events, oldWidget.events) ||
        widget.events.length < _processedEventCount;
    if (shouldReset) {
      setState(_rebuildTraces);
      return;
    }

    if (widget.events.length > _processedEventCount) {
      final dirty = _processPendingEvents();
      if (dirty) {
        setState(() {});
      }
    }
  }

  void _rebuildTraces() {
    spans.clear();
    _processedEventCount = 0;
    _processPendingEvents();
  }

  bool _processPendingEvents() {
    var dirty = false;
    for (
      var index = _processedEventCount;
      index < widget.events.length;
      index += 1
    ) {
      dirty = _appendEvent(widget.events[index]) || dirty;
    }
    _processedEventCount = widget.events.length;
    return dirty;
  }

  bool _appendEvent(RoomEvent event) {
    if (event is! RoomLogEvent || event.name != "otel.trace") {
      return false;
    }

    final trace = OtlpTraceExport.fromJson(event.data);
    var dirty = false;
    for (final rs in trace.resourceSpans) {
      for (final ss in rs.scopeSpans) {
        for (final span in ss.spans) {
          dirty = spans.add(span) || dirty;
        }
      }
    }
    return dirty;
  }

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      child: ListView(
        children: [
          TraceViewer(
            spans: filterTraceSpans(spans, widget.searchQuery),
            depth: 1,
          ),
        ],
      ),
    );
  }
}

// otel_trace.dart
/// ─────────────────────────────────────────────────────────────────────────────
///  ENUMS & VALUE HELPERS
/// ─────────────────────────────────────────────────────────────────────────────

enum SpanKind { unspecified, internal, server, client, producer, consumer }

SpanKind _kindFromJson(String? v) => switch (v) {
  'SPAN_KIND_INTERNAL' => SpanKind.internal,
  'SPAN_KIND_SERVER' => SpanKind.server,
  'SPAN_KIND_CLIENT' => SpanKind.client,
  'SPAN_KIND_PRODUCER' => SpanKind.producer,
  'SPAN_KIND_CONSUMER' => SpanKind.consumer,
  _ => SpanKind.unspecified,
};

String _kindToJson(SpanKind k) => switch (k) {
  SpanKind.internal => 'SPAN_KIND_INTERNAL',
  SpanKind.server => 'SPAN_KIND_SERVER',
  SpanKind.client => 'SPAN_KIND_CLIENT',
  SpanKind.producer => 'SPAN_KIND_PRODUCER',
  SpanKind.consumer => 'SPAN_KIND_CONSUMER',
  SpanKind.unspecified => 'SPAN_KIND_UNSPECIFIED',
};

dynamic _unwrapValue(Map<String, dynamic> wrapped) =>
    wrapped.entries.first.value; // {stringValue: "..."} → "..."

Map<String, dynamic> _wrapValue(dynamic v) {
  String key = switch (v) {
    String() => 'stringValue',
    bool() => 'boolValue',
    int() => 'intValue',
    double() => 'doubleValue',
    List() => 'arrayValue',
    Map() => 'kvlistValue',
    _ => 'stringValue',
  };
  return {key: v};
}

/// ─────────────────────────────────────────────────────────────────────────────
///  MODEL CLASSES
/// ─────────────────────────────────────────────────────────────────────────────

class Attribute {
  Attribute(this.key, this.value);
  final String key;
  final dynamic value;

  factory Attribute.fromJson(Map<String, dynamic> j) =>
      Attribute(j['key'], _unwrapValue(j['value'] as Map<String, dynamic>));

  Map<String, dynamic> toJson() => {'key': key, 'value': _wrapValue(value)};
}

class Status {
  Status({required this.code, this.message});
  final String code; // 0=UNSET, 1=OK, 2=ERROR (per OTEL proto enum)
  final String? message;

  factory Status.fromJson(Map<String, dynamic> j) =>
      Status(code: j['code'] ?? "STATUS_CODE_UNSET", message: j['message']);

  Map<String, dynamic> toJson() => {
    'code': code,
    if (message != null) 'message': message,
  };
}

class Span {
  Span({
    required this.traceId,
    required this.spanId,
    this.parentSpanId,
    required this.name,
    required this.kind,
    required this.startTimeUnixNano,
    required this.endTimeUnixNano,
    this.attributes = const [],
    this.status,
    this.flags,
  });

  final String traceId; // base64-encoded by OTLP/JSON
  final String spanId; // base64-encoded
  final String? parentSpanId;
  final String name;
  final SpanKind kind;
  final int startTimeUnixNano;
  final int endTimeUnixNano;
  final List<Attribute> attributes;
  final Status? status;
  final int? flags;

  factory Span.fromJson(Map<String, dynamic> j) => Span(
    traceId: j['traceId'],
    spanId: j['spanId'],
    parentSpanId: j['parentSpanId'],
    name: j['name'] ?? '',
    kind: _kindFromJson(j['kind']),
    startTimeUnixNano: int.parse(j['startTimeUnixNano'].toString()),
    endTimeUnixNano: int.parse(j['endTimeUnixNano'].toString()),
    attributes: (j['attributes'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(Attribute.fromJson)
        .toList(),
    status: j['status'] != null ? Status.fromJson(j['status']) : null,
    flags: j['flags'],
  );

  Map<String, dynamic> toJson() => {
    'traceId': traceId,
    'spanId': spanId,
    if (parentSpanId != null) 'parentSpanId': parentSpanId,
    'name': name,
    'kind': _kindToJson(kind),
    'startTimeUnixNano': startTimeUnixNano,
    'endTimeUnixNano': endTimeUnixNano,
    if (attributes.isNotEmpty)
      'attributes': attributes.map((a) => a.toJson()).toList(),
    if (status != null) 'status': status!.toJson(),
    if (flags != null) 'flags': flags,
  };
}

/* ───────── Wrapper layers (ScopeSpans, ResourceSpans, Export) ───────── */

class Scope {
  Scope({required this.name});
  final String name;

  factory Scope.fromJson(Map<String, dynamic> j) =>
      Scope(name: j['name'] ?? '');

  Map<String, dynamic> toJson() => {'name': name};
}

class ScopeSpans {
  ScopeSpans({required this.scope, required this.spans});
  final Scope scope;
  final List<Span> spans;

  factory ScopeSpans.fromJson(Map<String, dynamic> j) => ScopeSpans(
    scope: Scope.fromJson(j['scope'] ?? const {}),
    spans: (j['spans'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(Span.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'scope': scope.toJson(),
    'spans': spans.map((s) => s.toJson()).toList(),
  };
}

class Resource {
  Resource({this.attributes = const []});
  final List<Attribute> attributes;

  factory Resource.fromJson(Map<String, dynamic> j) => Resource(
    attributes: (j['attributes'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(Attribute.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'attributes': attributes.map((a) => a.toJson()).toList(),
  };
}

class ResourceSpans {
  ResourceSpans({required this.resource, required this.scopeSpans});
  final Resource resource;
  final List<ScopeSpans> scopeSpans;

  factory ResourceSpans.fromJson(Map<String, dynamic> j) => ResourceSpans(
    resource: Resource.fromJson(j['resource'] ?? const {}),
    scopeSpans: (j['scopeSpans'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ScopeSpans.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resource': resource.toJson(),
    'scopeSpans': scopeSpans.map((s) => s.toJson()).toList(),
  };
}

class OtlpTraceExport {
  OtlpTraceExport({required this.resourceSpans});
  final List<ResourceSpans> resourceSpans;

  /// Convenience factory to parse straight from a JSON string.
  factory OtlpTraceExport.fromJsonString(String jsonStr) =>
      OtlpTraceExport.fromJson(json.decode(jsonStr) as Map<String, dynamic>);

  factory OtlpTraceExport.fromJson(Map<String, dynamic> j) => OtlpTraceExport(
    resourceSpans: (j['resourceSpans'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ResourceSpans.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resourceSpans': resourceSpans.map((r) => r.toJson()).toList(),
  };

  /// Helper to flatten all nested spans into a single list.
  List<Span> allSpans() => [
    for (final rs in resourceSpans)
      for (final ss in rs.scopeSpans) ...ss.spans,
  ];
}

/// ─────────────────────────────────────────────────────────────────────────────
///  LOG-SPECIFIC ENUMS & MODELS
/// ─────────────────────────────────────────────────────────────────────────────

enum Severity {
  unspecified,
  trace,
  trace2,
  trace3,
  trace4,
  debug,
  debug2,
  debug3,
  debug4,
  info,
  info2,
  info3,
  info4,
  warn,
  warn2,
  warn3,
  warn4,
  error,
  error2,
  error3,
  error4,
  fatal,
  fatal2,
  fatal3,
  fatal4,
}

enum LogLevelFilter { all, trace, debug, info, warn, error, fatal }

String logLevelFilterLabel(LogLevelFilter level) {
  return switch (level) {
    LogLevelFilter.all => "All levels",
    LogLevelFilter.trace => "Trace",
    LogLevelFilter.debug => "Debug",
    LogLevelFilter.info => "Info",
    LogLevelFilter.warn => "Warn",
    LogLevelFilter.error => "Error",
    LogLevelFilter.fatal => "Fatal",
  };
}

LogLevelFilter? logLevelFilterForSeverity(Severity severity) {
  return switch (severity) {
    Severity.trace ||
    Severity.trace2 ||
    Severity.trace3 ||
    Severity.trace4 => LogLevelFilter.trace,
    Severity.debug ||
    Severity.debug2 ||
    Severity.debug3 ||
    Severity.debug4 => LogLevelFilter.debug,
    Severity.info ||
    Severity.info2 ||
    Severity.info3 ||
    Severity.info4 => LogLevelFilter.info,
    Severity.warn ||
    Severity.warn2 ||
    Severity.warn3 ||
    Severity.warn4 => LogLevelFilter.warn,
    Severity.error ||
    Severity.error2 ||
    Severity.error3 ||
    Severity.error4 => LogLevelFilter.error,
    Severity.fatal ||
    Severity.fatal2 ||
    Severity.fatal3 ||
    Severity.fatal4 => LogLevelFilter.fatal,
    Severity.unspecified => null,
  };
}

Severity _sevFromJson(String? s) {
  if (s == null) return Severity.unspecified;
  final norm = s.replaceFirst('SEVERITY_NUMBER_', '').toLowerCase();
  return Severity.values.firstWhere(
    (e) => e.name == norm,
    orElse: () => Severity.unspecified,
  );
}

String _sevToJson(Severity sev) => 'SEVERITY_NUMBER_${sev.name.toUpperCase()}';

class LogRecord {
  LogRecord({
    required this.timeUnixNano,
    this.observedTimeUnixNano,
    required this.severity,
    this.severityText,
    required this.body,
    this.attributes = const [],
  });

  final int timeUnixNano;
  final int? observedTimeUnixNano;
  final Severity severity;
  final String? severityText;
  final dynamic body; // string / int / double / map / list …
  final List<Attribute> attributes;

  factory LogRecord.fromJson(Map<String, dynamic> j) => LogRecord(
    timeUnixNano: int.parse(j['timeUnixNano'].toString()),
    observedTimeUnixNano: j['observedTimeUnixNano'] != null
        ? int.parse(j['observedTimeUnixNano'].toString())
        : null,
    severity: _sevFromJson(j['severityNumber']),
    severityText: j['severityText'],
    body: _unwrapValue(j['body'] as Map<String, dynamic>),
    attributes: (j['attributes'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(Attribute.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'timeUnixNano': timeUnixNano,
    if (observedTimeUnixNano != null)
      'observedTimeUnixNano': observedTimeUnixNano,
    'severityNumber': _sevToJson(severity),
    if (severityText != null) 'severityText': severityText,
    'body': _wrapValue(body),
    if (attributes.isNotEmpty)
      'attributes': attributes.map((a) => a.toJson()).toList(),
  };
}

class ScopeLogs {
  ScopeLogs({required this.scope, required this.logRecords});
  final Scope scope;
  final List<LogRecord> logRecords;

  factory ScopeLogs.fromJson(Map<String, dynamic> j) => ScopeLogs(
    scope: Scope.fromJson(j['scope'] ?? const {}),
    logRecords: (j['logRecords'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(LogRecord.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'scope': scope.toJson(),
    'logRecords': logRecords.map((l) => l.toJson()).toList(),
  };
}

class ResourceLogs {
  ResourceLogs({required this.resource, required this.scopeLogs});
  final Resource resource;
  final List<ScopeLogs> scopeLogs;

  factory ResourceLogs.fromJson(Map<String, dynamic> j) => ResourceLogs(
    resource: Resource.fromJson(j['resource'] ?? const {}),
    scopeLogs: (j['scopeLogs'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ScopeLogs.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resource': resource.toJson(),
    'scopeLogs': scopeLogs.map((s) => s.toJson()).toList(),
  };
}

class OtlpLogExport {
  OtlpLogExport({required this.resourceLogs});
  final List<ResourceLogs> resourceLogs;

  /// Parse directly from a JSON string (file / network / etc.).
  factory OtlpLogExport.fromJsonString(String jsonStr) =>
      OtlpLogExport.fromJson(json.decode(jsonStr) as Map<String, dynamic>);

  factory OtlpLogExport.fromJson(Map<String, dynamic> j) => OtlpLogExport(
    resourceLogs: (j['resourceLogs'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ResourceLogs.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resourceLogs': resourceLogs.map((r) => r.toJson()).toList(),
  };

  /// Flatten all nested LogRecords into a single list for convenience.
  List<LogRecord> allLogs() => [
    for (final rl in resourceLogs)
      for (final sl in rl.scopeLogs) ...sl.logRecords,
  ];
}

// otel_metric.dart
// ─────────────────────────────────────────────────────────────────────────────
//  ENUMS & VALUE HELPERS
// ─────────────────────────────────────────────────────────────────────────────

enum AggregationTemporality { unspecified, delta, cumulative }

AggregationTemporality _aggFromJson(String? v) => switch (v) {
  'AGGREGATION_TEMPORALITY_DELTA' => AggregationTemporality.delta,
  'AGGREGATION_TEMPORALITY_CUMULATIVE' => AggregationTemporality.cumulative,
  _ => AggregationTemporality.unspecified,
};

String _aggToJson(AggregationTemporality t) => switch (t) {
  AggregationTemporality.delta => 'AGGREGATION_TEMPORALITY_DELTA',
  AggregationTemporality.cumulative => 'AGGREGATION_TEMPORALITY_CUMULATIVE',
  AggregationTemporality.unspecified => 'AGGREGATION_TEMPORALITY_UNSPECIFIED',
};

// We already have Attribute / _unwrapValue / _wrapValue helpers in the trace
// & log parsers – reuse them here.

// ─────────────────────────────────────────────────────────────────────────────
//  MODEL CLASSES
// ─────────────────────────────────────────────────────────────────────────────

/// Individual data-point for numeric metrics (sum / gauge).
class NumberDataPoint {
  NumberDataPoint({
    required this.startTimeUnixNano,
    required this.timeUnixNano,
    required this.value,
    this.attributes = const [],
  });

  final int startTimeUnixNano;
  final int timeUnixNano;
  final num value;
  final List<Attribute> attributes;

  factory NumberDataPoint.fromJson(Map<String, dynamic> j) {
    // OTLP/JSON may use asDouble, asInt, asUint.
    num _parseValue(Map<String, dynamic> m) {
      if (m.containsKey('asDouble')) return m['asDouble'] as num;
      if (m.containsKey('asInt')) return int.parse(m['asInt'].toString());
      if (m.containsKey('asUint')) return int.parse(m['asUint'].toString());
      return 0;
    }

    return NumberDataPoint(
      startTimeUnixNano: int.parse(j['startTimeUnixNano'].toString()),
      timeUnixNano: int.parse(j['timeUnixNano'].toString()),
      value: _parseValue(j),
      attributes: (j['attributes'] as List<dynamic>? ?? [])
          .cast<Map<String, dynamic>>()
          .map(Attribute.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'startTimeUnixNano': startTimeUnixNano,
    'timeUnixNano': timeUnixNano,
    'asDouble': value is int ? (value as int).toDouble() : value,
    if (attributes.isNotEmpty)
      'attributes': attributes.map((a) => a.toJson()).toList(),
  };
}

/// OTLP Sum (monotonic or not, cumulative/delta).
class Sum {
  Sum({
    required this.dataPoints,
    this.aggregationTemporality = AggregationTemporality.unspecified,
    this.isMonotonic = false,
  });

  final List<NumberDataPoint> dataPoints;
  final AggregationTemporality aggregationTemporality;
  final bool isMonotonic;

  factory Sum.fromJson(Map<String, dynamic> j) => Sum(
    dataPoints: (j['dataPoints'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(NumberDataPoint.fromJson)
        .toList(),
    aggregationTemporality: _aggFromJson(j['aggregationTemporality']),
    isMonotonic: j['isMonotonic'] ?? false,
  );

  Map<String, dynamic> toJson() => {
    'dataPoints': dataPoints.map((p) => p.toJson()).toList(),
    'aggregationTemporality': _aggToJson(aggregationTemporality),
    'isMonotonic': isMonotonic,
  };
}

/// (Optional) Gauge – same payload shape as Sum *without* monotonic flag.
class Gauge {
  Gauge({required this.dataPoints});

  final List<NumberDataPoint> dataPoints;

  factory Gauge.fromJson(Map<String, dynamic> j) => Gauge(
    dataPoints: (j['dataPoints'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(NumberDataPoint.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'dataPoints': dataPoints.map((p) => p.toJson()).toList(),
  };
}

class HistogramDataPoint {
  HistogramDataPoint({
    required this.startTimeUnixNano,
    required this.timeUnixNano,
    required this.count,
    this.sum,
    this.min,
    this.max,
    this.bucketCounts = const [],
    this.explicitBounds = const [],
    this.attributes = const [],
  });

  final int startTimeUnixNano;
  final int timeUnixNano;
  final int count;
  final num? sum;
  final num? min;
  final num? max;
  final List<int> bucketCounts;
  final List<num> explicitBounds;
  final List<Attribute> attributes;

  factory HistogramDataPoint.fromJson(Map<String, dynamic> j) =>
      HistogramDataPoint(
        startTimeUnixNano: _parseMetricInt(j['startTimeUnixNano']) ?? 0,
        timeUnixNano: _parseMetricInt(j['timeUnixNano']) ?? 0,
        count: _parseMetricInt(j['count']) ?? 0,
        sum: _parseMetricNum(j['sum']),
        min: _parseMetricNum(j['min']),
        max: _parseMetricNum(j['max']),
        bucketCounts: (j['bucketCounts'] as List<dynamic>? ?? [])
            .map((value) => _parseMetricInt(value) ?? 0)
            .toList(),
        explicitBounds: (j['explicitBounds'] as List<dynamic>? ?? [])
            .map((value) => _parseMetricNum(value) ?? 0)
            .toList(),
        attributes: (j['attributes'] as List<dynamic>? ?? [])
            .cast<Map<String, dynamic>>()
            .map(Attribute.fromJson)
            .toList(),
      );

  Map<String, dynamic> toJson() => {
    'startTimeUnixNano': startTimeUnixNano,
    'timeUnixNano': timeUnixNano,
    'count': count,
    if (sum != null) 'sum': sum,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (bucketCounts.isNotEmpty) 'bucketCounts': bucketCounts,
    if (explicitBounds.isNotEmpty) 'explicitBounds': explicitBounds,
    if (attributes.isNotEmpty)
      'attributes': attributes.map((a) => a.toJson()).toList(),
  };
}

class Histogram {
  Histogram({
    required this.dataPoints,
    this.aggregationTemporality = AggregationTemporality.unspecified,
  });

  final List<HistogramDataPoint> dataPoints;
  final AggregationTemporality aggregationTemporality;

  factory Histogram.fromJson(Map<String, dynamic> j) => Histogram(
    dataPoints: (j['dataPoints'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(HistogramDataPoint.fromJson)
        .toList(),
    aggregationTemporality: _aggFromJson(j['aggregationTemporality']),
  );

  Map<String, dynamic> toJson() => {
    'dataPoints': dataPoints.map((p) => p.toJson()).toList(),
    'aggregationTemporality': _aggToJson(aggregationTemporality),
  };
}

/// Generic Metric wrapper – only one of [sum], [gauge] etc. is populated.
class Metric {
  Metric({
    required this.name,
    this.unit,
    this.description,
    this.sum,
    this.gauge,
    this.histogram,
    // extend later: exponentialHistogram, summary …
  });

  final String name;
  final String? unit;
  final String? description;
  final Sum? sum;
  final Gauge? gauge;
  final Histogram? histogram;

  // Returns the most-recent datapoint (max timeUnixNano).
  num? latestValueOf() {
    final points = (sum?.dataPoints ?? gauge?.dataPoints);
    if (points == null || points.isEmpty) return null;
    points.sort((a, b) => b.timeUnixNano.compareTo(a.timeUnixNano));
    return points.first.value;
  }

  num sumOfPoints() {
    final points = (sum?.dataPoints ?? gauge?.dataPoints);
    if (points == null || points.isEmpty) return 0;
    num c = 0;

    for (final p in points) {
      c += p.value;
    }
    return c;
  }

  factory Metric.fromJson(Map<String, dynamic> j) => Metric(
    name: j['name'] ?? '',
    unit: j['unit'],
    description: j['description'],
    sum: j['sum'] != null ? Sum.fromJson(j['sum']) : null,
    gauge: j['gauge'] != null ? Gauge.fromJson(j['gauge']) : null,
    histogram: j['histogram'] != null
        ? Histogram.fromJson(j['histogram'])
        : null,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (unit != null) 'unit': unit,
    if (description != null) 'description': description,
    if (sum != null) 'sum': sum!.toJson(),
    if (gauge != null) 'gauge': gauge!.toJson(),
    if (histogram != null) 'histogram': histogram!.toJson(),
  };
}

num? _parseMetricNum(dynamic value) {
  if (value is num) {
    return value;
  }
  if (value is String) {
    return num.tryParse(value);
  }
  return null;
}

int? _parseMetricInt(dynamic value) {
  final parsed = _parseMetricNum(value);
  return parsed?.toInt();
}

/* ───────── Wrapper layers (ScopeMetrics, ResourceMetrics, Export) ───────── */

class ScopeMetrics {
  ScopeMetrics({required this.scope, required this.metrics});
  final Scope scope;
  final List<Metric> metrics;

  factory ScopeMetrics.fromJson(Map<String, dynamic> j) => ScopeMetrics(
    scope: Scope.fromJson(j['scope'] ?? const {}),
    metrics: (j['metrics'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(Metric.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'scope': scope.toJson(),
    'metrics': metrics.map((m) => m.toJson()).toList(),
  };
}

class ResourceMetrics {
  ResourceMetrics({required this.resource, required this.scopeMetrics});
  final Resource resource;
  final List<ScopeMetrics> scopeMetrics;

  factory ResourceMetrics.fromJson(Map<String, dynamic> j) => ResourceMetrics(
    resource: Resource.fromJson(j['resource'] ?? const {}),
    scopeMetrics: (j['scopeMetrics'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ScopeMetrics.fromJson)
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resource': resource.toJson(),
    'scopeMetrics': scopeMetrics.map((s) => s.toJson()).toList(),
  };
}

class OtlpMetricExport {
  OtlpMetricExport({required this.resourceMetrics});
  final List<ResourceMetrics> resourceMetrics;

  /// Convenience factory – supply either raw JSON string or already-decoded map.
  factory OtlpMetricExport.fromJsonString(String jsonStr) =>
      OtlpMetricExport.fromJson(json.decode(jsonStr) as Map<String, dynamic>);

  factory OtlpMetricExport.fromJson(Map<String, dynamic> j) => OtlpMetricExport(
    resourceMetrics:
        (j['resourceMetrics'] as List<dynamic>? ??
                // Some collectors emit *just* one ResourceMetric object.
                (j.containsKey('resource') ? [j] : []))
            .cast<Map<String, dynamic>>()
            .map(ResourceMetrics.fromJson)
            .toList(),
  );

  Map<String, dynamic> toJson() => {
    'resourceMetrics': resourceMetrics.map((r) => r.toJson()).toList(),
  };

  /// Flatten everything into a single list of metrics.
  List<Metric> allMetrics() => [
    for (final rm in resourceMetrics)
      for (final sm in rm.scopeMetrics) ...sm.metrics,
  ];
}
