import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Desktop navigation keeps each opened section mounted, with its own focus
/// and scroll state. Unvisited sections do not start work in the background.
class WorkspaceFrame extends StatefulWidget {
  const WorkspaceFrame({
    super.key,
    required this.sections,
    required this.selected,
    required this.onSelect,
    required this.sectionBuilder,
    required this.office,
    required this.onSearch,
    required this.onNotifications,
    required this.onToggleTheme,
    required this.onAdd,
    required this.status,
    this.drawer,
  });

  final List<String> sections;
  final int selected;
  final ValueChanged<int> onSelect;
  final IndexedWidgetBuilder sectionBuilder;
  final String office;
  final VoidCallback onSearch;
  final VoidCallback onNotifications;
  final VoidCallback onToggleTheme;
  final VoidCallback onAdd;
  final Widget status;
  final Widget? drawer;

  @override
  State<WorkspaceFrame> createState() => _WorkspaceFrameState();
}

class _WorkspaceFrameState extends State<WorkspaceFrame> {
  final Set<int> _visited = {};

  @override
  Widget build(BuildContext context) {
    _visited.add(widget.selected);
    final colors = Theme.of(context).colorScheme;
    const digits = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
    ];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            widget.onSearch,
        for (var i = 0; i < widget.sections.length; i++)
          SingleActivator(digits[i], control: true): () => widget.onSelect(i),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          drawer: widget.drawer,
          body: SafeArea(
            child: Column(
              children: [
                Material(
                  color: colors.surface,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Icon(Icons.hub_outlined, color: colors.primary),
                        const SizedBox(width: 8),
                        const Text('MILANO',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(widget.office,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                        IconButton(
                          tooltip: 'بحث وأوامر (Ctrl+K)',
                          onPressed: widget.onSearch,
                          icon: const Icon(Icons.search),
                        ),
                        IconButton(
                          tooltip: 'الإشعارات',
                          onPressed: widget.onNotifications,
                          icon: const Icon(Icons.notifications_outlined),
                        ),
                        IconButton(
                          tooltip: 'تبديل الوضع الليلي والنهاري',
                          onPressed: widget.onToggleTheme,
                          icon: const Icon(Icons.brightness_6_outlined),
                        ),
                        IconButton(
                          tooltip: 'إضافة حركة أو إجراء',
                          onPressed: widget.onAdd,
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.sections.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 4),
                    itemBuilder: (context, index) => TextButton(
                      onPressed: () => widget.onSelect(index),
                      style: TextButton.styleFrom(
                        backgroundColor: index == widget.selected
                            ? colors.secondaryContainer
                            : null,
                        foregroundColor: index == widget.selected
                            ? colors.onSecondaryContainer
                            : colors.onSurface,
                      ),
                      child: Semantics(
                        selected: index == widget.selected,
                        child: Text(widget.sections[index]),
                      ),
                    ),
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: IndexedStack(
                    index: widget.selected,
                    children: [
                      for (var index = 0;
                          index < widget.sections.length;
                          index++)
                        TickerMode(
                          enabled: index == widget.selected,
                          child: ExcludeFocus(
                            excluding: index != widget.selected,
                            child: _visited.contains(index)
                                ? widget.sectionBuilder(context, index)
                                : const SizedBox.shrink(),
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                widget.status,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
