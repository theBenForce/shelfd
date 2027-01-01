class PluginFormEntry {
  final String id;
  final int index;
  final String title;
  final String? subtitle;
  final String? iconUri;
  final String? imageUrl;

  const PluginFormEntry({
    required this.id,
    required this.index,
    required this.title,
    this.subtitle,
    this.iconUri,
    this.imageUrl,
  });

  factory PluginFormEntry.fromJson(Map<String, dynamic> json) {
    final idx = (json['index'] as num?)?.toInt() ?? 0;
    return PluginFormEntry(
      id: json['id']?.toString() ?? '$idx',
      index: idx,
      title: json['title'] as String? ?? 'Item ${idx + 1}',
      subtitle: json['subtitle'] as String?,
      iconUri: json['icon_uri'] as String?,
      imageUrl: json['image_url'] as String?,
    );
  }
}

class PluginFieldVisibilityRule {
  final String field;
  final String? equals;
  final List<String> inValues;

  const PluginFieldVisibilityRule({
    required this.field,
    this.equals,
    this.inValues = const [],
  });

  bool evaluate(Map<String, dynamic> formValues) {
    final current = formValues[field]?.toString() ?? '';
    if (equals != null && equals!.isNotEmpty) return current == equals;
    if (inValues.isNotEmpty) return inValues.contains(current);
    return true;
  }

  factory PluginFieldVisibilityRule.fromJson(Map<String, dynamic> json) =>
      PluginFieldVisibilityRule(
        field: json['field'] as String? ?? '',
        equals: json['equals']?.toString(),
        inValues: (json['in'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

class PluginOptionItem {
  final String value;
  final String label;
  final String? subtitle;
  final String? description;
  final String? imageUrl;
  final String? iconUri;
  final String? badge;
  final int? count;
  final Map<String, dynamic>? meta;

  const PluginOptionItem({
    required this.value,
    required this.label,
    this.subtitle,
    this.description,
    this.imageUrl,
    this.iconUri,
    this.badge,
    this.count,
    this.meta,
  });

  factory PluginOptionItem.fromJson(Map<String, dynamic> json) {
    final val = json['value']?.toString() ?? '';
    final rawLabel = json['label'] as String?;
    return PluginOptionItem(
      value: val,
      label: (rawLabel != null && rawLabel.trim().isNotEmpty)
          ? rawLabel.trim()
          : val,
      subtitle: json['subtitle'] as String?,
      description: json['description'] as String?,
      imageUrl: json['image_url'] as String?,
      iconUri: json['icon_uri'] as String?,
      badge: json['badge'] as String?,
      count: (json['count'] as num?)?.toInt(),
      meta: json['meta'] is Map
          ? Map<String, dynamic>.from(json['meta'] as Map)
          : null,
    );
  }
}

class PluginAssetPickerTab {
  final String id;
  final String label;
  final bool searchable;

  const PluginAssetPickerTab({
    required this.id,
    required this.label,
    this.searchable = false,
  });

  factory PluginAssetPickerTab.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String? ?? '';
    final rawLabel = json['label'] as String?;
    return PluginAssetPickerTab(
      id: id,
      label: (rawLabel != null && rawLabel.trim().isNotEmpty)
          ? rawLabel.trim()
          : id,
      searchable: json['searchable'] as bool? ?? false,
    );
  }
}

sealed class PluginInputFieldSpec {
  final String key;
  final String kind;
  final String title;
  final String? description;
  final String? placeholder;
  final bool required;
  final dynamic defaultValue;
  final PluginFieldVisibilityRule? visibleWhen;
  final List<PluginOptionItem> options;
  final String? optionsSource;
  final bool searchable;
  final String? emptyMessage;

  const PluginInputFieldSpec({
    required this.key,
    required this.kind,
    required this.title,
    this.description,
    this.placeholder,
    this.required = false,
    this.defaultValue,
    this.visibleWhen,
    this.options = const [],
    this.optionsSource,
    this.searchable = false,
    this.emptyMessage,
  });

  bool isVisible(Map<String, dynamic> formValues) =>
      visibleWhen?.evaluate(formValues) ?? true;

  factory PluginInputFieldSpec.fromJson(Map<String, dynamic> json) {
    final key = json['key'] as String? ?? '';
    final kind = json['kind'] as String? ?? 'text';
    final rawTitle = json['title'] as String?;
    final title = (rawTitle != null && rawTitle.trim().isNotEmpty)
        ? rawTitle.trim()
        : key;
    final description = json['description'] as String?;
    final placeholder = json['placeholder'] as String?;
    final required = json['required'] as bool? ?? false;
    final defaultValue = json['default_value'];
    final visibleWhen = json['visible_when'] is Map
        ? PluginFieldVisibilityRule.fromJson(
            Map<String, dynamic>.from(json['visible_when'] as Map),
          )
        : null;
    final options = (json['options'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => PluginOptionItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final optionsSource = json['options_source'] as String?;
    final searchable = json['searchable'] as bool? ?? false;
    final emptyMessage = json['empty_message'] as String?;

    return switch (kind) {
      'boolean' => BooleanFieldSpec(
          key: key,
          title: title,
          description: description,
          required: required,
          defaultValue: defaultValue is bool ? defaultValue : false,
          visibleWhen: visibleWhen,
        ),
      'select' => SelectFieldSpec(
          key: key,
          title: title,
          description: description,
          required: required,
          defaultValue: defaultValue,
          visibleWhen: visibleWhen,
          options: options,
        ),
      'segmented' => SegmentedFieldSpec(
          key: key,
          title: title,
          description: description,
          required: required,
          defaultValue: defaultValue,
          visibleWhen: visibleWhen,
          options: options,
        ),
      'remote_select' => RemoteSelectFieldSpec(
          key: key,
          title: title,
          description: description,
          placeholder: placeholder,
          required: required,
          defaultValue: defaultValue,
          visibleWhen: visibleWhen,
          options: options,
          optionsSource: optionsSource,
          searchable: searchable,
          emptyMessage: emptyMessage,
        ),
      'asset_picker' => AssetPickerFieldSpec(
          key: key,
          title: title,
          description: description,
          required: required,
          defaultValue: defaultValue,
          visibleWhen: visibleWhen,
          options: options,
          optionsSource: optionsSource,
          searchable: searchable,
          emptyMessage: emptyMessage,
          assetShape: json['asset_shape'] as String?,
          tabs: (json['tabs'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map((e) =>
                  PluginAssetPickerTab.fromJson(Map<String, dynamic>.from(e)))
              .toList(),
          allowUpload: json['allow_upload'] as bool? ?? false,
          perEntryOverride: json['per_entry_override'] as bool? ?? false,
          overrideKey: json['override_key'] as String?,
          overrideLabel: json['override_label'] as String?,
        ),
      _ => TextFieldSpec(
          key: key,
          kind: kind,
          title: title,
          description: description,
          placeholder: placeholder,
          required: required,
          defaultValue: defaultValue,
          visibleWhen: visibleWhen,
        ),
    };
  }
}

final class TextFieldSpec extends PluginInputFieldSpec {
  const TextFieldSpec({
    required super.key,
    super.kind = 'text',
    required super.title,
    super.description,
    super.placeholder,
    super.required,
    super.defaultValue,
    super.visibleWhen,
  });
}

final class BooleanFieldSpec extends PluginInputFieldSpec {
  const BooleanFieldSpec({
    required super.key,
    required super.title,
    super.description,
    super.required,
    super.defaultValue = false,
    super.visibleWhen,
  }) : super(kind: 'boolean');
}

final class SelectFieldSpec extends PluginInputFieldSpec {
  const SelectFieldSpec({
    required super.key,
    required super.title,
    super.description,
    super.required,
    super.defaultValue,
    super.visibleWhen,
    super.options,
  }) : super(kind: 'select');
}

final class SegmentedFieldSpec extends PluginInputFieldSpec {
  const SegmentedFieldSpec({
    required super.key,
    required super.title,
    super.description,
    super.required,
    super.defaultValue,
    super.visibleWhen,
    super.options,
  }) : super(kind: 'segmented');
}

final class RemoteSelectFieldSpec extends PluginInputFieldSpec {
  const RemoteSelectFieldSpec({
    required super.key,
    required super.title,
    super.description,
    super.placeholder,
    super.required,
    super.defaultValue,
    super.visibleWhen,
    super.options,
    super.optionsSource,
    super.searchable,
    super.emptyMessage,
  }) : super(kind: 'remote_select');
}

final class AssetPickerFieldSpec extends PluginInputFieldSpec {
  final String? assetShape;
  final List<PluginAssetPickerTab> tabs;
  final bool allowUpload;
  final bool perEntryOverride;
  final String? overrideKey;
  final String? overrideLabel;

  const AssetPickerFieldSpec({
    required super.key,
    required super.title,
    super.description,
    super.required,
    super.defaultValue,
    super.visibleWhen,
    super.options,
    super.optionsSource,
    super.searchable,
    super.emptyMessage,
    this.assetShape,
    this.tabs = const [],
    this.allowUpload = false,
    this.perEntryOverride = false,
    this.overrideKey,
    this.overrideLabel,
  }) : super(kind: 'asset_picker');
}

class PluginActionFormSpec {
  final String title;
  final String? description;
  final String? submitLabel;
  final bool authRequired;
  final String? authMessage;
  final List<PluginFormEntry> entries;
  final List<PluginInputFieldSpec> fields;

  const PluginActionFormSpec({
    required this.title,
    this.description,
    this.submitLabel,
    this.authRequired = false,
    this.authMessage,
    this.entries = const [],
    this.fields = const [],
  });

  factory PluginActionFormSpec.fromJson(Map<String, dynamic> json) =>
      PluginActionFormSpec(
        title: json['title'] as String? ?? 'Plugin Action',
        description: json['description'] as String?,
        submitLabel: json['submit_label'] as String?,
        authRequired: json['auth_required'] as bool? ?? false,
        authMessage: json['auth_message'] as String?,
        entries: (json['entries'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => PluginFormEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        fields: (json['fields'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                PluginInputFieldSpec.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class PluginActionOptionsResult {
  final List<PluginOptionItem> items;
  final String? nextCursor;

  const PluginActionOptionsResult({this.items = const [], this.nextCursor});

  factory PluginActionOptionsResult.fromJson(Map<String, dynamic> json) {
    final cursor = json['next_cursor'] as String?;
    return PluginActionOptionsResult(
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => PluginOptionItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      nextCursor: (cursor != null && cursor.isNotEmpty) ? cursor : null,
    );
  }
}

class CatalogFormat {
  final String format;
  final String? label;
  final int? sizeBytes;

  const CatalogFormat({required this.format, this.label, this.sizeBytes});

  String get displayLabel => (label != null && label!.trim().isNotEmpty)
      ? label!.trim()
      : format.toUpperCase();

  factory CatalogFormat.fromJson(Map<String, dynamic> json) => CatalogFormat(
        format: json['format'] as String? ?? '',
        label: json['label'] as String?,
        sizeBytes: (json['size_bytes'] as num?)?.toInt(),
      );
}

class CatalogGroup {
  final String id;
  final String label;
  final int? count;

  const CatalogGroup({required this.id, required this.label, this.count});

  String get displayLabel => count != null ? '$label ($count)' : label;

  factory CatalogGroup.fromJson(Map<String, dynamic> json) => CatalogGroup(
        id: json['id'] as String? ?? '',
        label: json['label'] as String? ?? '',
        count: (json['count'] as num?)?.toInt(),
      );
}

class CatalogItem {
  final String externalId;
  final String title;
  final List<String> authors;
  final String? summary;
  final String? coverUrl;
  final String? group;
  final String? publisher;
  final String? language;
  final List<String> genres;
  final List<CatalogFormat> formats;
  final String status;
  final String? uploadJobId;
  final String? bookId;

  const CatalogItem({
    required this.externalId,
    required this.title,
    this.authors = const [],
    this.summary,
    this.coverUrl,
    this.group,
    this.publisher,
    this.language,
    this.genres = const [],
    this.formats = const [],
    this.status = 'available',
    this.uploadJobId,
    this.bookId,
  });

  bool get isInLibrary => status == 'in_library';
  bool get isStaged => status == 'staged';
  bool get isAvailable => status == 'available';

  CatalogItem copyWith({
    String? status,
    String? uploadJobId,
    String? bookId,
  }) =>
      CatalogItem(
        externalId: externalId,
        title: title,
        authors: authors,
        summary: summary,
        coverUrl: coverUrl,
        group: group,
        publisher: publisher,
        language: language,
        genres: genres,
        formats: formats,
        status: status ?? this.status,
        uploadJobId: uploadJobId ?? this.uploadJobId,
        bookId: bookId ?? this.bookId,
      );

  factory CatalogItem.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status'] as String?;
    return CatalogItem(
      externalId: json['external_id'] as String? ?? '',
      title: json['title'] as String? ?? 'Untitled',
      authors: (json['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      summary: json['summary'] as String?,
      coverUrl: json['cover_url'] as String?,
      group: json['group'] as String?,
      publisher: json['publisher'] as String?,
      language: json['language'] as String?,
      genres: (json['genres'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      formats: (json['formats'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => CatalogFormat.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      status: (rawStatus != null && rawStatus.isNotEmpty)
          ? rawStatus
          : 'available',
      uploadJobId: json['upload_job_id'] as String?,
      bookId: json['book_id'] as String?,
    );
  }
}

class CatalogPage {
  final List<CatalogItem> items;
  final List<CatalogGroup> groups;
  final String? nextCursor;
  final int? totalCount;
  final bool cached;
  final DateTime? cachedAt;

  const CatalogPage({
    this.items = const [],
    this.groups = const [],
    this.nextCursor,
    this.totalCount,
    this.cached = false,
    this.cachedAt,
  });

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;

  factory CatalogPage.fromJson(Map<String, dynamic> json) {
    final next = json['next_cursor'] as String?;
    final cachedAt = json['cached_at'] as String?;
    return CatalogPage(
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => CatalogItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      groups: (json['groups'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => CatalogGroup.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      nextCursor: (next != null && next.isNotEmpty) ? next : null,
      totalCount: (json['total_count'] as num?)?.toInt(),
      cached: json['cached'] as bool? ?? false,
      cachedAt: (cachedAt != null && cachedAt.isNotEmpty)
          ? DateTime.tryParse(cachedAt)
          : null,
    );
  }
}

class CatalogStageItemRequest {
  final String externalId;
  final String? title;
  final String? preferredFormat;

  const CatalogStageItemRequest({
    required this.externalId,
    this.title,
    this.preferredFormat,
  });

  Map<String, dynamic> toJson() => {
        'external_id': externalId,
        if (title != null && title!.isNotEmpty) 'title': title,
        if (preferredFormat != null && preferredFormat!.isNotEmpty)
          'preferred_format': preferredFormat,
      };
}

class CatalogStagedEntry {
  final String externalId;
  final String? title;
  final String? uploadJobId;
  final String status;
  final String? error;

  const CatalogStagedEntry({
    required this.externalId,
    this.title,
    this.uploadJobId,
    required this.status,
    this.error,
  });

  bool get isFailed => status == 'failed';

  factory CatalogStagedEntry.fromJson(Map<String, dynamic> json) =>
      CatalogStagedEntry(
        externalId: json['external_id'] as String? ?? '',
        title: json['title'] as String?,
        uploadJobId: json['upload_job_id'] as String?,
        status: json['status'] as String? ?? 'staged',
        error: json['error'] as String?,
      );
}

class CatalogStageResult {
  final String? batchId;
  final bool isAsync;
  final String? jobId;
  final List<CatalogStagedEntry> results;
  final String? message;

  const CatalogStageResult({
    this.batchId,
    this.isAsync = false,
    this.jobId,
    this.results = const [],
    this.message,
  });

  factory CatalogStageResult.fromJson(Map<String, dynamic> json) =>
      CatalogStageResult(
        batchId: json['batch_id'] as String?,
        isAsync: json['async'] as bool? ?? false,
        jobId: json['job_id'] as String?,
        results: (json['results'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => CatalogStagedEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        message: json['message'] as String?,
      );
}
