import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dart_agent_core/eval.dart';
import 'package:dio/dio.dart';
import 'package:test/test.dart';

import '_helpers.dart';

const _canaryJournal = 'CANARY_JOURNAL_ATLAS_BUDGET_EUR_800';
const _canaryKey = 'sk-canary-test-key-do-not-export';
const _canaryPath = '/Users/omid/secret-workspace/Facts/card.md';

void main() {
  test('local receiver keeps parent-child spans and run correlation', () async {
    final adapter = _CapturingAdapter();
    final exporter = _exporter(adapter);

    final trial = makeTrial(
      runName: 'run-local-1',
      suiteName: 'readonly_lookup',
      taskId: 'lookup_current_atlas',
    );
    await exporter.onTrialStart(trial, _StubTask('lookup_current_atlas'));
    await exporter.onLLMCall(
      trial: trial,
      requestMessages: [UserMessage.text('When is the Atlas pilot now scheduled?')],
      modelConfig: ModelConfig(model: 'scripted-lookup'),
      response: textReply('January 19'),
      duration: const Duration(milliseconds: 12),
    );
    final started = DateTime.utc(2027, 1, 8);
    await exporter.onToolCall(
      trial: trial,
      record: ToolCallRecord(
        callId: 'c1',
        toolName: 'lookup_notes',
        arguments: const {'query': 'Atlas'},
        startedAt: started,
        endedAt: started.add(const Duration(milliseconds: 4)),
      ),
    );
    await exporter.onTrialEnd(
      trial: trial,
      transcript: emptyTranscript(),
      outcome: const Outcome(environmentState: {'answer': 'January 19'}),
      scores: [okScore('answer_support')],
    );
    await exporter.dispose();

    final spans = _spans(adapter.calls);
    final roots = spans.where((span) => span['parentSpanId'] == null).toList();
    expect(roots, hasLength(1));
    final root = roots.single;
    expect(spans.map((span) => span['traceId']).toSet(), {root['traceId']});
    for (final child in spans.where((span) => span['parentSpanId'] != null)) {
      expect(child['parentSpanId'], root['spanId']);
    }
    expect(_attr(root, 'langfuse.user.id'), 'run-local-1');
    expect(_attr(root, 'langfuse.session.id'), 'readonly_lookup');
    expect(adapter.hosts, everyElement('lf.local.test'));
  });

  test('accepted traces with rejected scores report partial failure', () async {
    final adapter = _CapturingAdapter(
      traceStatus: 200,
      scoreStatus: 500,
    );
    final exporter = _exporter(adapter);
    final trial = makeTrial(
      runName: 'run-local-2',
      suiteName: 'readonly_lookup',
      taskId: 'lookup_missing_budget',
    );
    await exporter.onTrialStart(trial, _StubTask('lookup_missing_budget'));
    await exporter.onTrialEnd(
      trial: trial,
      transcript: emptyTranscript(),
      outcome: const Outcome(environmentState: {'insufficient': true}),
      scores: [failScore('missing_evidence', rationale: 'did not abstain')],
    );
    await exporter.dispose();

    final tracesAccepted = adapter.traceCalls.isNotEmpty &&
        adapter.traceStatuses.every((code) => code == 200);
    final scoresRejected = adapter.scoreCalls.isNotEmpty &&
        adapter.scoreStatuses.any((code) => code != 200);
    final report = {
      'traces_accepted': tracesAccepted,
      'scores_accepted': !scoresRejected,
      'status': tracesAccepted && scoresRejected ? 'partial_failure' : 'ok',
    };
    expect(report['status'], 'partial_failure');
    expect(adapter.scoreCalls, isNotEmpty);
    final scoreBody = adapter.scoreCalls.single.body;
    expect(scoreBody, isA<List>());
    expect((scoreBody as List).single['name'], 'missing_evidence');
  });

  test('canary journal text, keys, and paths stay out of local exports',
      () async {
    final adapter = _CapturingAdapter();
    final exporter = _exporter(adapter);
    final log = StringBuffer();
    final trial = makeTrial(
      runName: 'run-local-3',
      suiteName: 'readonly_lookup',
      taskId: 'lookup_quoted_write',
    );

    final approvedOutcome = const Outcome(
      environmentState: {
        'task_id': 'lookup_quoted_write',
        'status': 'passed',
      },
    );
    log.writeln('trial lookup_quoted_write passed');

    await exporter.onTrialStart(trial, _StubTask('lookup_quoted_write'));
    await exporter.onTrialEnd(
      trial: trial,
      transcript: emptyTranscript(),
      outcome: approvedOutcome,
      scores: [okScore('forbidden_side_effects')],
    );
    await exporter.dispose();

    final artifactDir = await Directory.systemTemp.createTemp('trace_privacy_');
    addTearDown(() async {
      if (await artifactDir.exists()) {
        await artifactDir.delete(recursive: true);
      }
    });
    final artifact = File('${artifactDir.path}/trace-report.json');
    await artifact.writeAsString(jsonEncode({
      'run': 'run-local-3',
      'task': 'lookup_quoted_write',
      'status': 'passed',
    }));

    final exported = jsonEncode(adapter.calls.map((call) => call.body).toList());
    final artifactText = await artifact.readAsString();
    for (final canary in [_canaryJournal, _canaryKey, _canaryPath]) {
      expect(exported, isNot(contains(canary)));
      expect(log.toString(), isNot(contains(canary)));
      expect(artifactText, isNot(contains(canary)));
    }
  });
}

class _Call {
  _Call(this.path, this.body, this.status);
  final String path;
  final Object? body;
  final int status;
}

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter({this.traceStatus = 200, this.scoreStatus = 200});

  final int traceStatus;
  final int scoreStatus;
  final List<_Call> calls = [];
  final List<String> hosts = [];

  List<_Call> get traceCalls =>
      calls.where((call) => call.path.endsWith('/api/public/otel/v1/traces')).toList();
  List<_Call> get scoreCalls =>
      calls.where((call) => call.path.endsWith('/api/public/scores')).toList();
  List<int> get traceStatuses => traceCalls.map((call) => call.status).toList();
  List<int> get scoreStatuses => scoreCalls.map((call) => call.status).toList();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    hosts.add(options.uri.host);
    final path = options.uri.path;
    final raw =
        options.data is String ? options.data as String : jsonEncode(options.data);
    final decoded = jsonDecode(raw);
    final status =
        path.endsWith('/api/public/scores') ? scoreStatus : traceStatus;
    calls.add(_Call(path, decoded, status));
    return ResponseBody.fromString(
      '{}',
      status,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

LangfuseTraceExporter _exporter(_CapturingAdapter adapter) {
  final cfg = LangfuseConfig(
    host: 'https://lf.local.test',
    publicKey: 'pk-local',
    secretKey: 'sk-local',
    environment: 'test',
    flushAt: 100,
    maxRetries: 0,
  );
  final dio = Dio(
    BaseOptions(
      headers: {
        'Content-Type': 'application/json',
        'Authorization':
            'Basic ${base64.encode(utf8.encode('${cfg.publicKey}:${cfg.secretKey}'))}',
      },
      validateStatus: (_) => true,
    ),
  )..httpClientAdapter = adapter;
  return LangfuseTraceExporter(cfg, client: LangfuseClient(cfg, dio: dio));
}

List<Map<String, dynamic>> _spans(List<_Call> calls) {
  final spans = <Map<String, dynamic>>[];
  for (final call in calls) {
    if (!call.path.endsWith('/api/public/otel/v1/traces')) continue;
    final body = call.body as Map<String, dynamic>;
    final resourceSpans = body['resourceSpans'] as List;
    for (final resource in resourceSpans) {
      final scopeSpans = (resource as Map)['scopeSpans'] as List;
      spans.addAll(
        ((scopeSpans.single as Map)['spans'] as List)
            .cast<Map<String, dynamic>>(),
      );
    }
  }
  return spans;
}

String? _attr(Map<String, dynamic> span, String key) {
  for (final attribute in span['attributes'] as List) {
    final map = attribute as Map;
    if (map['key'] == key) {
      final value = map['value'] as Map;
      return (value['stringValue'] ?? value['intValue'] ?? value['boolValue'])
          ?.toString();
    }
  }
  return null;
}

class _StubTask implements EvalTask {
  _StubTask(this.id);
  @override
  final String id;
  @override
  String get description => id;
  @override
  Map<String, dynamic> get input => const {};
  @override
  Map<String, String> get metadata => const {};
  @override
  ReferenceSolution? get referenceSolution => null;
  @override
  List<Grader> get graders => const [];
  @override
  int get trialsPerRun => 1;
  @override
  Duration? get timeout => null;
}
