import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../utils/link_launcher.dart';

/// Parses [json] into a GenUI spec map.
///
/// Returns `null` on invalid JSON or when the decoded value is not a JSON
/// object.
Map<String, dynamic>? parseGenUiSpec(String json) {
  try {
    final dynamic decoded = jsonDecode(json);
    if (decoded is Map) {
      final Map<String, dynamic> result = <String, dynamic>{};
      decoded.forEach((dynamic key, dynamic value) {
        result[key.toString()] = value;
      });
      return result;
    }
    return null;
  } catch (_) {
    return null;
  }
}

String? _stringField(Map<String, dynamic> map, String key) =>
    _displayString(map[key]);

String? _displayString(dynamic value) {
  if (value is String) return value;
  if (value is num) return _formatNumber(value);
  if (value is bool) return value ? 'true' : 'false';
  return null;
}

num? _numField(Map<String, dynamic> map, String key) {
  final dynamic value = map[key];
  if (value is num) {
    return value;
  }
  if (value is String) {
    return num.tryParse(value);
  }
  return null;
}

Map<String, dynamic> _toStringKeyMap(dynamic value) {
  final Map<String, dynamic> result = <String, dynamic>{};
  if (value is Map) {
    value.forEach((dynamic key, dynamic entryValue) {
      result[key.toString()] = entryValue;
    });
  }
  return result;
}

List<Map<String, dynamic>> _mapList(dynamic value) {
  final List<Map<String, dynamic>> result = <Map<String, dynamic>>[];
  if (value is List) {
    for (final dynamic item in value) {
      if (item is Map) {
        result.add(_toStringKeyMap(item));
      }
    }
  }
  return result;
}

List<String> _stringList(dynamic value) {
  final List<String> result = <String>[];
  if (value is List) {
    for (final dynamic item in value) {
      final String? text = _displayString(item);
      if (text != null) {
        result.add(text);
      }
    }
  }
  return result;
}

String _formatNumber(num value) {
  if (!value.isFinite) return '$value';
  if (value == value.truncate()) {
    return '${value.toInt()}';
  }
  return '$value';
}

IconData _iconForName(String? name) {
  switch (name) {
    case 'thermostat':
      return Icons.thermostat;
    case 'water':
      return Icons.water_drop_rounded;
    case 'light':
      return Icons.lightbulb_rounded;
    case 'chart':
      return Icons.bar_chart_rounded;
    case 'money':
      return Icons.attach_money_rounded;
    case 'time':
      return Icons.schedule_rounded;
    case 'check':
      return Icons.check_rounded;
    case 'star':
      return Icons.star_rounded;
    case 'bolt':
      return Icons.bolt_rounded;
    case 'home':
      return Icons.home_rounded;
    case 'plant':
      return Icons.eco_rounded;
    case 'gauge':
      return Icons.speed_rounded;
    default:
      return Icons.insights_rounded;
  }
}

Color _deltaColor(ColorScheme scheme, String delta) {
  if (delta.startsWith('+')) {
    return scheme.primary;
  }
  if (delta.startsWith('-')) {
    return scheme.error;
  }
  return scheme.onSurfaceVariant;
}

/// Renders a GenUI spec encoded as a JSON string.
///
/// On invalid JSON or a non-object payload a compact muted fallback card is
/// shown instead of throwing.
class GenUiBlock extends StatelessWidget {
  const GenUiBlock({
    super.key,
    required this.json,
    this.onAction,
    this.onOpenUrl,
  });

  final String json;
  final ValueChanged<String>? onAction;

  /// Optional override for opening URL actions (used in tests).
  final Future<bool> Function(String? url)? onOpenUrl;

  @override
  Widget build(BuildContext context) {
    final Map<String, dynamic>? spec = parseGenUiSpec(json);
    if (spec == null) {
      return _buildFallback(context);
    }

    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final String? title = _stringField(spec, 'title');
    final String? subtitle = _stringField(spec, 'subtitle');

    final List<Widget> sectionWidgets = <Widget>[];
    final dynamic rawSections = spec['sections'];
    if (rawSections is List) {
      for (final dynamic raw in rawSections) {
        if (raw is Map) {
          final Widget? widget = _buildSection(context, _toStringKeyMap(raw));
          if (widget != null) {
            sectionWidgets.add(widget);
          }
        }
      }
    }

    final List<Widget> actionWidgets = <Widget>[];
    final Future<bool> Function(String?) openLink =
        onOpenUrl ?? (url) => openExternalLink(context, url);
    for (final Map<String, dynamic> action in _mapList(spec['actions'])) {
      final String? label = _stringField(action, 'label');
      if (label == null || label.isEmpty) {
        continue;
      }
      final String? prompt = _stringField(action, 'prompt');
      final String? explicitUrl = _stringField(action, 'url') ??
          _stringField(action, 'href') ??
          _stringField(action, 'link') ??
          _stringField(action, 'openUrl');
      final bool promptIsUrl = prompt != null &&
          RegExp(r'^https?://', caseSensitive: false).hasMatch(prompt.trim());
      final String? targetUrl = explicitUrl ?? (promptIsUrl ? prompt : null);
      final String? actionPrompt = targetUrl != null ? null : (prompt ?? label);
      final ValueChanged<String>? callback = onAction;
      final bool canPress = targetUrl != null || callback != null;
      actionWidgets.add(
        FilledButton.tonal(
          onPressed: !canPress
              ? null
              : () {
                  if (targetUrl != null) {
                    openLink(targetUrl);
                  } else if (callback != null) {
                    callback(actionPrompt ?? label);
                  }
                },
          child: Text(label),
        ),
      );
    }

    final List<Widget> children = <Widget>[];
    final bool hasHeader = (title != null && title.isNotEmpty) ||
        (subtitle != null && subtitle.isNotEmpty);
    if (hasHeader) {
      children.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.auto_awesome_rounded,
                size: 18,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (title != null && title.isNotEmpty)
                    Text(
                      title,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (sectionWidgets.isEmpty && actionWidgets.isEmpty) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: 12));
      }
      children.add(
        Text(
          'Nothing to show',
          style: textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    } else {
      for (final Widget section in sectionWidgets) {
        if (children.isNotEmpty) {
          children.add(const SizedBox(height: 12));
        }
        children.add(section);
      }
      if (actionWidgets.isNotEmpty) {
        if (children.isNotEmpty) {
          children.add(const SizedBox(height: 12));
        }
        children.add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: actionWidgets,
          ),
        );
      }
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _buildFallback(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.error_outline,
            size: 18,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Couldn\'t render this GenUI block',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildSection(BuildContext context, Map<String, dynamic> section) {
    switch (_stringField(section, 'type')) {
      case 'stats':
        return _buildStatsSection(context, section);
      case 'progress':
        return _buildProgressSection(context, section);
      case 'list':
        return _buildListSection(context, section);
      case 'chips':
        return _buildChipsSection(context, section);
      case 'callout':
        return _buildCalloutSection(context, section);
      case 'keyvalue':
        return _buildKeyValueSection(context, section);
      case 'table':
        return _buildTableSection(context, section);
      default:
        return null;
    }
  }

  Widget? _buildStatsSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<Map<String, dynamic>> filtered = _mapList(section['items'])
        .where(
          (Map<String, dynamic> item) =>
              (_stringField(item, 'label') ?? '').isNotEmpty ||
              (_stringField(item, 'value') ?? '').isNotEmpty,
        )
        .toList();
    if (filtered.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth;
        final double cardWidth = maxWidth.isFinite
            ? (maxWidth >= 200 ? (maxWidth - 8) / 2 : maxWidth)
            : 240;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: filtered.map((Map<String, dynamic> item) {
            final String label = _stringField(item, 'label') ?? '';
            final String value = _stringField(item, 'value') ?? '';
            final String? delta = _stringField(item, 'delta');
            final IconData icon = _iconForName(_stringField(item, 'icon'));
            final List<Widget> cardChildren = <Widget>[
              Row(
                children: <Widget>[
                  Icon(icon, size: 16, color: scheme.primary),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      label,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ];
            if (delta != null && delta.isNotEmpty) {
              final Color deltaColor = _deltaColor(scheme, delta);
              cardChildren.add(const SizedBox(height: 4));
              cardChildren.add(
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: deltaColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    delta,
                    style: textTheme.bodySmall?.copyWith(
                      color: deltaColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              );
            }
            return SizedBox(
              width: cardWidth,
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: cardChildren,
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }

  Widget? _buildProgressSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<Map<String, dynamic>> items = _mapList(section['items'])
        .where(
          (Map<String, dynamic> item) => _numField(item, 'value') != null,
        )
        .toList();
    if (items.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final List<Widget> children = <Widget>[];
    for (final Map<String, dynamic> item in items) {
      final num value = _numField(item, 'value') ?? 0;
      final num max = _numField(item, 'max') ?? 100;
      final String unit = _stringField(item, 'unit') ?? '';
      double fraction = max.isFinite && value.isFinite && max > 0
          ? value.toDouble() / max.toDouble()
          : 0;
      if (!fraction.isFinite) {
        fraction = 0;
      }
      if (fraction < 0) {
        fraction = 0;
      }
      if (fraction > 1) {
        fraction = 1;
      }
      final String display = unit.isEmpty
          ? '${_formatNumber(value)}/${_formatNumber(max)}'
          : '${_formatNumber(value)}/${_formatNumber(max)} $unit';
      children.add(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _stringField(item, 'label') ?? '',
                    style: textTheme.bodyMedium,
                  ),
                ),
                Text(
                  display,
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 8,
                color: scheme.primary,
                backgroundColor: scheme.primaryContainer,
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (int i = 0; i < children.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: 10),
          children[i],
        ],
      ],
    );
  }

  Widget? _buildListSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<String> items = _stringList(section['items']);
    if (items.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final String? title = _stringField(section, 'title');
    final List<Widget> children = <Widget>[];
    if (title != null && title.isNotEmpty) {
      children.add(
        Text(
          title,
          style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
      );
      children.add(const SizedBox(height: 6));
    }
    for (final String item in items) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsets.only(top: 6),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(item, style: textTheme.bodyMedium)),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget? _buildChipsSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<String> items = _stringList(section['items']);
    if (items.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: items.map((String item) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            item,
            style: textTheme.labelLarge?.copyWith(
              color: scheme.onSecondaryContainer,
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget? _buildCalloutSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final String? text = _stringField(section, 'text');
    if (text == null || text.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final String tone = _stringField(section, 'tone') ?? 'info';
    final String? title = _stringField(section, 'title');
    IconData icon;
    Color background;
    Color foreground;
    switch (tone) {
      case 'success':
        icon = Icons.check_circle;
        background = scheme.tertiaryContainer;
        foreground = scheme.onTertiaryContainer;
      case 'warning':
        icon = Icons.warning_amber;
        background = scheme.secondaryContainer;
        foreground = scheme.onSecondaryContainer;
      case 'error':
        icon = Icons.error_outline;
        background = scheme.errorContainer;
        foreground = scheme.onErrorContainer;
      default:
        icon = Icons.info_outline;
        background = scheme.primaryContainer;
        foreground = scheme.onPrimaryContainer;
    }
    final List<Widget> textChildren = <Widget>[];
    if (title != null && title.isNotEmpty) {
      textChildren.add(
        Text(
          title,
          style: textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: foreground,
          ),
        ),
      );
    }
    textChildren.add(
      Text(
        text,
        style: textTheme.bodyMedium?.copyWith(color: foreground),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: foreground),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: textChildren,
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildKeyValueSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<Map<String, dynamic>> items = _mapList(section['items'])
        .where(
          (Map<String, dynamic> item) =>
              (_stringField(item, 'key') ?? '').isNotEmpty ||
              (_stringField(item, 'value') ?? '').isNotEmpty,
        )
        .toList();
    if (items.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: items.map((Map<String, dynamic> item) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  _stringField(item, 'key') ?? '',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  _stringField(item, 'value') ?? '',
                  textAlign: TextAlign.right,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget? _buildTableSection(
    BuildContext context,
    Map<String, dynamic> section,
  ) {
    final List<String> headers = _stringList(section['headers']);
    final List<List<String>> rows = <List<String>>[];
    final dynamic rawRows = section['rows'];
    if (rawRows is List) {
      for (final dynamic row in rawRows) {
        if (row is List) {
          rows.add(_stringList(row));
        }
      }
    }
    if (headers.isEmpty && rows.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;

    Widget buildRow(List<String> cells, {required bool isHeader}) {
      final int columnCount = cells.length;
      return Row(
        children: <Widget>[
          for (int i = 0; i < columnCount; i++)
            SizedBox(
              width: 120,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  i < cells.length ? cells[i] : '',
                  style: isHeader
                      ? textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        )
                      : textTheme.bodyMedium,
                ),
              ),
            ),
        ],
      );
    }

    final List<Widget> tableChildren = <Widget>[];
    if (headers.isNotEmpty) {
      tableChildren.add(buildRow(headers, isHeader: true));
      tableChildren.add(const Divider(height: 1));
    }
    for (int i = 0; i < rows.length; i++) {
      if (i > 0) {
        tableChildren.add(const Divider(height: 1));
      }
      tableChildren.add(buildRow(rows[i], isHeader: false));
    }

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: tableChildren,
          ),
        ),
      ),
    );
  }
}
