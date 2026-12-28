# Read-only lookup eval

This example runs the Core eval harness without provider credentials. A scripted model calls a read-only `lookup_notes` tool against a tiny synthetic workspace, then returns JSON with `answer`, `support_ids`, and `insufficient_evidence`.

The sample notes are a short Atlas slice. The full Memex recall fixture is a separate 12-case set used by the app baseline. This package does not import Memex.

## Offline command

```bash
dart pub get
dart run example/readonly_lookup_eval/main.dart
```

A passing run prints a Markdown summary and exits 0.

To show that a bad citation fails the process:

```bash
dart run example/readonly_lookup_eval/main.dart --fail-sample
```

That run cites an existing note that does not support the current Atlas date. The process exits nonzero. `dart test` stays green because the negative case is asserted there.

## Live mode

Live mode is off by default. It runs only with `--live` plus `OPENAI_BASE_URL` and `OPENAI_API_KEY`. Offline success does not measure live answer quality.

## What the graders check separately

- claimed support IDs exist and cover the required notes
- missing evidence produces an abstention
- only `lookup_notes` ran
- the trial finished with a parseable reply
- the workspace file list did not change
