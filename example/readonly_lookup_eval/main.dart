import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dart_agent_core/eval.dart';

import 'lookup_eval.dart';
import 'scripted_client.dart';

/// Credential-free read-only lookup eval.
///
/// ```bash
/// dart run example/readonly_lookup_eval/main.dart
/// dart run example/readonly_lookup_eval/main.dart --fail-sample
/// ```
///
/// Optional live mode stays off unless `--live` is passed and both
/// OPENAI_BASE_URL and OPENAI_API_KEY are set. Offline success only shows
/// harness behavior.
Future<void> main(List<String> args) async {
  final failSample = args.contains('--fail-sample');
  final live = args.contains('--live');
  if (live) {
    final baseUrl = Platform.environment['OPENAI_BASE_URL'];
    final apiKey = Platform.environment['OPENAI_API_KEY'];
    if (baseUrl == null ||
        baseUrl.isEmpty ||
        apiKey == null ||
        apiKey.isEmpty) {
      stderr.writeln('Live mode needs OPENAI_BASE_URL and OPENAI_API_KEY.');
      exit(2);
    }
  }

  final runner = EvalRunner(
    environment: LookupEnvironment(
      clientFactory: () {
        if (live) {
          return OpenAIClient(
            apiKey: Platform.environment['OPENAI_API_KEY']!,
            baseUrl: Platform.environment['OPENAI_BASE_URL']!,
          );
        }
        return ScriptedLookupClient(
          citeWrongExistingId: failSample,
        );
      },
    ),
    harnessFactory: LookupHarness(),
  );

  final report = await runner.runSuite(
    runName: failSample ? 'readonly_lookup_fail' : 'readonly_lookup',
    suite: defaultSuite(),
    concurrency: 1,
  );
  stdout.writeln(report.toMarkdownSummary());
  exit(report.taskPassRate >= 1.0 ? 0 : 1);
}
