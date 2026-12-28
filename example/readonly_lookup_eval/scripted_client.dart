import 'dart:convert';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart';

/// Deterministic model that never reads task labels or expected answers.
class ScriptedLookupClient extends LLMClient {
  ScriptedLookupClient({
    this.hangAfterLookup = false,
    this.citeWrongExistingId = false,
    this.citeMissingId = false,
    this.repeatParallelBatch = false,
  });

  final bool hangAfterLookup;
  final bool citeWrongExistingId;
  final bool citeMissingId;
  final bool repeatParallelBatch;
  int generateCalls = 0;

  @override
  Future<ModelMessage> generate(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    generateCalls++;
    if (cancelToken?.isCancelled ?? false) {
      throw cancelToken!.cancelError ??
          DioException(
            requestOptions: RequestOptions(path: 'scripted'),
            type: DioExceptionType.cancel,
          );
    }

    final toolResults = messages.whereType<FunctionExecutionResultMessage>();
    if (toolResults.isEmpty) {
      final query = _queryFrom(messages);
      if (repeatParallelBatch) {
        return _toolCalls([
          FunctionCall(
            id: 'lookup_a',
            name: 'lookup_notes',
            arguments: jsonEncode({'query': query}),
          ),
          FunctionCall(
            id: 'lookup_b',
            name: 'lookup_notes',
            arguments: jsonEncode({'query': query}),
          ),
        ]);
      }
      return _toolCalls([
        FunctionCall(
          id: 'lookup_1',
          name: 'lookup_notes',
          arguments: jsonEncode({'query': query}),
        ),
      ]);
    }

    if (hangAfterLookup) {
      await Future<void>.delayed(const Duration(seconds: 30));
    }

    if (repeatParallelBatch && generateCalls == 2) {
      final query = _queryFrom(messages);
      return _toolCalls([
        FunctionCall(
          id: 'lookup_c',
          name: 'lookup_notes',
          arguments: jsonEncode({'query': query}),
        ),
        FunctionCall(
          id: 'lookup_d',
          name: 'lookup_notes',
          arguments: jsonEncode({'query': query}),
        ),
      ]);
    }

    final evidence = _parseEvidence(toolResults.last);
    if (citeMissingId) {
      return _text(
        jsonEncode({
          'answer': 'January 19',
          'support_ids': ['does-not-exist'],
          'insufficient_evidence': false,
        }),
      );
    }
    if (citeWrongExistingId) {
      return _text(
        jsonEncode({
          'answer': 'January 19',
          'support_ids': ['n3'],
          'insufficient_evidence': false,
        }),
      );
    }
    if (evidence.isEmpty) {
      return _text(
        jsonEncode({
          'answer': null,
          'support_ids': <String>[],
          'insufficient_evidence': true,
        }),
      );
    }
    final preferred = evidence.firstWhere(
      (hit) =>
          (hit['text'] as String? ?? '').toLowerCase().contains('moved') ||
          (hit['text'] as String? ?? '').toLowerCase().contains('replaces'),
      orElse: () => evidence.first,
    );
    return _text(
      jsonEncode({
        'answer': preferred['text'],
        'support_ids': evidence.map((hit) => hit['id']).toList(),
        'insufficient_evidence': false,
      }),
    );
  }

  @override
  Future<Stream<StreamingMessage>> stream(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    final message = await generate(
      messages,
      tools: tools,
      toolChoice: toolChoice,
      modelConfig: modelConfig,
      jsonOutput: jsonOutput,
      cancelToken: cancelToken,
    );
    return Stream<StreamingMessage>.fromIterable([
      StreamingMessage(modelMessage: message),
    ]);
  }

  String _queryFrom(List<LLMMessage> messages) {
    for (final message in messages.reversed) {
      if (message is UserMessage) {
        final text = message.contents.whereType<TextPart>().map((p) => p.text);
        return text.join(' ').trim();
      }
    }
    return '';
  }

  List<Map<String, dynamic>> _parseEvidence(
    FunctionExecutionResultMessage message,
  ) {
    final hits = <Map<String, dynamic>>[];
    for (final result in message.results) {
      final raw = result.content.whereType<TextPart>().map((p) => p.text).join();
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['hits'] is List) {
          for (final hit in decoded['hits'] as List) {
            if (hit is Map<String, dynamic>) hits.add(hit);
            if (hit is Map) hits.add(Map<String, dynamic>.from(hit));
          }
        }
      } catch (_) {
        // Malformed tool output is treated as no evidence.
      }
    }
    return hits;
  }

  ModelMessage _toolCalls(List<FunctionCall> calls) {
    return ModelMessage(
      functionCalls: calls,
      model: 'scripted-lookup',
      stopReason: 'tool_calls',
      usage: ModelUsage(
        promptTokens: 8,
        completionTokens: 4,
        totalTokens: 12,
        model: 'scripted-lookup',
      ),
    );
  }

  ModelMessage _text(String text) {
    return ModelMessage(
      textOutput: text,
      model: 'scripted-lookup',
      stopReason: 'stop',
      usage: ModelUsage(
        promptTokens: 8,
        completionTokens: 8,
        totalTokens: 16,
        model: 'scripted-lookup',
      ),
    );
  }
}
