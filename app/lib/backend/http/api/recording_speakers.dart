import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/http/api_fallback.dart';
import 'package:omi/backend/schema/recording_speakers.dart';
import 'package:omi/env/env.dart';

class StaleSpeakerException implements Exception {
  const StaleSpeakerException();
}

class RecordingSpeakerLimitException implements Exception {
  const RecordingSpeakerLimitException();
}

class PartialSpeakerAssignmentException implements Exception {
  const PartialSpeakerAssignmentException(this.succeeded, this.failed, this.appliedCount, {this.stale = false});
  final Set<String> succeeded;
  final Set<String> failed;
  final int appliedCount;
  final bool stale;
}

/// Why the last speaker-label save failed, or null after a save that landed. The pages read it to say
/// "check your connection" only when the phone really couldn't reach the server.
ApiProblemKind? lastSpeakerSaveProblem;

/// True when the last failed speaker-label save never reached the server (or got no answer).
bool get lastSpeakerSaveWasConnection =>
    lastSpeakerSaveProblem == ApiProblemKind.transport || lastSpeakerSaveProblem == ApiProblemKind.authTransient;

/// Pauses between tries of a label save that hit a dropped connection or a busy server. A label is
/// "set this line to this person", so sending it again is safe.
@visibleForTesting
List<Duration> speakerSaveRetryDelays = const [Duration(seconds: 1), Duration(seconds: 3)];

bool _transient(ApiProblem problem) =>
    problem.kind == ApiProblemKind.transport ||
    problem.kind == ApiProblemKind.authTransient ||
    problem.kind == ApiProblemKind.rateLimited ||
    problem.kind == ApiProblemKind.server;

Future<ApiResult<T>> _withRetry<T>(Future<ApiResult<T>> Function() attempt) async {
  var result = await attempt();
  for (final delay in speakerSaveRetryDelays) {
    if (result is! ApiFailure<T> || !_transient(result.problem)) break;
    await Future<void>.delayed(result.problem.retryAfter ?? delay);
    result = await attempt();
  }
  return result;
}

Future<ApiResult<int>> assignRecordingSpeakers(String conversationId, List<Map<String, dynamic>> selections,
    {required String personId, required bool wholeRecording, String? episodeId, ApiSend? send}) async {
  lastSpeakerSaveProblem = null;
  try {
    final result = await _assignRecordingSpeakers(conversationId, selections,
        personId: personId, wholeRecording: wholeRecording, episodeId: episodeId, send: send);
    if (result is ApiFailure<int>) lastSpeakerSaveProblem = result.problem.kind;
    return result;
  } catch (_) {
    lastSpeakerSaveProblem = ApiProblemKind.rejected;
    rethrow;
  }
}

typedef RecordingAssignmentCall = Future<ApiResult<int>> Function(
    String conversationId, List<Map<String, dynamic>> selections,
    {required String personId, required bool wholeRecording, String? episodeId});

Future<ApiResult<RecordingTranscript>> getRecordingTranscript(String conversationId) => executeApi(
      request: ApiRequest(
        url: '${Env.apiBaseUrl}v1/conversations/${Uri.encodeComponent(conversationId)}/recording-speakers',
        method: 'GET',
      ),
      decode: RecordingTranscript.fromResponse,
    );

Future<ApiResult<int>> _assignRecordingSpeakers(String conversationId, List<Map<String, dynamic>> selections,
    {required String personId, required bool wholeRecording, String? episodeId, ApiSend? send}) async {
  final url = episodeId == null
      ? '${Env.apiBaseUrl}v1/conversations/${Uri.encodeComponent(conversationId)}/recording-speakers'
      : '${Env.apiBaseUrl}v1/episodes/${Uri.encodeComponent(episodeId)}/assign-speaker';
  final result = await _withRetry(() => executeApi<Map<String, dynamic>>(
    request: ApiRequest(
      url: url,
      method: 'PATCH',
      body: jsonEncode({
        'selections': selections,
        'whole_recording': wholeRecording,
        'is_user': personId == 'user',
        'person_id': personId == 'user' || personId.isEmpty ? null : personId,
      }),
    ),
    send: send,
    decode: decodeRecordingAssignment,
  ));
  if (result is ApiFailure<Map<String, dynamic>>) {
    if (result.problem.statusCode == 404 || result.problem.detail == 'recording_speaker_rename_disabled') {
      return _assignLegacy(conversationId, selections, personId, send);
    }
    return ApiFailure(result.problem);
  }
  final body = (result as ApiSuccess<Map<String, dynamic>>).data;
  if (body['enabled'] == false) return _assignLegacy(conversationId, selections, personId, send);
  final outcomes = (body['conversations'] as List).cast<Map<String, dynamic>>();
  final failures = outcomes.where((row) => row['error'] != null).toList();
  final count = body['applied_count'] as int;
  if (failures.isNotEmpty) {
    if (failures.length == outcomes.length) {
      if (failures.every((row) => row['error'] == 'stale_speaker')) throw const StaleSpeakerException();
      return const ApiFailure(ApiProblem(ApiProblemKind.rejected, detail: 'speaker_save_failed'));
    }
    throw PartialSpeakerAssignmentException(
      outcomes.where((row) => row['error'] == null).map((row) => row['conversation_id'] as String).toSet(),
      failures.map((row) => row['conversation_id'] as String).toSet(),
      count,
      stale: failures.any((row) => row['error'] == 'stale_speaker'),
    );
  }
  // A truncated success explicitly means the recording coverage is incomplete.
  return ApiSuccess(count, truncated: body['coverage'] != 'complete');
}

Future<ApiResult<int>> _assignLegacy(
    String conversationId, List<Map<String, dynamic>> selections, String personId, ApiSend? send) async {
  recordFallback(const ApiFallbackEvent(reason: ApiFallbackReason.error, outcome: ApiFallbackOutcome.degraded));
  final ids = selections
      .where((row) => row['conversation_id'] == conversationId)
      .expand((row) => (row['segment_ids'] as List).cast<String>())
      .toSet()
      .toList();
  if (ids.isEmpty) return const ApiFailure(ApiProblem(ApiProblemKind.rejected));
  final local = selections.where((row) => row['conversation_id'] == conversationId).toList();
  final speakerId = local.length == 1 ? local.single['speaker_id'] as int? : null;
  final assignType = personId == 'user' ? 'is_user' : 'person_id';
  final value = personId == 'user' ? 'true' : (personId.isEmpty ? null : personId);
  final url = speakerId == null
      ? '${Env.apiBaseUrl}v1/conversations/${Uri.encodeComponent(conversationId)}/segments/assign-bulk'
      : '${Env.apiBaseUrl}v1/conversations/${Uri.encodeComponent(conversationId)}/assign-speaker/$speakerId?${Uri(queryParameters: {
              'assign_type': assignType,
              'value': value ?? 'null'
            }).query}';
  // Explicit ids keep the selection bounded; the legacy speaker route also
  // preserves its numeric stale-speaker fence when a voice was selected.
  final result = await _withRetry(() => executeApi<int>(
    request: ApiRequest(
      url: url,
      method: 'PATCH',
      body: jsonEncode({
        'segment_ids': ids,
        'assign_type': personId == 'user' ? 'is_user' : 'person_id',
        'value': personId == 'user' ? 'true' : (personId.isEmpty ? null : personId)
      }),
    ),
    send: send,
    decode: (_) => ids.length,
  ));
  final other = selections
      .where((row) => row['conversation_id'] != conversationId)
      .map((row) => row['conversation_id'] as String)
      .toSet();
  if (result is ApiSuccess<int> && other.isNotEmpty) {
    throw PartialSpeakerAssignmentException({conversationId}, other, result.data);
  }
  return result is ApiSuccess<int> ? ApiSuccess(result.data, truncated: true) : result;
}
