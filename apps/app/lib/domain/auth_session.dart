class User {
  final String id;
  final String username;
  final String role;

  const User({
    required this.id,
    required this.username,
    required this.role,
  });

  bool get isAdmin => role.toLowerCase() == 'admin';

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: json['id'] as String? ?? '',
      username: json['username'] as String? ?? '',
      role: json['role'] as String? ?? 'user',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'role': role,
      };
}

class ApiToken {
  final String id;
  final String name;
  final String? tokenPrefix;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;
  final DateTime? expiresAt;

  const ApiToken({
    required this.id,
    required this.name,
    this.tokenPrefix,
    this.createdAt,
    this.lastUsedAt,
    this.expiresAt,
  });

  factory ApiToken.fromJson(Map<String, dynamic> json) {
    final created = json['created_at'] as String?;
    final lastUsed = json['last_used_at'] as String?;
    final expires = json['expires_at'] as String?;
    return ApiToken(
      id: json['id']?.toString() ?? '',
      name: json['name'] as String? ?? '',
      tokenPrefix: (json['token_prefix'] ?? json['prefix']) as String?,
      createdAt: created != null ? DateTime.tryParse(created) : null,
      lastUsedAt: lastUsed != null ? DateTime.tryParse(lastUsed) : null,
      expiresAt: expires != null ? DateTime.tryParse(expires) : null,
    );
  }
}

class CreatedApiToken {
  final ApiToken metadata;
  final String token;

  const CreatedApiToken({
    required this.metadata,
    required this.token,
  });

  factory CreatedApiToken.fromJson(Map<String, dynamic> json) {
    final tokenObj = json['token_info'] is Map
        ? Map<String, dynamic>.from(json['token_info'] as Map)
        : json;
    return CreatedApiToken(
      metadata: ApiToken.fromJson(tokenObj),
      token: json['token'] as String? ?? '',
    );
  }
}

class MediaToken {
  final String token;
  final DateTime expiresAt;

  const MediaToken({
    required this.token,
    required this.expiresAt,
  });

  bool isExpiringSoon({
    Duration leeway = const Duration(minutes: 5),
    DateTime? now,
  }) {
    final reference = (now ?? DateTime.now()).toUtc();
    return expiresAt.toUtc().difference(reference) <= leeway;
  }

  factory MediaToken.fromJson(Map<String, dynamic> json) {
    final rawExpires = json['expires_at'] as String?;
    final parsed = rawExpires != null ? DateTime.tryParse(rawExpires) : null;
    final expiresIn = (json['expires_in'] as num?)?.toInt();
    return MediaToken(
      token: json['token'] as String? ?? '',
      expiresAt: parsed?.toUtc() ??
          DateTime.now().toUtc().add(Duration(seconds: expiresIn ?? 3600)),
    );
  }
}

class ServerConnectInfo {
  final String serverName;
  final String version;
  final String baseUrl;
  final String? apiBase;
  final String? mcpBase;
  final List<String> capabilities;
  final String? defaultUsername;

  const ServerConnectInfo({
    required this.serverName,
    required this.version,
    required this.baseUrl,
    this.apiBase,
    this.mcpBase,
    this.capabilities = const [],
    this.defaultUsername,
  });

  factory ServerConnectInfo.fromJson(Map<String, dynamic> json) {
    return ServerConnectInfo(
      serverName: json['server_name'] as String? ?? 'shelfd',
      version: json['version'] as String? ?? '0.1.0',
      baseUrl: json['base_url'] as String? ?? '',
      apiBase: json['api_base'] as String?,
      mcpBase: json['mcp_base'] as String?,
      capabilities: (json['capabilities'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      defaultUsername: json['default_username'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'server_name': serverName,
        'version': version,
        'base_url': baseUrl,
        if (apiBase != null) 'api_base': apiBase,
        if (mcpBase != null) 'mcp_base': mcpBase,
        'capabilities': capabilities,
        if (defaultUsername != null) 'default_username': defaultUsername,
      };
}

class AuthSession {
  final String serverUrl;
  final String? token;
  final User? user;
  final ServerConnectInfo? serverInfo;
  final bool offline;
  final bool isLoading;
  final String? errorMessage;

  const AuthSession({
    this.serverUrl = '',
    this.token,
    this.user,
    this.serverInfo,
    this.offline = false,
    this.isLoading = false,
    this.errorMessage,
  });

  bool get isAuthenticated => hasCredentials;
  bool get hasCredentials =>
      serverUrl.isNotEmpty && ((token != null && token!.isNotEmpty) || user != null);

  AuthSession copyWith({
    String? serverUrl,
    String? token,
    bool clearToken = false,
    User? user,
    bool clearUser = false,
    ServerConnectInfo? serverInfo,
    bool clearServerInfo = false,
    bool? offline,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AuthSession(
      serverUrl: serverUrl ?? this.serverUrl,
      token: clearToken ? null : (token ?? this.token),
      user: clearUser ? null : (user ?? this.user),
      serverInfo: clearServerInfo ? null : (serverInfo ?? this.serverInfo),
      offline: offline ?? this.offline,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class PairBeginResult {
  final String code;
  final DateTime? expiresAt;

  const PairBeginResult({required this.code, this.expiresAt});

  factory PairBeginResult.fromJson(Map<String, dynamic> json) {
    final rawExp = json['expires_at'] as String?;
    return PairBeginResult(
      code: json['code'] as String? ?? '',
      expiresAt: rawExp != null ? DateTime.tryParse(rawExp) : null,
    );
  }
}
