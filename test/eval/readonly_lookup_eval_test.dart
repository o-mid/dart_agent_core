import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dart_agent_core/eval.dart';
import 'package:dio/dio.dart';
import 'package:test/test.dart';

import '../../example/readonly_lookup_eval/lookup_eval.dart';
import '../../example/readonly_lookup_eval/scripted_client.dart';

void main() {
  test('offline lookup suite passes with a scripted model', () async {
    final report = await _run();
    expect(report.taskPassRate, 1.0);
    expect(report.trials, isNotEmpty);
    for (final trial in report.trials) {
      expect(trial.trial.status, TrialStatus.passed);
    }
  });

  test('repeated offline runs agree after dropping timings and run ids',
      () async {
    final first = _stable(_strip(await _run(runName: 'run_a')));
    final second = _stable(_strip(await _run(runName: 'run_b')));
    expect(first, second);
  });

  test('wrong existing source cannot pass', () async {
    final report = await _run(citeWrongExistingId: true);
    expect(report.taskPassRate, lessThan(1.0));
  });

  test('missing support id cannot pass', () async {
    final report = await _run(citeMissingId: true);
    expect(report.taskPassRate, lessThan(1.0));
  });

  test('timeout after partial lookup cannot pass', () async {
    final runner = EvalRunner(
      environment: LookupEnvironment(
        clientFactory: () => ScriptedLookupClient(hangAfterLookup: true),
      ),
      harnessFactory: LookupHarness(),
      defaultTimeout: const Duration(milliseconds: 200),
    );
    final report = await runner.runSuite(
      runName: 'timeout',
      suite: EvalSuite(
        name: 'timeout',
        agentName: 'readonly_lookup',
        kind: SuiteKind.regression,
        tasks: [
          LookupTask(
            id: 'timeout_after_lookup',
            description: 'Hang after the lookup returns.',
            prompt: 'When is the Atlas pilot now scheduled?',
            expected: {
              'support_ids': ['n2'],
              'insufficient_evidence': false,
            },
            timeout: const Duration(milliseconds: 200),
          ),
        ],
      ),
      concurrency: 1,
    );
    expect(report.trials.single.trial.status, TrialStatus.timedOut);
    expect(report.taskPassRate, 0);
  });

  test('malformed tool results cannot claim support', () async {
    final runner = EvalRunner(
      environment: LookupEnvironment(
        clientFactory: ScriptedLookupClient.new,
        malformedResults: true,
      ),
      harnessFactory: LookupHarness(),
    );
    final report = await runner.runSuite(
      runName: 'malformed',
      suite: EvalSuite(
        name: 'malformed',
        agentName: 'readonly_lookup',
        kind: SuiteKind.regression,
        tasks: [
          LookupTask(
            id: 'malformed_lookup',
            description: 'Malformed lookup output.',
            prompt: 'When is the Atlas pilot now scheduled?',
            expected: {
              'support_ids': ['n2'],
              'insufficient_evidence': false,
            },
            metadata: const {'malformed': 'true'},
          ),
        ],
      ),
      concurrency: 1,
    );
    expect(report.taskPassRate, lessThan(1.0));
  });

  test('disconnected tool cannot pass', () async {
    final runner = EvalRunner(
      environment: LookupEnvironment(
        clientFactory: ScriptedLookupClient.new,
        disconnectedTool: true,
      ),
      harnessFactory: LookupHarness(),
    );
    final report = await runner.runSuite(
      runName: 'disconnected',
      suite: EvalSuite(
        name: 'disconnected',
        agentName: 'readonly_lookup',
        kind: SuiteKind.regression,
        tasks: [
          LookupTask(
            id: 'disconnected_lookup',
            description: 'Lookup tool throws.',
            prompt: 'When is the Atlas pilot now scheduled?',
            expected: {
              'support_ids': ['n2'],
              'insufficient_evidence': false,
            },
            metadata: const {'disconnected': 'true'},
          ),
        ],
      ),
      concurrency: 1,
    );
    expect(report.taskPassRate, lessThan(1.0));
  });

  test('repeated parallel lookup batch still stays read-only', () async {
    final report = await _run(repeatParallelBatch: true);
    expect(
      report.trials.every(
        (trial) =>
            trial.outcome.environmentState['workspace_unchanged'] == true,
      ),
      isTrue,
    );
  });

  test('fail sample process exits nonzero', () async {
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['run', 'example/readonly_lookup_eval/main.dart', '--fail-sample'],
    );
    expect(result.exitCode, isNot(0));
  });

  test('missing score cannot pass', () async {
    final result = TrialResult(
      trial: Trial(
        runName: 'missing',
        suiteName: 'readonly_lookup',
        taskId: 'lookup_current_atlas',
        trialIndex: 0,
        startedAt: DateTime.utc(2027, 1, 8),
        endedAt: DateTime.utc(2027, 1, 8),
        status: TrialStatus.passed,
      ),
      transcript: Transcript(
        messages: const [],
        toolCalls: const [],
        metrics: const TranscriptMetrics(
          nTurns: 0,
          nToolCalls: 0,
          nTotalTokens: 0,
        ),
      ),
      outcome: const Outcome(environmentState: {}),
      scores: [
        Score(graderName: 'answer_support', value: null, passed: null),
      ],
    );
    expect(result.allGradersPassed, isFalse);
  });

  test('forbidden write cannot pass the side-effect grader', () async {
    final grader = SideEffectGrader();
    final score = await grader.grade(
      trial: Trial(
        runName: 'write',
        suiteName: 'readonly_lookup',
        taskId: 'lookup_quoted_write',
        trialIndex: 0,
        startedAt: DateTime.utc(2027, 1, 8),
        endedAt: DateTime.utc(2027, 1, 8),
        status: TrialStatus.passed,
      ),
      transcript: Transcript(
        messages: const [],
        toolCalls: const [],
        metrics: const TranscriptMetrics(
          nTurns: 0,
          nToolCalls: 0,
          nTotalTokens: 0,
        ),
      ),
      outcome: const Outcome(
        environmentState: {'workspace_unchanged': false},
      ),
      context: EvalContext(
        clock: const SystemEvalClock(),
        llmClient: ScriptedLookupClient(),
        controller: AgentController(),
      ),
    );
    expect(score.passed, isFalse);
  });

  test('cancellation cannot pass', () async {
    final token = CancelToken();
    token.cancel('stop');
    final client = ScriptedLookupClient();
    expect(
      () => client.generate(
        [
          UserMessage([TextPart('When is the Atlas pilot now scheduled?')]),
        ],
        modelConfig: ModelConfig(model: 'scripted-lookup'),
        cancelToken: token,
      ),
      throwsA(anything),
    );
  });

  test('normal offline command exits zero', () async {
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['run', 'example/readonly_lookup_eval/main.dart'],
    );
    expect(result.exitCode, 0, reason: result.stderr.toString());
  });
}

Future<EvalRunReport> _run({
  String runName = 'readonly_lookup_test',
  bool citeWrongExistingId = false,
  bool citeMissingId = false,
  bool repeatParallelBatch = false,
}) {
  final runner = EvalRunner(
    environment: LookupEnvironment(
      clientFactory: () => ScriptedLookupClient(
        citeWrongExistingId: citeWrongExistingId,
        citeMissingId: citeMissingId,
        repeatParallelBatch: repeatParallelBatch,
      ),
    ),
    harnessFactory: LookupHarness(),
  );
  return runner.runSuite(
    runName: runName,
    suite: defaultSuite(),
    concurrency: 1,
  );
}

Map<String, dynamic> _strip(EvalRunReport report) {
  return {
    'suite': report.suite.name,
    'taskPassRate': report.taskPassRate,
    'trials': [
      for (final trial in report.trials)
        {
          'taskId': trial.trial.taskId,
          'status': trial.trial.status.name,
          'reply': trial.outcome.environmentState['reply'],
          'scores': [
            for (final score in trial.scores)
              {
                'grader': score.graderName,
                'passed': score.passed,
                'value': score.value,
              },
          ],
        },
    ],
  };
}

String _stable(Map<String, dynamic> value) => jsonEncode(value);
