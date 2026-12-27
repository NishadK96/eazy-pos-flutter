import 'package:flutter/material.dart';

/// Restore scanner focus after returning to the register, without taking
/// input from a dialog, another text editor or the cart keypad.
class BarcodeResume extends StatefulWidget {
  const BarcodeResume({
    super.key,
    required this.focus,
    required this.canResume,
    required this.child,
  });
  final FocusNode focus;
  final bool Function() canResume;
  final Widget child;

  @override
  State<BarcodeResume> createState() => _BarcodeResumeState();
}

class _BarcodeResumeState extends State<BarcodeResume>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          !widget.canResume() ||
          !widget.focus.canRequestFocus)
        return;
      final current = FocusManager.instance.primaryFocus;
      if (current == widget.focus) return;
      final editor = current?.context;
      if (editor?.widget is EditableText ||
          editor?.findAncestorWidgetOfExactType<EditableText>() != null)
        return;
      if (current != null &&
          current is! FocusScopeNode &&
          current.ancestors.every((node) => node != FocusScope.of(context)))
        return;
      widget.focus.requestFocus();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
