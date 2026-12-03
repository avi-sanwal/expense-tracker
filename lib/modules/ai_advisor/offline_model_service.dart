import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

class OfflineModelException implements Exception {
  const OfflineModelException(this.message);

  final String message;

  @override
  String toString() => message;
}

class OfflineModelService extends ChangeNotifier {
  OfflineModelService({
    Future<Directory> Function()? getSupportDirectory,
    http.Client Function()? createClient,
  }) : _getSupportDirectory =
           getSupportDirectory ?? getApplicationSupportDirectory,
       _createClient = createClient ?? http.Client.new;

  static final instance = OfflineModelService().._registerLicenses();

  static const _storage = FlutterSecureStorage();
  static const _enabledKey = 'offline_qwen_enabled';
  static const _revision = 'ed4bdcdbcce9f095bb49e8759176c64e45fa294b';
  static const _fileName = 'Qwen3.5-0.8B-Q4_K_M.gguf';
  static const _fileSize = 532517120;
  static const _digest =
      'bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517';
  static final _modelUri = Uri.https(
    'huggingface.co',
    '/unsloth/Qwen3.5-0.8B-GGUF/resolve/$_revision/$_fileName',
  );
  static const _downloadError =
      'Could not download the offline model. Check your connection and retry.';
  static const _storageError =
      'Could not access offline model storage. Check available space and retry.';

  final Future<Directory> Function() _getSupportDirectory;
  final http.Client Function() _createClient;
  Future<void>? _initialization;
  Future<void>? _enabling;
  Future<void>? _disabling;
  Completer<void>? _downloadAbort;
  ChatGenerationTask? _generation;
  File? _model;
  bool _enabled = false;
  bool _busy = false;
  int _consentVersion = 0;
  double? _progress;
  String? _error;

  bool get enabled => _enabled;
  bool get enabling => _enabling != null;
  bool get ready => _enabled && _model != null;
  bool get downloading => _progress != null;
  bool get busy => _busy;
  double? get progress => _progress;
  String? get error => _error;

  void _registerLicenses() {
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks([
        'llama.cpp',
      ], await rootBundle.loadString('assets/licenses/llama_cpp.txt'));
      yield LicenseEntryWithLineBreaks([
        'Qwen3.5-0.8B',
      ], await rootBundle.loadString('assets/licenses/qwen3_5.txt'));
    });
  }

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    try {
      _enabled = await _storage.read(key: _enabledKey) == 'true';
      if (_enabled) {
        final model = await _modelFile();
        final partial = File('${model.path}.part');
        if (await partial.exists()) await partial.delete();
        if (await _matchesArtifact(model)) _model = model;
      }
    } on PlatformException {
      _error = _storageError;
    } on MissingPluginException {
      _error = _storageError;
    } on MissingPlatformDirectoryException {
      _error = _storageError;
    } on FileSystemException {
      _error = _storageError;
    }
    notifyListeners();
  }

  Future<void> enable() {
    final disabling = _disabling;
    if (disabling != null) return disabling.then((_) => enable());
    final enabling = _enabling;
    if (enabling != null) return enabling;
    final abort = _downloadAbort = Completer<void>();
    return _enabling = _enable(abort).whenComplete(() {
      _enabling = null;
      _downloadAbort = null;
      _progress = null;
      notifyListeners();
    });
  }

  Future<void> _enable(Completer<void> abort) async {
    await initialize();
    if (abort.isCompleted || ready) return;
    if (Platform.isAndroid &&
        Abi.current() != Abi.androidArm64 &&
        Abi.current() != Abi.androidX64) {
      _fail('The offline advisor requires a 64-bit Android device.');
    }
    _error = null;
    try {
      await _storage.write(key: _enabledKey, value: 'true');
      if (abort.isCompleted) return;
      _enabled = true;
      _progress = 0;
      notifyListeners();
      final model = await _modelFile();
      if (!await _matchesArtifact(model)) await _download(model, abort);
      if (!abort.isCompleted) _model = model;
    } on http.RequestAbortedException {
      if (!abort.isCompleted) _fail(_downloadError);
    } on http.ClientException {
      if (!abort.isCompleted) _fail(_downloadError);
    } on SocketException {
      if (!abort.isCompleted) _fail(_downloadError);
    } on TimeoutException {
      if (!abort.isCompleted) _fail(_downloadError);
    } on PlatformException {
      if (!abort.isCompleted) _fail(_storageError);
    } on MissingPluginException {
      if (!abort.isCompleted) _fail(_storageError);
    } on MissingPlatformDirectoryException {
      if (!abort.isCompleted) _fail(_storageError);
    } on FileSystemException {
      if (!abort.isCompleted) _fail(_storageError);
    } on OfflineModelException catch (exception) {
      if (!abort.isCompleted) _fail(exception.message);
    }
  }

  Future<void> disable() {
    final disabling = _disabling;
    if (disabling != null) return disabling;
    final abort = _downloadAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
    _enabled = false;
    _consentVersion++;
    _generation?.cancel();
    final operation = _disable().whenComplete(() {
      _disabling = null;
      notifyListeners();
    });
    _disabling = operation;
    notifyListeners();
    return operation;
  }

  Future<void> _disable() async {
    try {
      await initialize();
      try {
        await _enabling;
      } finally {
        await _storage.delete(key: _enabledKey);
      }
      _error = null;
    } on PlatformException {
      _fail('Could not save the offline advisor setting. Try again.');
    } on MissingPluginException {
      _fail('Could not save the offline advisor setting. Try again.');
    } finally {
      _enabled = false;
    }
  }

  Future<File> _modelFile() async {
    final root = await _getSupportDirectory();
    return File(path.join(root.path, 'offline_models', _revision, _fileName));
  }

  Future<bool> _matchesArtifact(File file) async {
    if (!await file.exists() || await file.length() != _fileSize) return false;
    return (await sha256.bind(file.openRead()).first).toString() == _digest;
  }

  Future<void> _download(File model, Completer<void> abort) async {
    if (abort.isCompleted) return;
    await model.parent.create(recursive: true);
    if (abort.isCompleted) return;
    final partial = File('${model.path}.part');
    final client = _createClient();
    try {
      final response = await _downloadResponse(client, abort.future);
      if (response.statusCode != 200) {
        throw const OfflineModelException(_downloadError);
      }
      if (response.contentLength case final length? when length != _fileSize) {
        throw const OfflineModelException(
          'The model download size is invalid.',
        );
      }
      final file = await partial.open(mode: FileMode.write);
      try {
        var received = 0;
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 60),
        )) {
          if (abort.isCompleted) return;
          received += chunk.length;
          if (received > _fileSize) {
            throw const OfflineModelException(
              'The model download is too large.',
            );
          }
          await file.writeFrom(chunk);
          final progress = (received * 100 ~/ _fileSize) / 100;
          if (_progress != progress) {
            _progress = progress;
            notifyListeners();
          }
        }
      } finally {
        await file.close();
      }
      if (abort.isCompleted) return;
      if (!await _matchesArtifact(partial)) {
        throw const OfflineModelException(
          'The model download could not be verified. Try again.',
        );
      }
      if (!abort.isCompleted) await partial.rename(model.path);
    } finally {
      client.close();
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<http.StreamedResponse> _downloadResponse(
    http.Client client,
    Future<void> abort,
  ) async {
    var uri = _modelUri;
    for (var redirects = 0; redirects <= 4; redirects++) {
      final request = http.AbortableRequest('GET', uri, abortTrigger: abort)
        ..followRedirects = false;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 60));
      if (![301, 302, 303, 307, 308].contains(response.statusCode)) {
        return response;
      }
      final location = response.headers[HttpHeaders.locationHeader];
      await response.stream.drain<void>().timeout(const Duration(seconds: 60));
      final redirect = location == null ? null : Uri.tryParse(location);
      final next = redirect == null ? null : uri.resolveUri(redirect);
      if (next == null ||
          next.scheme != 'https' ||
          next.port != 443 ||
          next.userInfo.isNotEmpty ||
          !(next.host == 'huggingface.co' ||
              next.host == 'cas-bridge.xethub.hf.co' ||
              next.host.endsWith('.cdn.hf.co'))) {
        throw const OfflineModelException('The model download URL is invalid.');
      }
      uri = next;
    }
    throw const OfflineModelException(
      'The model download redirected too often.',
    );
  }

  Never _fail(String message) {
    _error = message;
    throw OfflineModelException(message);
  }

  Future<String> generate(
    String prompt, {
    Map<String, Object?>? schema,
    int maxTokens = 256,
  }) async {
    await initialize();
    final model = _model;
    if (!_enabled || model == null) {
      throw const OfflineModelException(
        'Enable and download the offline model first.',
      );
    }
    if (_busy) {
      throw const OfflineModelException(
        'The offline advisor is already running.',
      );
    }
    _busy = true;
    final consentVersion = _consentVersion;
    notifyListeners();
    LlamaEngine? engine;
    try {
      await LlamaLogging.configure(
        level: LlamaLogLevel.none,
        nativeLevel: LlamaLogLevel.none,
      );
      engine = await LlamaEngine.load(
        LlamaModel(ModelSource.path(model.path)),
        params: const LlamaCppModelParams(
          contextSize: 2048,
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
          numberOfThreads: 4,
        ),
      );
      if (consentVersion != _consentVersion) {
        throw const OfflineModelException('Offline generation was cancelled.');
      }
      final task = _generation = engine.createTask(
        [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt)],
        params: GenerationParams(maxTokens: maxTokens, temp: 0),
        enableThinking: false,
        responseFormat: schema == null
            ? null
            : {
                'type': 'json_schema',
                'json_schema': {'schema': schema},
              },
      );
      final reply = await task.result;
      if (consentVersion != _consentVersion) {
        throw const OfflineModelException('Offline generation was cancelled.');
      }
      final text = reply.text.trim();
      if (text.isEmpty || reply.finishReason == LlamaFinishReason.length) {
        throw const OfflineModelException(
          'The offline model returned an incomplete reply.',
        );
      }
      return text;
    } on LlamaException {
      if (consentVersion != _consentVersion) {
        throw const OfflineModelException('Offline generation was cancelled.');
      }
      throw const OfflineModelException(
        'The offline model could not finish this request.',
      );
    } finally {
      try {
        await engine?.dispose();
      } finally {
        _generation = null;
        _busy = false;
        notifyListeners();
      }
    }
  }
}
