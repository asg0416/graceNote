import 'package:flutter/material.dart';

/// A workspace change can rebuild the branch navigator. Remove its overlay
/// completely before changing role state, so it cannot flash on return.
Future<T?> showCompletedBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  bool isScrollControlled = true,
}) async {
  ModalRoute<dynamic>? sheetRoute;
  final result = await showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: isScrollControlled,
    backgroundColor: backgroundColor,
    builder: (context) {
      sheetRoute = ModalRoute.of(context);
      return builder(context);
    },
  );
  await sheetRoute?.completed;
  return result;
}
