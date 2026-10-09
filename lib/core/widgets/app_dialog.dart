import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../theme/app_theme.dart';

/// Shared modal entry point for dialogs that still use Flutter's Material
/// content widgets. The route and surface now follow the same GROO treatment
/// as Shad dialogs, while callers keep their existing result flow.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
}) async {
  ModalRoute<dynamic>? dialogRoute;
  final result = await showDialog<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    barrierDismissible: barrierDismissible,
    barrierColor: AppTheme.dialogBarrier,
    builder: (dialogContext) {
      dialogRoute = ModalRoute.of(dialogContext);
      return builder(dialogContext);
    },
  );
  // The pop result precedes the reverse transition and overlay disposal.
  await dialogRoute?.completed;
  return result;
}

/// Shad counterpart to [showAppDialog]. Keeping the same barrier treatment
/// prevents a visible change when a flow moves between Material and Shad
/// content while preserving Shad's own transition and focus behavior.
Future<T?> showAppShadDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  ShadDialogVariant variant = ShadDialogVariant.primary,
}) async {
  ModalRoute<dynamic>? dialogRoute;
  final result = await showShadDialog<T>(
    context: context,
    builder: (dialogContext) {
      dialogRoute = ModalRoute.of(dialogContext);
      return builder(dialogContext);
    },
    barrierDismissible: barrierDismissible,
    barrierColor: AppTheme.dialogBarrier,
    variant: variant,
  );
  await dialogRoute?.completed;
  return result;
}

/// Material-compatible dialog surface used for legacy flows and compact
/// confirmations. The public shape mirrors [AlertDialog] to keep migrations
/// mechanical and preserve existing button/content behavior.
class AppAlertDialog extends StatelessWidget {
  const AppAlertDialog({
    super.key,
    this.title,
    this.content,
    this.actions,
    this.scrollable = false,
    this.backgroundColor,
    this.surfaceTintColor,
    this.elevation,
    this.insetPadding,
    this.shape,
    this.alignment,
    this.clipBehavior,
    this.titlePadding,
    this.contentPadding,
    this.actionsPadding,
    this.actionsAlignment,
    this.semanticLabel,
  });

  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final bool scrollable;
  final Color? backgroundColor;
  final Color? surfaceTintColor;
  final double? elevation;
  final EdgeInsets? insetPadding;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final Clip? clipBehavior;
  final EdgeInsetsGeometry? titlePadding;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? actionsPadding;
  final MainAxisAlignment? actionsAlignment;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: title,
      content: content,
      actions: actions,
      scrollable: scrollable,
      backgroundColor: backgroundColor ?? AppTheme.background,
      surfaceTintColor: surfaceTintColor ?? Colors.transparent,
      elevation: elevation ?? 12,
      insetPadding: insetPadding ??
          const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: shape ??
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: AppTheme.border),
          ),
      alignment: alignment,
      clipBehavior: clipBehavior,
      titlePadding: titlePadding,
      contentPadding: contentPadding,
      actionsPadding: actionsPadding,
      actionsAlignment: actionsAlignment,
      semanticLabel: semanticLabel,
    );
  }
}

/// Shared surface for custom dialog layouts such as calendars or rich forms.
/// It keeps hand-built dialogs aligned with [AppAlertDialog] and ShadDialog.
class AppDialogSurface extends StatelessWidget {
  const AppDialogSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
    this.maxWidth = 520,
    this.insetPadding =
        const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double maxWidth;
  final EdgeInsets insetPadding;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.background,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      insetPadding: insetPadding,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}
