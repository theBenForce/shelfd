import 'package:flutter/material.dart';
import '../../../domain/plugins.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

/// Renders a JSON Schema `properties` object with safe secret masking and
/// full controller disposal for dynamic array items.
class SchemaForm extends StatefulWidget {
  final Map<String, dynamic> schema;
  final Map<String, dynamic> initialValues;
  final Set<String> secretFieldsSet;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool enabled;

  const SchemaForm({
    super.key,
    required this.schema,
    required this.initialValues,
    this.secretFieldsSet = const {},
    required this.onChanged,
    this.enabled = true,
  });

  @override
  State<SchemaForm> createState() => _SchemaFormState();
}

class _SchemaFormState extends State<SchemaForm> {
  final Map<String, dynamic> _values = {};
  final Map<String, TextEditingController> _scalarControllers = {};
  final Map<String, List<TextEditingController>> _arrayControllers = {};
  final Set<String> _secretKeys = {};
  final Set<String> _hadStoredSecret = {};
  final Set<String> _modifiedSecretKeys = {};
  final Set<String> _revealedKeys = {};

  Map<String, dynamic> get _properties {
    final raw = widget.schema['properties'];
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return const {};
  }

  Set<String> get _requiredFields {
    final raw = widget.schema['required'];
    if (raw is List) return raw.map((e) => e.toString()).toSet();
    return const {};
  }

  @override
  void initState() {
    super.initState();
    _initStateFromProps();
  }

  @override
  void didUpdateWidget(covariant SchemaForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.schema != widget.schema ||
        oldWidget.initialValues != widget.initialValues ||
        oldWidget.secretFieldsSet != widget.secretFieldsSet) {
      _disposeControllers();
      _initStateFromProps();
    }
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _disposeControllers() {
    for (final ctrl in _scalarControllers.values) {
      ctrl.dispose();
    }
    _scalarControllers.clear();
    for (final list in _arrayControllers.values) {
      for (final ctrl in list) {
        ctrl.dispose();
      }
    }
    _arrayControllers.clear();
  }

  bool _detectSecret(String key, Map<String, dynamic> prop, dynamic rawVal) {
    return prop['secret'] == true ||
        prop['x-secret'] == true ||
        prop['format'] == 'password' ||
        widget.secretFieldsSet.contains(key) ||
        rawVal == kPluginSecretRedactedSentinel;
  }

  void _initStateFromProps() {
    _values.clear();
    _secretKeys.clear();
    _hadStoredSecret.clear();
    _modifiedSecretKeys.clear();
    _revealedKeys.clear();

    for (final entry in _properties.entries) {
      final key = entry.key;
      final prop = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : const <String, dynamic>{};
      final rawVal = widget.initialValues.containsKey(key)
          ? widget.initialValues[key]
          : prop['default'];
      final type = prop['type']?.toString() ?? 'string';
      final isSecret = _detectSecret(key, prop, rawVal);

      if (isSecret) {
        _secretKeys.add(key);
        final isRedacted = rawVal == kPluginSecretRedactedSentinel;
        final isStored = isRedacted || widget.secretFieldsSet.contains(key);
        if (isStored) _hadStoredSecret.add(key);
        if (isRedacted) {
          _values[key] = kPluginSecretRedactedSentinel;
          _scalarControllers[key] = TextEditingController();
        } else if (rawVal != null && rawVal.toString().isNotEmpty) {
          _values[key] = rawVal.toString();
          _scalarControllers[key] = TextEditingController(text: rawVal.toString());
        } else {
          _scalarControllers[key] = TextEditingController();
        }
        continue;
      }

      if (type == 'array') {
        final items = rawVal is List
            ? rawVal.map((e) => e.toString()).toList()
            : <String>[];
        _values[key] = items;
        _arrayControllers[key] =
            items.map((item) => TextEditingController(text: item)).toList();
      } else if (type == 'boolean') {
        _values[key] = rawVal is bool ? rawVal : false;
      } else if (type == 'integer' || type == 'number') {
        _values[key] = rawVal;
        _scalarControllers[key] =
            TextEditingController(text: rawVal?.toString() ?? '');
      } else {
        if (rawVal != null) _values[key] = rawVal.toString();
        _scalarControllers[key] =
            TextEditingController(text: rawVal?.toString() ?? '');
      }
    }
  }

  void _emit() {
    final out = <String, dynamic>{};
    for (final entry in _properties.entries) {
      final key = entry.key;
      if (_secretKeys.contains(key)) {
        if (_hadStoredSecret.contains(key) && !_modifiedSecretKeys.contains(key)) {
          // Preserve redacted sentinel if backend sent one; otherwise omit key
          // so the server keeps the existing encrypted secret intact.
          if (widget.initialValues[key] == kPluginSecretRedactedSentinel) {
            out[key] = kPluginSecretRedactedSentinel;
          }
          continue;
        }
        final value = _values[key]?.toString() ?? '';
        if (value.isNotEmpty || _modifiedSecretKeys.contains(key)) {
          out[key] = value;
        }
        continue;
      }
      if (_values.containsKey(key)) {
        out[key] = _values[key];
      }
    }
    widget.onChanged(out);
  }

  void _addArrayItem(String key) {
    final ctrls = _arrayControllers.putIfAbsent(key, () => []);
    setState(() {
      ctrls.add(TextEditingController());
      _values[key] = ctrls.map((c) => c.text).toList();
    });
    _emit();
  }

  void _removeArrayItem(String key, int index) {
    final ctrls = _arrayControllers[key];
    if (ctrls == null || index < 0 || index >= ctrls.length) return;
    final removed = ctrls.removeAt(index);
    removed.dispose();
    setState(() {
      _values[key] = ctrls.map((c) => c.text).toList();
    });
    _emit();
  }

  @override
  Widget build(BuildContext context) {
    final props = _properties;
    if (props.isEmpty) return const SizedBox.shrink();
    final requiredSet = _requiredFields;
    final entries = props.entries.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < entries.length; i++) ...[
          if (i > 0) const SizedBox(height: AppTokens.space4),
          _buildField(
            context,
            entries[i].key,
            entries[i].value is Map
                ? Map<String, dynamic>.from(entries[i].value as Map)
                : const <String, dynamic>{},
            requiredSet.contains(entries[i].key),
          ),
        ],
      ],
    );
  }

  Widget _buildField(
    BuildContext context,
    String key,
    Map<String, dynamic> prop,
    bool isRequired,
  ) {
    final c = context.colors;
    final rawTitle = prop['title']?.toString().trim();
    final title = (rawTitle != null && rawTitle.isNotEmpty) ? rawTitle : key;
    final label = isRequired ? '$title *' : title;
    final description = prop['description']?.toString();
    final type = prop['type']?.toString() ?? 'string';
    final enumValues = prop['enum'] is List
        ? (prop['enum'] as List).map((e) => e.toString()).toList()
        : null;

    if (enumValues != null && enumValues.isNotEmpty) {
      final current = _values[key]?.toString();
      final validValue = enumValues.contains(current) ? current : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<String>(
            initialValue: validValue,
            decoration: InputDecoration(labelText: label, helperText: description),
            items: [
              for (final opt in enumValues)
                DropdownMenuItem(value: opt, child: Text(opt)),
            ],
            onChanged: widget.enabled
                ? (v) {
                    setState(() => _values[key] = v);
                    _emit();
                  }
                : null,
          ),
        ],
      );
    }

    if (type == 'boolean') {
      final current = _values[key] == true;
      return Container(
        decoration: BoxDecoration(
          color: c.containerLow,
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          border: Border.all(color: c.border),
        ),
        child: SwitchListTile(
          value: current,
          title: Text(
            label,
            style: ShelfdTypography.sans(14, color: c.ink, weight: FontWeight.w500),
          ),
          subtitle: description != null && description.isNotEmpty
              ? Text(description, style: ShelfdTypography.sans(12, color: c.mutedInk))
              : null,
          onChanged: widget.enabled
              ? (v) {
                  setState(() => _values[key] = v);
                  _emit();
                }
              : null,
        ),
      );
    }

    if (type == 'array') {
      final ctrls = _arrayControllers.putIfAbsent(key, () => []);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: ShelfdTypography.sans(
                        13,
                        color: c.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (description != null && description.isNotEmpty)
                      Text(
                        description,
                        style: ShelfdTypography.sans(12, color: c.mutedInk),
                      ),
                  ],
                ),
              ),
              ShelfdSecondaryButton(
                label: 'Add Item',
                icon: Icons.add_rounded,
                onPressed: widget.enabled ? () => _addArrayItem(key) : null,
              ),
            ],
          ),
          if (ctrls.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space2),
            for (var i = 0; i < ctrls.length; i++) ...[
              if (i > 0) const SizedBox(height: AppTokens.space2),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: ctrls[i],
                      enabled: widget.enabled,
                      decoration: InputDecoration(
                        hintText: 'Item ${i + 1}',
                      ),
                      onChanged: (_) {
                        _values[key] = ctrls.map((ctrl) => ctrl.text).toList();
                        _emit();
                      },
                    ),
                  ),
                  const SizedBox(width: AppTokens.space2),
                  IconButton(
                    tooltip: 'Remove item ${i + 1}',
                    icon: Icon(Icons.delete_outline_rounded, color: c.errorText),
                    onPressed: widget.enabled ? () => _removeArrayItem(key, i) : null,
                  ),
                ],
              ),
            ],
          ],
        ],
      );
    }

    final isSecret = _secretKeys.contains(key);
    final isRevealed = _revealedKeys.contains(key);
    final isNumeric = type == 'integer' || type == 'number';
    final storedAndUnmodified =
        isSecret && _hadStoredSecret.contains(key) && !_modifiedSecretKeys.contains(key);

    final ctrl = _scalarControllers.putIfAbsent(key, () => TextEditingController());
    return TextField(
      controller: ctrl,
      enabled: widget.enabled,
      obscureText: isSecret && !isRevealed,
      enableSuggestions: !isSecret,
      autocorrect: !isSecret,
      keyboardType: isNumeric
          ? TextInputType.numberWithOptions(decimal: type == 'number')
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: storedAndUnmodified
            ? 'Saved (leave blank to keep)'
            : prop['placeholder']?.toString(),
        helperText: description,
        suffixIcon: isSecret
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (storedAndUnmodified || ctrl.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear secret',
                      icon: Icon(Icons.backspace_outlined, size: 18, color: c.mutedInk),
                      onPressed: widget.enabled
                          ? () {
                              ctrl.clear();
                              setState(() {
                                _modifiedSecretKeys.add(key);
                                _values[key] = '';
                              });
                              _emit();
                            }
                          : null,
                    ),
                  IconButton(
                    tooltip: isRevealed ? 'Hide secret' : 'Show secret',
                    icon: Icon(
                      isRevealed
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: c.secondaryInk,
                    ),
                    onPressed: () => setState(() {
                      if (!_revealedKeys.add(key)) _revealedKeys.remove(key);
                    }),
                  ),
                ],
              )
            : null,
      ),
      onChanged: (val) {
        if (isSecret) {
          setState(() {
            _modifiedSecretKeys.add(key);
            _values[key] = val;
          });
        } else if (type == 'integer') {
          _values[key] = int.tryParse(val.trim());
        } else if (type == 'number') {
          _values[key] = double.tryParse(val.trim());
        } else {
          _values[key] = val;
        }
        _emit();
      },
    );
  }
}
