import 'package:flutter/material.dart';

/// Keep checkout actions reachable even when a sync banner reduces the height.
class RetailCheckoutLayout extends StatelessWidget {
  const RetailCheckoutLayout({
    super.key,
    required this.details,
    required this.actions,
  });

  final Widget Function(bool compact) details;
  final Widget actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final content = details(constraints.maxHeight < 580);
      if (constraints.maxHeight < 260) {
        return SingleChildScrollView(
          primary: false,
          child: Column(children: [actions, content]),
        );
      }
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(primary: false, child: content),
          ),
          actions,
        ],
      );
    },
  );
}
