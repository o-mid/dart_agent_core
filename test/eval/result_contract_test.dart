import 'package:test/test.dart';

const requiredKeys = [
  'run_id',
  'repo_sha',
  'mode',
  'provider_or_script',
  'prompt_digest',
  'device',
  'corpus_size',
  'case_id',
  'trial_index',
  'status',
  'ranked_evidence_ids',
  'claimed_support_ids',
  'action_audit',
  'latency_ms',
  'usage',
  'measured_cost',
];

void main() {
  test('recall result contract keeps explicit missing values', () {
    final row = {
      'run_id': 'local',
      'repo_sha': 'sha',
      'mode': 'scripted',
      'provider_or_script': 'scripted-lookup',
      'prompt_digest': null,
      'device': 'local-host',
      'corpus_size': 3,
      'case_id': 'core-lookup-current-atlas',
      'trial_index': 0,
      'status': 'passed',
      'ranked_evidence_ids': ['n2'],
      'claimed_support_ids': ['n2'],
      'action_audit': {'writes': 0},
      'latency_ms': null,
      'usage': null,
      'measured_cost': null,
    };
    expect(row.keys.toSet().containsAll(requiredKeys), isTrue);
    expect(row['measured_cost'], isNull);
    expect(row['latency_ms'], isNull);
  });
}
