import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'permanent_avatar.dart';

class ImageViewer extends StatefulWidget {
  final String imageUrl;
  final String title;
  final String? subtitle;
  final String? heroTag;
  final bool isGroup;
  final VoidCallback? onEditPressed;
  final String? ownerId;
  final bool isBanner;
  final File? localFile;

  const ImageViewer({
    super.key,
    required this.imageUrl,
    required this.title,
    this.subtitle,
    this.heroTag,
    this.isGroup = false,
    this.onEditPressed,
    this.ownerId,
    this.isBanner = false,
    this.localFile,
  });

  static Future<void> open(
    BuildContext context, {
    required String imageUrl,
    required String title,
    String? subtitle,
    String? heroTag,
    bool isGroup = false,
    VoidCallback? onEditPressed,
    String? ownerId,
    bool isBanner = false,
    File? localFile,
  }) {
    HapticFeedback.lightImpact();
    return Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.black,
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) {
          return FadeTransition(
            opacity: animation,
            child: ImageViewer(
              imageUrl: imageUrl,
              title: title,
              subtitle: subtitle,
              heroTag: heroTag,
              isGroup: isGroup,
              onEditPressed: onEditPressed,
              ownerId: ownerId,
              isBanner: isBanner,
              localFile: localFile,
            ),
          );
        },
      ),
    );
  }

  @override
  State<ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<ImageViewer>
    with SingleTickerProviderStateMixin {
  final TransformationController _transformationController =
      TransformationController();
  late AnimationController _zoomAnimController;
  Animation<Matrix4>? _zoomAnimation;

  File? _resolvedLocalFile;
  bool _localFileFailed = false;
  double _verticalDragOffset = 0.0;
  bool _isZoomed = false;

  static const Color _primaryNavy = Color(0xFF0F172A);
  static const Color _brandBlue = Color(0xFF1E4C7A);
  static const Color _accentBlue = Color(0xFF2563EB);

  bool get _isBannerMode {
    if (widget.isBanner) return true;
    final sub = widget.subtitle?.trim().toLowerCase() ?? '';
    return sub.contains('banner') || sub.contains('cover');
  }

  @override
  void initState() {
    super.initState();
    _resolvedLocalFile = _resolveInitialLocalFile();

    _zoomAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_zoomAnimation != null) {
          _transformationController.value = _zoomAnimation!.value;
        }
      });

    _transformationController.addListener(() {
      final double currentScale =
          _transformationController.value.getMaxScaleOnAxis();
      final bool zoomed = currentScale > 1.05;
      if (zoomed != _isZoomed && mounted) {
        setState(() => _isZoomed = zoomed);
      }
    });
  }

  File? _resolveDirectLocalPath(String raw) {
    try {
      if (raw.startsWith('file://')) {
        final file = File.fromUri(Uri.parse(raw));
        if (file.existsSync() && file.lengthSync() > 0) return file;
      } else if (raw.startsWith('/')) {
        final file = File(raw);
        if (file.existsSync() && file.lengthSync() > 0) return file;
      }
    } catch (_) {}
    return null;
  }

  File? _resolveInitialLocalFile() {
    final providedFile = widget.localFile;
    if (providedFile != null) {
      try {
        if (providedFile.existsSync() && providedFile.lengthSync() > 0) {
          return providedFile;
        }
      } catch (_) {}
    }

    final cleanUrl = widget.imageUrl.trim();
    final directFile = _resolveDirectLocalPath(cleanUrl);
    if (directFile != null) {
      return directFile;
    }

    final cleanOwnerId = widget.ownerId?.trim() ?? '';
    if (cleanOwnerId.isNotEmpty && cleanUrl.isNotEmpty) {
      return _isBannerMode
          ? PermanentAvatarStorage.getCachedBannerSync(
              userId: cleanOwnerId,
              imageUrl: cleanUrl,
            )
          : PermanentAvatarStorage.getCachedFileSync(
              userId: cleanOwnerId,
              imageUrl: cleanUrl,
            );
    }

    return null;
  }

  @override
  void dispose() {
    _zoomAnimController.dispose();
    _transformationController.dispose();
    super.dispose();
  }

  void _handleDoubleTap(TapDownDetails details) {
    final Matrix4 currentMatrix = _transformationController.value;
    final double currentScale = currentMatrix.getMaxScaleOnAxis();

    Matrix4 targetMatrix;
    if (currentScale > 1.1) {
      targetMatrix = Matrix4.identity();
    } else {
      const double targetScale = 2.5;
      final Offset tapPosition = details.localPosition;
      targetMatrix = Matrix4.identity()
        ..translate(
          -tapPosition.dx * (targetScale - 1),
          -tapPosition.dy * (targetScale - 1),
        )
        ..scale(targetScale);
    }

    _zoomAnimation = Matrix4Tween(
      begin: currentMatrix,
      end: targetMatrix,
    ).animate(
      CurvedAnimation(parent: _zoomAnimController, curve: Curves.easeOutCubic),
    );
    _zoomAnimController.forward(from: 0);
  }

  String _getInitials(String name) {
    final cleaned = name.trim();
    if (cleaned.isEmpty) return widget.isGroup ? 'G' : 'U';
    final parts =
        cleaned.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return widget.isGroup ? 'G' : 'U';
    final first = String.fromCharCode(parts.first.runes.first).toUpperCase();
    if (parts.length == 1) return first;
    final last = String.fromCharCode(parts.last.runes.first).toUpperCase();
    return '$first$last';
  }

  Widget _buildImageContent(
    double screenWidth,
    double maxHeight,
    String cleanUrl,
    bool hasValidHttpUrl,
  ) {
    final bool bannerMode = _isBannerMode;
    final File? localFile = !_localFileFailed ? _resolvedLocalFile : null;

    Widget wrapMedia(Widget child) {
      if (bannerMode) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: screenWidth,
            maxHeight: maxHeight,
          ),
          child: SizedBox(
            width: screenWidth,
            child: child,
          ),
        );
      }
      return SizedBox(
        width: screenWidth,
        height: screenWidth,
        child: child,
      );
    }

    if (localFile != null) {
      return wrapMedia(
        Image.file(
          localFile,
          fit: bannerMode ? BoxFit.contain : BoxFit.cover,
          width: screenWidth,
          height: bannerMode ? null : screenWidth,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_localFileFailed) {
                setState(() => _localFileFailed = true);
              }
            });
            return hasValidHttpUrl
                ? _buildLoadingBox(screenWidth, bannerMode)
                : _buildFallback(screenWidth, bannerMode);
          },
        ),
      );
    }

    if (hasValidHttpUrl) {
      return wrapMedia(
        CachedNetworkImage(
          imageUrl: cleanUrl,
          fit: bannerMode ? BoxFit.contain : BoxFit.cover,
          width: screenWidth,
          height: bannerMode ? null : screenWidth,
          fadeInDuration: const Duration(milliseconds: 120),
          placeholder: (context, url) =>
              _buildLoadingBox(screenWidth, bannerMode),
          errorWidget: (context, url, error) =>
              _buildFallback(screenWidth, bannerMode),
        ),
      );
    }

    return _buildFallback(screenWidth, bannerMode);
  }

  Widget _buildLoadingBox(double screenWidth, bool bannerMode) {
    return Container(
      width: screenWidth,
      height: bannerMode ? screenWidth * (5 / 12) : screenWidth,
      color: const Color(0xFF111827),
      child: const Center(
        child: CircularProgressIndicator(
          color: Colors.white,
          strokeWidth: 2.5,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.of(context).size;
    final double screenWidth = screenSize.width;
    final double maxBannerHeight = screenSize.height * 0.72;
    final String cleanUrl = widget.imageUrl.trim();
    final bool hasValidHttpUrl =
        cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://');

    final double dragProgress =
        (_verticalDragOffset.abs() / 220.0).clamp(0.0, 1.0);
    final double bgOpacity = (1.0 - (dragProgress * 0.65)).clamp(0.35, 1.0);

    return Scaffold(
      backgroundColor: Colors.black.withOpacity(bgOpacity),
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.black.withOpacity(0.55),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_rounded,
            color: Colors.white,
            size: 24,
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title.trim().isEmpty
                  ? (widget.isGroup
                      ? 'Group Icon'
                      : (_isBannerMode ? 'Cover Banner' : 'Profile Photo'))
                  : widget.title.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
              ),
            ),
            if (widget.subtitle != null && widget.subtitle!.trim().isNotEmpty)
              Text(
                widget.subtitle!.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
          ],
        ),
        actions: [
          if (widget.onEditPressed != null)
            IconButton(
              icon: const Icon(
                Icons.edit_rounded,
                color: Colors.white,
                size: 22,
              ),
              tooltip: 'Change Photo',
              onPressed: () {
                Navigator.of(context).pop();
                widget.onEditPressed?.call();
              },
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: GestureDetector(
        onVerticalDragUpdate: _isZoomed
            ? null
            : (details) {
                setState(() {
                  _verticalDragOffset += details.delta.dy;
                });
              },
        onVerticalDragEnd: _isZoomed
            ? null
            : (details) {
                if (_verticalDragOffset.abs() > 110 ||
                    (details.primaryVelocity ?? 0).abs() > 750) {
                  Navigator.of(context).pop();
                } else {
                  setState(() {
                    _verticalDragOffset = 0.0;
                  });
                }
              },
        child: Container(
          width: double.infinity,
          height: double.infinity,
          color: Colors.transparent,
          child: Center(
            child: Transform.translate(
              offset: Offset(0, _verticalDragOffset),
              child: GestureDetector(
                onDoubleTapDown: _handleDoubleTap,
                onDoubleTap: () {},
                child: InteractiveViewer(
                  transformationController: _transformationController,
                  minScale: 1.0,
                  maxScale: 4.0,
                  clipBehavior: Clip.none,
                  child: _buildHeroWrapper(
                    child: _buildImageContent(
                      screenWidth,
                      maxBannerHeight,
                      cleanUrl,
                      hasValidHttpUrl,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroWrapper({required Widget child}) {
    if (widget.heroTag != null && widget.heroTag!.trim().isNotEmpty) {
      return Hero(
        tag: widget.heroTag!.trim(),
        child: Material(
          color: Colors.transparent,
          child: child,
        ),
      );
    }
    return child;
  }

  Widget _buildFallback(double size, bool bannerMode) {
    if (bannerMode) {
      return Container(
        width: size,
        height: size * (5 / 12),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [
              _primaryNavy,
              _brandBlue,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.panorama_outlined,
              size: 48,
              color: Colors.white70,
            ),
            SizedBox(height: 8),
            Text(
              'Cover banner unavailable',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _primaryNavy,
            _brandBlue,
            _accentBlue,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: widget.isGroup
            ? const Icon(
                Icons.groups_rounded,
                size: 110,
                color: Colors.white,
              )
            : Text(
                _getInitials(widget.title),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 96,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2.0,
                ),
              ),
      ),
    );
  }
}
