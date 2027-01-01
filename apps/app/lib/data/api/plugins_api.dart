import '../../domain/plugin_forms.dart';
import '../../domain/plugins.dart';
import '../http/shelfd_http_client.dart';

class PluginsApi {
  final ShelfdHttpClient _http;

  const PluginsApi(this._http);

  Future<List<PluginSummary>> listPlugins() async {
    final res = await _http.get('/api/v1/plugins');
    final items = _http.decodeJsonList(res, listKey: 'plugins');
    return items
        .whereType<Map>()
        .map((e) => PluginSummary.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<PluginDetail> getPlugin(String name) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.get('/api/v1/plugins/$en');
    return PluginDetail.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load plugin.'),
    );
  }

  Future<List<PluginSummary>> discoverPlugins() async {
    final res = await _http.postJson('/api/v1/plugins/discover');
    final items = _http.decodeJsonList(res, listKey: 'plugins');
    return items
        .whereType<Map>()
        .map((e) => PluginSummary.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<PluginInstallResult> installPluginZip({
    required List<int> bytes,
    required String filename,
  }) async {
    final res = await _http.postMultipartBytes(
      '/api/v1/plugins/install',
      fieldName: 'file',
      bytes: bytes,
      filename: filename,
    );
    return PluginInstallResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to install plugin.'),
    );
  }

  Future<PluginInstallResult> updatePluginZip(
    String name, {
    required List<int> bytes,
    required String filename,
  }) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.postMultipartBytes(
      '/api/v1/plugins/$en/update',
      fieldName: 'file',
      bytes: bytes,
      filename: filename,
    );
    return PluginInstallResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to update plugin.'),
    );
  }

  Future<PluginSummary> setPluginEnabled(String name, bool enabled) async {
    final en = _http.encodePathSegment(name);
    final action = enabled ? 'enable' : 'disable';
    final res = await _http.postJson('/api/v1/plugins/$en/$action');
    return PluginSummary.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to $action plugin.'),
    );
  }

  Future<PluginConfigResponse> getConfig(String name) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.get('/api/v1/plugins/$en/config');
    return PluginConfigResponse.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load plugin config.'),
    );
  }

  Future<PluginConfigResponse> updateConfig(
    String name,
    Map<String, dynamic> config,
  ) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.putJson(
      '/api/v1/plugins/$en/config',
      body: {'config': config},
    );
    return PluginConfigResponse.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to save plugin config.'),
    );
  }

  Future<Map<String, dynamic>> invokeCommand(
    String name,
    String command, {
    Map<String, dynamic> input = const {},
  }) async {
    final en = _http.encodePathSegment(name);
    final ec = _http.encodePathSegment(command);
    final res = await _http.postJson(
      '/api/v1/plugins/$en/commands/$ec',
      body: {'input': input},
      timeout: const Duration(seconds: 60),
    );
    return _http.decodeJsonMap(res, fallback: 'Plugin command failed.');
  }

  Future<PluginAuthStatus> getAuthStatus(String name) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.get('/api/v1/plugins/$en/auth/status');
    return PluginAuthStatus.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load auth status.'),
    );
  }

  Future<PluginAuthTestResult> testAuth(String name) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.postJson('/api/v1/plugins/$en/auth/test');
    return PluginAuthTestResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Auth test failed.'),
    );
  }

  Future<PluginAuthBeginResult> beginAuth(
    String name, {
    required String method,
    String? redirectUri,
    String? codeChallenge,
    String? state,
  }) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.postJson(
      '/api/v1/plugins/$en/auth/begin',
      body: {
        'method': method,
        'redirect_uri': ?redirectUri,
        'code_challenge': ?codeChallenge,
        'state': ?state,
      },
    );
    return PluginAuthBeginResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to start authorization.'),
    );
  }

  Future<PluginAuthStatus> completeAuth(
    String name, {
    required String method,
    String? code,
    String? codeVerifier,
    String? redirectUri,
    Map<String, String>? fields,
  }) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.postJson(
      '/api/v1/plugins/$en/auth/complete',
      body: {
        'method': method,
        'code': ?code,
        'code_verifier': ?codeVerifier,
        'redirect_uri': ?redirectUri,
        if (fields != null && fields.isNotEmpty) 'fields': fields,
      },
    );
    return PluginAuthStatus.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to complete authorization.'),
    );
  }

  Future<void> disconnectAuth(String name) async {
    final en = _http.encodePathSegment(name);
    final res = await _http.delete('/api/v1/plugins/$en/auth/disconnect');
    _http.throwIfError(res, fallback: 'Failed to disconnect account.');
  }

  Future<PluginActionFormSpec> prepareAction(
    String plugin,
    String action, {
    required PluginActionTarget target,
  }) async {
    final ep = _http.encodePathSegment(plugin);
    final ea = _http.encodePathSegment(action);
    final res = await _http.postJson(
      '/api/v1/plugins/$ep/actions/$ea/prepare',
      body: {'target': target.toJson()},
    );
    return PluginActionFormSpec.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to prepare plugin action.'),
    );
  }

  Future<PluginActionOptionsResult> getActionOptions(
    String plugin,
    String action, {
    required String source,
    String? query,
    String? cursor,
    String? tab,
  }) async {
    final ep = _http.encodePathSegment(plugin);
    final ea = _http.encodePathSegment(action);
    final res = await _http.get(
      '/api/v1/plugins/$ep/actions/$ea/options',
      query: {
        'source': source,
        if (query != null && query.isNotEmpty) 'q': query,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        if (tab != null && tab.isNotEmpty) 'tab': tab,
      },
    );
    return PluginActionOptionsResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load action options.'),
    );
  }

  Future<PluginOptionItem> uploadActionAsset(
    String plugin,
    String action, {
    required List<int> bytes,
    required String filename,
    Map<String, String>? fields,
  }) async {
    final ep = _http.encodePathSegment(plugin);
    final ea = _http.encodePathSegment(action);
    final res = await _http.postMultipartBytes(
      '/api/v1/plugins/$ep/actions/$ea/assets',
      fieldName: 'file',
      bytes: bytes,
      filename: filename,
      fields: fields,
    );
    return PluginOptionItem.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to upload asset.'),
    );
  }

  Future<PluginActionResult> invokeAction(
    String plugin,
    String action, {
    required PluginActionTarget target,
    Map<String, dynamic> inputs = const {},
  }) async {
    final ep = _http.encodePathSegment(plugin);
    final ea = _http.encodePathSegment(action);
    final res = await _http.postJson(
      '/api/v1/plugins/$ep/actions/$ea/invoke',
      body: {'target': target.toJson(), 'inputs': inputs},
      timeout: const Duration(seconds: 60),
    );
    return PluginActionResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to run plugin action.'),
    );
  }

  Future<CatalogPage> getCatalog(
    String plugin, {
    String? mode,
    String? query,
    String? group,
    String? cursor,
    int limit = 24,
  }) async {
    final ep = _http.encodePathSegment(plugin);
    final res = await _http.get(
      '/api/v1/plugins/$ep/catalog',
      query: {
        'limit': '$limit',
        if (mode != null && mode.isNotEmpty) 'mode': mode,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (group != null && group.isNotEmpty) 'group': group,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      timeout: const Duration(seconds: 30),
    );
    return CatalogPage.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load catalog.'),
    );
  }

  Future<CatalogStageResult> stageCatalogItems(
    String plugin,
    List<CatalogStageItemRequest> items,
  ) async {
    final ep = _http.encodePathSegment(plugin);
    final res = await _http.postJson(
      '/api/v1/plugins/$ep/catalog/stage',
      body: {'items': items.map((e) => e.toJson()).toList()},
      timeout: const Duration(seconds: 60),
    );
    return CatalogStageResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to stage catalog items.'),
    );
  }

  Future<List<PluginJob>> listPluginJobs() async {
    final res = await _http.get('/api/v1/plugins/jobs');
    final items = _http.decodeJsonList(res, listKey: 'jobs');
    return items
        .whereType<Map>()
        .map((e) => PluginJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> dismissPluginJob(String jobId) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.delete('/api/v1/plugins/jobs/$ej');
    _http.throwIfError(res, fallback: 'Failed to dismiss plugin job.');
  }
}
