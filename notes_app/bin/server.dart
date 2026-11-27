import 'dart:convert';

import 'package:google_cloud_auth/google_cloud_auth.dart';
import 'package:google_cloud_firestore/google_cloud_firestore.dart' as fs;
import 'package:google_cloud_logging/google_cloud_logging.dart';
import 'package:google_cloud_pubsub/google_cloud_pubsub.dart' as ps;
import 'package:google_cloud_secretmanager_v1/secretmanager.dart';
import 'package:google_cloud_shelf/google_cloud_shelf.dart';
import 'package:google_cloud_storage/google_cloud_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:uuid/uuid.dart';

const _projectId = 'goderbauer-cloud-xp-443538';
const _logger = StructuredLogger();
const _bucket = '$_projectId-notes';
const _uuid = Uuid();

Future<void> main() async {
  final secret = await _loadApiToken();

  final storage = Storage();
  final firestore = fs.Firestore(settings: fs.Settings(projectId: _projectId));

  final pubSub = ps.PubSub(projectId: _projectId);
  final topic = pubSub.topic('note-uploads');

  try {
    final app = NotesApp(
      apiToken: secret,
      storage: storage,
      firestore: firestore,
      pubSubTopic: topic,
    );

    final handler = const Pipeline()
        .addMiddleware(createLoggingMiddleware(projectId: _projectId))
        .addHandler(app.handler);

    await serveHandler(handler);
  } finally {
    await topic.close();
    await pubSub.close();
    storage.close();
    await firestore.terminate();
  }
}

Future<String> _loadApiToken() async {
  final credentials = await defaultCredentials();
  final secretManager = SecretManagerService(
    client: CredentialsHttpClient(credentials),
  );
  try {
    final response = await secretManager.accessSecretVersion(
      AccessSecretVersionRequest(
        name: 'projects/$_projectId/secrets/notes-api-token/versions/latest',
      ),
    );
    final payload = response.payload;
    if (payload == null) {
      throw StateError('Secret notes-api-token returned an empty payload.');
    }
    return utf8.decode(payload.data).trim();
  } finally {
    secretManager.close();
  }
}

class NotesApp {
  final String _apiToken;
  final Storage _storage;
  final fs.Firestore _firestore;
  final ps.Topic _pubSubTopic;

  NotesApp({
    required this._apiToken,
    required this._storage,
    required this._firestore,
    required this._pubSubTopic,
  });

  late final Handler handler = () {
    final notesRouter = Router()
      ..post('/', _notesPostHandler)
      ..get('/<id>', _notesGetHandler);

    final protectedNotes = const Pipeline()
        .addMiddleware(_requireApiToken)
        .addHandler(notesRouter.call);

    return (Router()
          ..mount('/notes', protectedNotes)
          ..get('/ping', _pingHandler))
        .call;
  }();

  Middleware get _requireApiToken =>
      (Handler innerHandler) => (Request request) {
        if (request.headers['X-Api-Token'] != _apiToken) {
          throw HttpResponseException.unauthorized(
            message: 'Invalid or missing API token',
          );
        }
        return innerHandler(request);
      };

  Future<Response> _notesPostHandler(Request request) async {
    // TODO: Probably not great that we read the entire body unchecked into memory.
    final note = await request.readAsString();
    final id = _uuid.v4();
    final name = '$id.txt';

    final data = {'id': id, 'status': 'pending'};
    await Future.wait<void>([
      _storage.uploadObjectFromString(
        _bucket,
        name,
        note,
        ifGenerationMatch: BigInt.zero,
      ),
      _firestore.collection('notes').doc(id).set(data),
    ]);

    final messageId = await _pubSubTopic.publish(utf8.encode(id));

    _logger.info({
      'message': 'Accepted note for processing',
      'id': id,
      'object': name,
      'pubsubMessageId': messageId,
    });

    return Response(
      202, // "Accepted"
      body: jsonEncode(data),
      headers: {'content-type': 'application/json', 'location': '/notes/$id'},
    );
  }

  Future<Response> _notesGetHandler(Request request, String id) async {
    final snapshot = await _firestore.collection('notes').doc(id).get();
    if (!snapshot.exists) {
      throw HttpResponseException.notFound(message: 'Note $id does not exist.');
    }

    final data = snapshot.data();
    _logger.info({
      'message': 'Fetched note',
      'id': id,
      'status': ?data?['status'],
    });

    return Response.ok(
      jsonEncode(data),
      headers: {'content-type': 'application/json'},
    );
  }

  Response _pingHandler(Request request) {
    _logger.info({
      'message': 'Health check OK',
      'route': '/ping',
      'method': request.method,
    });

    return Response.ok('OK\n');
  }
}

// AI-generated Workaround:
// SecretManagerService from google_cloud_secretmanager_v1 wants a http.Client,
// but google_cloud_auth out-of-the-box only provides Credentials.
class CredentialsHttpClient extends http.BaseClient {
  final Credentials _credentials;
  final http.Client _inner;
  CredentialsHttpClient(this._credentials, [http.Client? inner])
    : _inner = inner ?? http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final metadata = await _credentials.requestMetadata(uri: request.url);
    for (final MapEntry(:key, :value) in metadata.entries) {
      request.headers[key] = value.join(', ');
    }
    // Workaround for missing quota-project injection (google-cloud-dart#392):
    final quotaProject = switch (_credentials) {
      UserCredentials(:final quotaProjectId) => quotaProjectId,
      ServiceAccountCredentials(:final quotaProjectId) => quotaProjectId,
      _ => null,
    };
    if (quotaProject != null) {
      request.headers.putIfAbsent('x-goog-user-project', () => quotaProject);
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
