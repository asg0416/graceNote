import 'package:flutter/material.dart';

/// The shared person avatar used throughout the app.
///
/// A supplied photo always wins. Empty URLs, loading errors, and decode
/// failures fall back to the GROO character so a person avatar never turns
/// into a broken-image state.
class GrooAvatar extends StatelessWidget {
  const GrooAvatar({
    super.key,
    this.imageUrl,
    this.radius = 20,
    this.backgroundColor,
    this.fit = BoxFit.cover,
    this.imageProvider,
  });

  static const String defaultAsset = 'assets/brand/groo-app-192.png';

  final String? imageUrl;
  final double radius;
  final Color? backgroundColor;
  final BoxFit fit;

  /// Optional provider injection keeps the widget easy to exercise without
  /// making production callers construct a provider themselves.
  final ImageProvider<Object>? imageProvider;

  @override
  Widget build(BuildContext context) {
    final size = radius * 2;
    final normalizedUrl = imageUrl?.trim();
    final provider = imageProvider ??
        (normalizedUrl == null || normalizedUrl.isEmpty
            ? null
            : NetworkImage(normalizedUrl));

    return SizedBox(
      width: size,
      height: size,
      child: ClipOval(
        child: ColoredBox(
          color: backgroundColor ?? Colors.transparent,
          child: provider == null
              ? _fallback(size)
              : Image(
                  image: provider,
                  width: size,
                  height: size,
                  fit: fit,
                  loadingBuilder: (context, child, loadingProgress) {
                    if (loadingProgress == null) return child;
                    return _fallback(size);
                  },
                  errorBuilder: (context, error, stackTrace) => _fallback(size),
                ),
        ),
      ),
    );
  }

  Widget _fallback(double size) => Image.asset(
        defaultAsset,
        width: size,
        height: size,
        fit: BoxFit.cover,
      );
}
