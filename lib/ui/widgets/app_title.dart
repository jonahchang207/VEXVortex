import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The browser tab title for whatever is on screen (a no-op on iOS, where
/// there is no visible title).
///
/// Flutter's own [Title] only writes when its text changes, so nested titles
/// went stale: close a detail pane or pop a pushed page and the tab kept the
/// title of the page that was gone. These titles form a stack — the newest
/// mounted one wins, and when it unmounts the one beneath is re-applied.
class AppTitle extends StatefulWidget {
  final String title;
  final Widget child;

  const AppTitle({super.key, required this.title, required this.child});

  @override
  State<AppTitle> createState() => _AppTitleState();
}

class _AppTitleState extends State<AppTitle> {
  static final List<_AppTitleState> _stack = [];

  Color _color = Colors.black;

  static void _apply(_AppTitleState s) {
    SystemChrome.setApplicationSwitcherDescription(
      ApplicationSwitcherDescription(
        label: s.widget.title,
        primaryColor: s._color.toARGB32() | 0xFF000000,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _stack.add(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _color = Theme.of(context).colorScheme.primary;
    if (_stack.isNotEmpty && identical(_stack.last, this)) _apply(this);
  }

  @override
  void didUpdateWidget(AppTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      // The shell's title changing (a tab switch, a pane closing) means the
      // shell is what the user is now looking at.
      _stack
        ..remove(this)
        ..add(this);
      _apply(this);
    }
  }

  @override
  void dispose() {
    final wasTop = _stack.isNotEmpty && identical(_stack.last, this);
    _stack.remove(this);
    if (wasTop && _stack.isNotEmpty) _apply(_stack.last);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
