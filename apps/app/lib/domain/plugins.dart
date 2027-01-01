const String kPluginSecretRedactedSentinel = '__SHELFD_REDACTED__';

class PluginPermissions {
  final List<String> networkDomains;
  final bool libraryRead;
  final bool libraryWrite;

  const PluginPermissions({
    this.networkDomains = const [],
    this.libraryRead = false,
    this.libraryWrite = false,
  });

  factory PluginPermissions.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PluginPermissions();
    return PluginPermissions(
      networkDomains: (json['network_domains'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      libraryRead: json['library_read'] as bool? ?? false,
      libraryWrite: json['library_write'] as bool? ?? false,
    );
  }
}

class PluginCommandDef {
  final String name;
  final String? title;
  final String? description;
  final Map<String, dynamic>? inputSchema;

  const PluginCommandDef({
    required this.name,
    this.title,
    this.description,
    this.inputSchema,
  });

  String get displayTitle =>
      (title != null && title!.trim().isNotEmpty) ? title!.trim() : name;

  factory PluginCommandDef.fromJson(Map<String, dynamic> json) =>
      PluginCommandDef(
        name: json['name'] as String? ?? '',
        title: json['title'] as String?,
        description: json['description'] as String?,
        inputSchema: json['input_schema'] is Map
            ? Map<String, dynamic>.from(json['input_schema'] as Map)
            : null,
      );
}

class PluginCatalogDescriptor {
  final List<String> modes;
  final List<String> supportedFormats;
  final String? searchHint;
  final bool requiresAuth;

  const PluginCatalogDescriptor({
    this.modes = const [],
    this.supportedFormats = const [],
    this.searchHint,
    this.requiresAuth = false,
  });

  factory PluginCatalogDescriptor.fromJson(Map<String, dynamic> json) =>
      PluginCatalogDescriptor(
        modes: (json['modes'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList(),
        supportedFormats:
            (json['supported_formats'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList(),
        searchHint: json['search_hint'] as String?,
        requiresAuth: json['requires_auth'] as bool? ?? false,
      );
}

class PluginAuthFieldSpec {
  final String key;
  final String title;
  final String? description;
  final bool secret;
  final bool required;
  final String? placeholder;

  const PluginAuthFieldSpec({
    required this.key,
    required this.title,
    this.description,
    this.secret = false,
    this.required = false,
    this.placeholder,
  });

  factory PluginAuthFieldSpec.fromJson(Map<String, dynamic> json) {
    final key = json['key'] as String? ?? '';
    final rawTitle = json['title'] as String?;
    return PluginAuthFieldSpec(
      key: key,
      title: (rawTitle != null && rawTitle.trim().isNotEmpty)
          ? rawTitle.trim()
          : key,
      description: json['description'] as String?,
      secret: json['secret'] as bool? ?? false,
      required: json['required'] as bool? ?? false,
      placeholder: json['placeholder'] as String?,
    );
  }
}

class PluginAuthSpec {
  final List<String> methods;
  final String? title;
  final String? description;
  final String callbackParam;
  final List<PluginAuthFieldSpec> fields;

  const PluginAuthSpec({
    this.methods = const [],
    this.title,
    this.description,
    this.callbackParam = 'code',
    this.fields = const [],
  });

  bool get supportsOAuthPkce => methods.contains('oauth_pkce');
  bool get supportsToken => methods.contains('token');

  factory PluginAuthSpec.fromJson(Map<String, dynamic> json) {
    final rawCallback = json['callback_param'] as String?;
    return PluginAuthSpec(
      methods: (json['methods'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      title: json['title'] as String?,
      description: json['description'] as String?,
      callbackParam: (rawCallback != null && rawCallback.trim().isNotEmpty)
          ? rawCallback.trim()
          : 'code',
      fields: (json['fields'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => PluginAuthFieldSpec.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class PluginAuthStatus {
  final bool linked;
  final String? accountLabel;
  final String? clientId;
  final String? expiresAt;
  final String? authError;
  final List<String> methods;
  final Map<String, dynamic>? extra;

  const PluginAuthStatus({
    this.linked = false,
    this.accountLabel,
    this.clientId,
    this.expiresAt,
    this.authError,
    this.methods = const [],
    this.extra,
  });

  factory PluginAuthStatus.fromJson(Map<String, dynamic> json) =>
      PluginAuthStatus(
        linked:
            (json['linked'] as bool?) ?? (json['connected'] as bool?) ?? false,
        accountLabel: json['account_label'] as String?,
        clientId: json['client_id'] as String?,
        expiresAt: json['expires_at'] as String?,
        authError: json['auth_error'] as String?,
        methods: (json['methods'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList(),
        extra: json['extra'] is Map
            ? Map<String, dynamic>.from(json['extra'] as Map)
            : null,
      );
}

class PluginAuthTestResult {
  final bool ok;
  final String message;

  const PluginAuthTestResult({required this.ok, required this.message});

  factory PluginAuthTestResult.fromJson(Map<String, dynamic> json) =>
      PluginAuthTestResult(
        ok: (json['ok'] as bool?) ?? false,
        message: (json['message'] as String?) ?? '',
      );
}

class PluginAuthBeginResult {
  final String authorizeUrl;
  final String? clientId;
  final String? state;

  const PluginAuthBeginResult({
    required this.authorizeUrl,
    this.clientId,
    this.state,
  });

  factory PluginAuthBeginResult.fromJson(Map<String, dynamic> json) =>
      PluginAuthBeginResult(
        authorizeUrl: json['authorize_url'] as String? ?? '',
        clientId: json['client_id'] as String?,
        state: json['state'] as String?,
      );
}

class PluginActionDef {
  final String name;
  final String title;
  final String? description;
  final String? icon;
  final List<String> targets;
  final List<String> mediaTypes;
  final String mode;
  final String execution;

  const PluginActionDef({
    required this.name,
    required this.title,
    this.description,
    this.icon,
    this.targets = const ['book'],
    this.mediaTypes = const [],
    this.mode = 'immediate',
    this.execution = 'sync',
  });

  bool get isForm => mode == 'form';
  bool get isJob => execution == 'job';

  bool matchesTarget(
    String targetType, {
    required bool hasEpub,
    required bool hasAudio,
  }) {
    final target = targetType.toLowerCase().trim();
    if (targets.isNotEmpty &&
        !targets.any((t) => t.toLowerCase().trim() == target)) {
      return false;
    }
    if (mediaTypes.isEmpty) return true;
    for (final mt in mediaTypes) {
      final lower = mt.toLowerCase().trim();
      if (lower == 'ebook' && hasEpub) return true;
      if (lower == 'audiobook' && hasAudio) return true;
    }
    return false;
  }

  factory PluginActionDef.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String? ?? '';
    final rawTitle = json['title'] as String?;
    final rawMode = json['mode'] as String?;
    final rawExec = json['execution'] as String?;
    return PluginActionDef(
      name: name,
      title: (rawTitle != null && rawTitle.trim().isNotEmpty)
          ? rawTitle.trim()
          : name,
      description: json['description'] as String?,
      icon: json['icon'] as String?,
      targets: (json['targets'] as List<dynamic>? ?? const ['book'])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      mediaTypes: (json['media_types'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      mode: (rawMode != null && rawMode.trim().isNotEmpty)
          ? rawMode.trim()
          : 'immediate',
      execution: (rawExec != null && rawExec.trim().isNotEmpty)
          ? rawExec.trim()
          : 'sync',
    );
  }
}

class PluginActionTarget {
  final String type;
  final String id;
  final String? title;
  final List<String>? bookIds;

  const PluginActionTarget({
    required this.type,
    required this.id,
    this.title,
    this.bookIds,
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'id': id,
        if (title != null && title!.isNotEmpty) 'title': title,
        if (bookIds != null && bookIds!.isNotEmpty) 'book_ids': bookIds,
      };
}

class PluginActionResult {
  final String status;
  final String? message;
  final String? externalUrl;
  final String? openUrl;
  final String? downloadApiPath;
  final String? fileName;
  final String? mimeType;
  final String? jobId;
  final PluginJob? job;
  final Map<String, dynamic>? data;

  const PluginActionResult({
    required this.status,
    this.message,
    this.externalUrl,
    this.openUrl,
    this.downloadApiPath,
    this.fileName,
    this.mimeType,
    this.jobId,
    this.job,
    this.data,
  });

  bool get isCompleted => status == 'completed';
  bool get isClientHandoff => status == 'client_handoff';
  bool get isJobStarted => status == 'job_started';

  factory PluginActionResult.fromJson(Map<String, dynamic> json) =>
      PluginActionResult(
        status: json['status'] as String? ?? 'completed',
        message: json['message'] as String?,
        externalUrl: json['external_url'] as String?,
        openUrl: json['open_url'] as String?,
        downloadApiPath: json['download_api_path'] as String?,
        fileName: json['file_name'] as String?,
        mimeType: json['mime_type'] as String?,
        jobId: json['job_id'] as String?,
        job: json['job'] is Map
            ? PluginJob.fromJson(Map<String, dynamic>.from(json['job'] as Map))
            : null,
        data: json['data'] is Map
            ? Map<String, dynamic>.from(json['data'] as Map)
            : null,
      );
}

class PluginJob {
  final String id;
  final String userId;
  final String plugin;
  final String action;
  final String title;
  final String targetType;
  final String targetId;
  final String status;
  final int current;
  final int total;
  final String? itemTitle;
  final double itemProgressPct;
  final String? message;
  final String? error;
  final PluginActionResult? result;

  const PluginJob({
    required this.id,
    this.userId = '',
    required this.plugin,
    required this.action,
    required this.title,
    this.targetType = 'book',
    this.targetId = '',
    this.status = 'running',
    this.current = 0,
    this.total = 1,
    this.itemTitle,
    this.itemProgressPct = 0.0,
    this.message,
    this.error,
    this.result,
  });

  factory PluginJob.fromJson(Map<String, dynamic> json) => PluginJob(
        id: json['id'] as String? ?? '',
        userId: json['user_id'] as String? ?? '',
        plugin: json['plugin'] as String? ?? '',
        action: json['action'] as String? ?? '',
        title: json['title'] as String? ?? '',
        targetType: json['target_type'] as String? ?? 'book',
        targetId: json['target_id'] as String? ?? '',
        status: json['status'] as String? ?? 'running',
        current: (json['current'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 1,
        itemTitle: json['item_title'] as String?,
        itemProgressPct: (json['item_progress_pct'] as num?)?.toDouble() ?? 0.0,
        message: json['message'] as String?,
        error: json['error'] as String?,
        result: json['result'] is Map
            ? PluginActionResult.fromJson(
                Map<String, dynamic>.from(json['result'] as Map),
              )
            : null,
      );
}

class PluginSummary {
  final String name;
  final String displayName;
  final String version;
  final String? description;
  final String? homepage;
  final bool enabled;
  final bool daemon;
  final String status;
  final String? lastError;
  final List<String> capabilities;
  final List<String> catalogModes;
  final List<String> supportedFormats;
  final List<String> apiScopes;
  final PluginPermissions permissions;
  final Map<String, dynamic>? configSchema;
  final PluginAuthSpec? auth;
  final List<PluginCommandDef> commands;
  final PluginCatalogDescriptor? catalog;
  final List<PluginActionDef> actions;
  final bool configured;

  const PluginSummary({
    required this.name,
    required this.displayName,
    required this.version,
    this.description,
    this.homepage,
    this.enabled = false,
    this.daemon = false,
    this.status = 'disabled',
    this.lastError,
    this.capabilities = const [],
    this.catalogModes = const [],
    this.supportedFormats = const [],
    this.apiScopes = const [],
    this.permissions = const PluginPermissions(),
    this.configSchema,
    this.auth,
    this.commands = const [],
    this.catalog,
    this.actions = const [],
    this.configured = true,
  });

  bool get hasCatalog => capabilities.any((c) => c.toLowerCase() == 'catalog');
  bool get hasActions => actions.isNotEmpty;
  bool get hasAuth => auth != null && auth!.methods.isNotEmpty;
  bool get hasConfigSchema {
    final props = configSchema?['properties'];
    return props is Map && props.isNotEmpty;
  }

  List<String> get resolvedCatalogModes {
    if (catalog != null && catalog!.modes.isNotEmpty) return catalog!.modes;
    if (catalogModes.isNotEmpty) return catalogModes;
    return const ['browse'];
  }

  List<String> get resolvedSupportedFormats {
    if (catalog != null && catalog!.supportedFormats.isNotEmpty) {
      return catalog!.supportedFormats;
    }
    return supportedFormats;
  }

  factory PluginSummary.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String? ?? '';
    final rawDisplay = json['display_name'] as String?;
    return PluginSummary(
      name: name,
      displayName: (rawDisplay != null && rawDisplay.trim().isNotEmpty)
          ? rawDisplay.trim()
          : name,
      version: json['version'] as String? ?? '0.0.0',
      description: json['description'] as String?,
      homepage: json['homepage'] as String?,
      enabled: json['enabled'] as bool? ?? false,
      daemon: json['daemon'] as bool? ?? false,
      status: json['status'] as String? ?? 'disabled',
      lastError: json['last_error'] as String?,
      capabilities: (json['capabilities'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      catalogModes: (json['catalog_modes'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      supportedFormats:
          (json['supported_formats'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      apiScopes: (json['api_scopes'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      permissions: PluginPermissions.fromJson(
        json['permissions'] is Map
            ? Map<String, dynamic>.from(json['permissions'] as Map)
            : null,
      ),
      configSchema: json['config_schema'] is Map
          ? Map<String, dynamic>.from(json['config_schema'] as Map)
          : null,
      auth: json['auth'] is Map
          ? PluginAuthSpec.fromJson(
              Map<String, dynamic>.from(json['auth'] as Map),
            )
          : null,
      commands: (json['commands'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => PluginCommandDef.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      catalog: json['catalog'] is Map
          ? PluginCatalogDescriptor.fromJson(
              Map<String, dynamic>.from(json['catalog'] as Map),
            )
          : null,
      actions: (json['actions'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => PluginActionDef.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      configured: json['configured'] as bool? ?? true,
    );
  }
}

class PluginInstallResult {
  final PluginSummary plugin;
  final bool updated;
  final String? previousVersion;

  const PluginInstallResult({
    required this.plugin,
    this.updated = false,
    this.previousVersion,
  });

  factory PluginInstallResult.fromJson(Map<String, dynamic> json) {
    final prev = json['previous_version'] as String?;
    return PluginInstallResult(
      plugin: PluginSummary.fromJson(json),
      updated: json['updated'] as bool? ?? false,
      previousVersion:
          (prev != null && prev.trim().isNotEmpty) ? prev.trim() : null,
    );
  }
}

class PluginDetail {
  final PluginSummary summary;
  final List<String> logs;

  const PluginDetail({required this.summary, this.logs = const []});

  factory PluginDetail.fromJson(Map<String, dynamic> json) => PluginDetail(
        summary: PluginSummary.fromJson(json),
        logs: (json['logs'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

class PluginConfigResponse {
  final Map<String, dynamic> config;
  final List<String> secretFieldsSet;

  const PluginConfigResponse({
    this.config = const {},
    this.secretFieldsSet = const [],
  });

  factory PluginConfigResponse.fromJson(Map<String, dynamic> json) =>
      PluginConfigResponse(
        config: json['config'] is Map
            ? Map<String, dynamic>.from(json['config'] as Map)
            : const {},
        secretFieldsSet:
            (json['secret_fields_set'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .toList(),
      );
}
