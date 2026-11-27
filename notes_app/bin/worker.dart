import 'dart:convert';
import 'dart:io';

import 'package:google_cloud_firestore/google_cloud_firestore.dart' as fs;
import 'package:google_cloud_logging/google_cloud_logging.dart';
import 'package:google_cloud_pubsub/google_cloud_pubsub.dart' as ps;
import 'package:google_cloud_storage/google_cloud_storage.dart';

// TODO: reduce some of the duplication between server.dart and worker.dart.

const _projectId = 'goderbauer-cloud-xp-443538';
const _logger = StructuredLogger();
const _bucket = '$_projectId-notes';
const _subscriptionId = 'note-uploads-sub';

Future<void> main() async {
  final storage = Storage();
  final firestore = fs.Firestore(settings: fs.Settings(projectId: _projectId));

  final pubSub = ps.PubSub(projectId: _projectId);
  final subscription = pubSub.subscription(_subscriptionId);

  Future<void> shutdown(ProcessSignal signal) async {
    _logger.info('Received $signal, shutting down worker...');
    await subscription.close();
  }
  final sigIntSub = ProcessSignal.sigint.watch().listen(shutdown);
  final sigTermSub = ProcessSignal.sigterm.watch().listen(shutdown);

  _logger.info('Worker listening on $_subscriptionId...');
  try {
    await for (final message in subscription.streamingPull()) {
      // TODO: better error handling, e.g. to not crash the worker on bad input.
      final id = utf8.decode(message.data).trim();
      final bytes = await storage.downloadObject(_bucket, '$id.txt');
      final content = utf8.decode(bytes);
      final lineCount = content.isEmpty
          ? 0
          : LineSplitter.split(content).length;
      final trimmed = content.trim();
      final wordCount = trimmed.isEmpty
          ? 0
          : trimmed.split(RegExp(r'\s+')).length;

      await firestore.collection('notes').doc(id).update({
        'status': 'done',
        'lineCount': lineCount,
        'wordCount': wordCount,
      });

      await message.acknowledge();
      _logger.info({
        'message': 'Processed note',
        'id': id,
        'lineCount': lineCount,
        'wordCount': wordCount,
      });
    }
  } finally {
    await sigIntSub.cancel();
    await sigTermSub.cancel();
    await subscription.close();
    await pubSub.close();
    storage.close();
    await firestore.terminate();
  }
}
