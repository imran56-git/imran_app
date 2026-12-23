import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

class PermanentAvatarStorage {
  static const String _folderName = 'fybtt_permanent_avatars';
  static const String bannerPrefix = 'banner_';

  static final Map<String, File> _memoryCache = {};
  static final Map<String, Future<File?>> _inFlight = {};
  static final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);

  static Directory? _avatarDirCache;
  static Future<Directory>? _dirInitFuture;

  static String _sanitizeOwnerId(String ownerId) {
    return ownerId.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  }

  static String _urlHash(String url) {
    final bytes = utf8.encode(url.trim());
    BigInt hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final BigInt prime = BigInt.parse('100000001b3', radix: 16);
    final BigInt mask = BigInt.parse('ffffffffffffffff', radix: 16);

    for (final byte in bytes) {
      hash = hash ^ BigInt.from(byte);
      hash = (hash * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  static bool _isValidHttpUrl(String url) {
    final clean = url.trim();
    return clean.startsWith('http://') || clean.startsWith('https://');
  }

  static String _buildCacheKey(String safeOwnerId, String cleanUrl) {
    return '${safeOwnerId}_${_urlHash(cleanUrl)}';
  }

  static RegExp _ownerKeyRegex(String safeOwnerId) {
    return RegExp('^${RegExp.escape('${safeOwnerId}_')}[0-9a-f]{16}\$');
  }

  static RegExp _ownerFileRegex(String safeOwnerId) {
    return RegExp('^${RegExp.escape('${safeOwnerId}_')}[0-9a-f]{16}\\.jpg\$');
  }

  static Future<Directory> _getAvatarDir() {
    if (_avatarDirCache != null) {
      return Future.value(_avatarDirCache!);
    }
    _dirInitFuture ??= _initAvatarDir().catchError((Object e) {
      _dirInitFuture = null;
      throw e;
    });
    return _dirInitFuture!;
  }

  static Future<Directory> _initAvatarDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final avatarDir = Directory('${docDir.path}/$_folderName');
    if (!await avatarDir.exists()) {
      await avatarDir.create(recursive: true);
    }
    _avatarDirCache = avatarDir;
    await _indexExistingFiles(avatarDir);
    return avatarDir;
  }

  static Future<void> _indexExistingFiles(Directory dir) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final fileName = entity.path.split(Platform.pathSeparator).last;
        if (fileName.endsWith('.tmp')) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }
        if (!fileName.endsWith('.jpg')) continue;

        final stat = await entity.stat();
        if (stat.size <= 0) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }

        final key = fileName.substring(0, fileName.length - 4);
        _memoryCache[key] = entity;
      }
    } catch (_) {}
  }

  static Future<void> warmUp() async {
    try {
      await _getAvatarDir();
    } catch (_) {}
  }

  static File? getCachedFileSync({
    required String userId,
    required String imageUrl,
  }) {
    final cleanUrl = imageUrl.trim();
    final safeOwner = _sanitizeOwnerId(userId);
    if (safeOwner.isEmpty || !_isValidHttpUrl(cleanUrl)) {
      return null;
    }

    final cacheKey = _buildCacheKey(safeOwner, cleanUrl);
    final memFile = _memoryCache[cacheKey];
    if (memFile != null) {
      try {
        if (memFile.existsSync() && memFile.lengthSync() > 0) {
          return memFile;
        }
      } catch (_) {}
      _memoryCache.remove(cacheKey);
    }

    final dir = _avatarDirCache;
    if (dir != null) {
      final candidate = File('${dir.path}/$cacheKey.jpg');
      try {
        if (candidate.existsSync() && candidate.lengthSync() > 0) {
          _memoryCache[cacheKey] = candidate;
          return candidate;
        }
      } catch (_) {}
    }
    return null;
  }

  static File? getCachedBannerSync({
    required String userId,
    required String imageUrl,
  }) {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return null;
    return getCachedFileSync(
      userId: '$bannerPrefix$cleanId',
      imageUrl: imageUrl,
    );
  }

  static ImageProvider? getImageProviderSync({
    required String ownerId,
    required String imageUrl,
    bool isBanner = false,
  }) {
    final cleanId = ownerId.trim();
    if (cleanId.isEmpty) return null;
    final resolvedOwnerId = (isBanner && !cleanId.startsWith(bannerPrefix))
        ? '$bannerPrefix$cleanId'
        : cleanId;
    final cached = getCachedFileSync(
      userId: resolvedOwnerId,
      imageUrl: imageUrl,
    );
    if (cached != null) return FileImage(cached);
    final cleanUrl = imageUrl.trim();
    if (_isValidHttpUrl(cleanUrl)) {
      return NetworkImage(cleanUrl);
    }
    return null;
  }

  static Future<File?> getOrDownloadAvatar({
    required String userId,
    required String imageUrl,
  }) async {
    final cleanUrl = imageUrl.trim();
    final safeOwner = _sanitizeOwnerId(userId);
    if (safeOwner.isEmpty || !_isValidHttpUrl(cleanUrl)) {
      return null;
    }

    final cacheKey = _buildCacheKey(safeOwner, cleanUrl);

    final memFile = _memoryCache[cacheKey];
    if (memFile != null) {
      try {
        if (await memFile.exists() && await memFile.length() > 0) {
          return memFile;
        }
      } catch (_) {}
      _memoryCache.remove(cacheKey);
    }

    final existingInFlight = _inFlight[cacheKey];
    if (existingInFlight != null) {
      return existingInFlight;
    }

    final future = _resolveAndDownload(
      safeOwner: safeOwner,
      cacheKey: cacheKey,
      cleanUrl: cleanUrl,
    );
    _inFlight[cacheKey] = future;

    try {
      return await future;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  static Future<File?> getOrDownloadBanner({
    required String userId,
    required String imageUrl,
  }) {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return Future.value(null);
    return getOrDownloadAvatar(
      userId: '$bannerPrefix$cleanId',
      imageUrl: imageUrl,
    );
  }

  static Future<void> precacheAvatar({
    required String userId,
    required String imageUrl,
  }) async {
    await getOrDownloadAvatar(userId: userId, imageUrl: imageUrl);
  }

  static Future<void> precacheBanner({
    required String userId,
    required String imageUrl,
  }) async {
    await getOrDownloadBanner(userId: userId, imageUrl: imageUrl);
  }

  static Future<void> _invalidateCorruptedFile({
    required String userId,
    required String imageUrl,
  }) async {
    final safeOwner = _sanitizeOwnerId(userId);
    final cleanUrl = imageUrl.trim();
    if (safeOwner.isEmpty || !_isValidHttpUrl(cleanUrl)) return;

    final cacheKey = _buildCacheKey(safeOwner, cleanUrl);
    final file = _memoryCache.remove(cacheKey);
    if (file != null) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
      return;
    }

    try {
      final dir = await _getAvatarDir();
      final candidate = File('${dir.path}/$cacheKey.jpg');
      if (await candidate.exists()) {
        await candidate.delete();
      }
    } catch (_) {}
  }

  static Future<void> clearOwnerCache(String ownerId) async {
    final safeOwner = _sanitizeOwnerId(ownerId);
    if (safeOwner.isEmpty) return;

    final keyRegex = _ownerKeyRegex(safeOwner);
    final fileRegex = _ownerFileRegex(safeOwner);
    _memoryCache.removeWhere((key, _) => keyRegex.hasMatch(key));

    try {
      final dir = await _getAvatarDir();
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final fileName = entity.path.split(Platform.pathSeparator).last;
        if (fileRegex.hasMatch(fileName)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static Future<File?> _resolveAndDownload({
    required String safeOwner,
    required String cacheKey,
    required String cleanUrl,
  }) async {
    try {
      final dir = await _getAvatarDir();
      final targetFileName = '$cacheKey.jpg';
      final targetFile = File('${dir.path}/$targetFileName');

      if (await targetFile.exists()) {
        final len = await targetFile.length();
        if (len > 0) {
          _memoryCache[cacheKey] = targetFile;
          return targetFile;
        }
        try {
          await targetFile.delete();
        } catch (_) {}
      }

      final uri = Uri.tryParse(cleanUrl);
      if (uri == null || uri.host.isEmpty) {
        return null;
      }

      final request = await _httpClient.getUrl(uri);
      final response = await request.close();

      if (response.statusCode != 200) {
        await response.drain<void>();
        debugPrint(
          'PermanentAvatarStorage HTTP ${response.statusCode} for $cleanUrl',
        );
        return null;
      }

      final mimeType =
          response.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (mimeType.isNotEmpty &&
          !mimeType.startsWith('image/') &&
          mimeType != 'application/octet-stream') {
        await response.drain<void>();
        debugPrint(
          'PermanentAvatarStorage invalid MIME ($mimeType) for $cleanUrl',
        );
        return null;
      }

      final bytesBuilder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        bytesBuilder.add(chunk);
      }
      final bytes = bytesBuilder.takeBytes();

      if (bytes.isEmpty) {
        return null;
      }

      final tempFile = File('${targetFile.path}.tmp');
      await tempFile.writeAsBytes(bytes, flush: true);
      try {
        await tempFile.rename(targetFile.path);
      } catch (_) {
        if (await targetFile.exists()) {
          await targetFile.delete();
        }
        await tempFile.rename(targetFile.path);
      }

      final keyRegex = _ownerKeyRegex(safeOwner);
      final fileRegex = _ownerFileRegex(safeOwner);
      _memoryCache.removeWhere(
        (key, _) => key != cacheKey && keyRegex.hasMatch(key),
      );

      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final fileName = entity.path.split(Platform.pathSeparator).last;
        if (fileName != targetFileName && fileRegex.hasMatch(fileName)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }

      _memoryCache[cacheKey] = targetFile;
      return targetFile;
    } catch (e) {
      debugPrint('PermanentAvatarStorage download error for $cleanUrl: $e');
    }
    return null;
  }
}

class PermanentProfileAvatar extends StatefulWidget {
  final String userId;
  final String imageUrl;
  final String fallbackName;
  final double radius;
  final List<Color> gradientColors;
  final bool isGroup;
  final File? localOverrideFile;

  const PermanentProfileAvatar({
    super.key,
    required this.userId,
    required this.imageUrl,
    required this.fallbackName,
    this.radius = 24,
    this.gradientColors = const [Color(0xFF1E4C7A), Color(0xFF2563EB)],
    this.isGroup = false,
    this.localOverrideFile,
  });

  @override
  State<PermanentProfileAvatar> createState() => _PermanentProfileAvatarState();
}

class _PermanentProfileAvatarState extends State<PermanentProfileAvatar> {
  File? _localFile;
  bool _localFileFailed = false;
  bool _networkFailed = false;

  @override
  void initState() {
    super.initState();
    _localFile = PermanentAvatarStorage.getCachedFileSync(
      userId: widget.userId,
      imageUrl: widget.imageUrl,
    );
    _resolveAvatar();
  }

  @override
  void didUpdateWidget(covariant PermanentProfileAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sourceChanged = oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.userId != widget.userId;
    final bool overrideChanged =
        oldWidget.localOverrideFile?.path != widget.localOverrideFile?.path;
    if (sourceChanged || overrideChanged) {
      _localFileFailed = false;
      _networkFailed = false;
      if (sourceChanged) {
        _localFile = PermanentAvatarStorage.getCachedFileSync(
          userId: widget.userId,
          imageUrl: widget.imageUrl,
        );
        _resolveAvatar();
      }
    }
  }

  Future<void> _resolveAvatar() async {
    final cleanUrl = widget.imageUrl.trim();
    if (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://')) {
      if (mounted && _localFile != null) {
        setState(() => _localFile = null);
      }
      return;
    }

    final reqUserId = widget.userId;
    final reqUrl = widget.imageUrl;

    final file = await PermanentAvatarStorage.getOrDownloadAvatar(
      userId: reqUserId,
      imageUrl: reqUrl,
    );

    if (!mounted ||
        widget.userId != reqUserId ||
        widget.imageUrl != reqUrl) {
      return;
    }

    if (file != null && (_localFile?.path != file.path || _localFileFailed)) {
      setState(() {
        _localFile = file;
        _localFileFailed = false;
      });
    }
  }

  String _getInitials(String fullName) {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return 'U';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  Widget _buildFallback(double diameter) {
    return Container(
      width: diameter,
      height: diameter,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: widget.gradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: widget.isGroup
          ? Icon(
              Icons.groups_rounded,
              color: Colors.white,
              size: widget.radius * 0.95,
            )
          : Text(
              _getInitials(widget.fallbackName),
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: widget.radius * 0.65,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double diameter = widget.radius * 2;
    final cleanUrl = widget.imageUrl.trim();
    final bool hasValidUrl =
        cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://');

    final File? activeFile = !_localFileFailed
        ? (widget.localOverrideFile ?? _localFile)
        : null;
    final bool usingNetwork =
        activeFile == null && hasValidUrl && !_networkFailed;

    ImageProvider? imageProvider;
    if (activeFile != null) {
      imageProvider = FileImage(activeFile);
    } else if (usingNetwork) {
      imageProvider = NetworkImage(cleanUrl);
    }

    if (imageProvider == null) {
      return _buildFallback(diameter);
    }

    return SizedBox(
      width: diameter,
      height: diameter,
      child: ClipOval(
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildFallback(diameter),
            Image(
              image: imageProvider,
              width: diameter,
              height: diameter,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) {
                if (activeFile != null) {
                  if (widget.localOverrideFile == null) {
                    PermanentAvatarStorage._invalidateCorruptedFile(
                      userId: widget.userId,
                      imageUrl: widget.imageUrl,
                    );
                  }
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_localFileFailed) {
                      setState(() {
                        if (widget.localOverrideFile == null) {
                          _localFile = null;
                        }
                        _localFileFailed = true;
                      });
                    }
                  });
                } else if (usingNetwork) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_networkFailed) {
                      setState(() {
                        _networkFailed = true;
                      });
                    }
                  });
                }
                return _buildFallback(diameter);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class PermanentCoverBanner extends StatefulWidget {
  final String userId;
  final String imageUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final List<Color> gradientColors;
  final Widget? placeholder;
  final File? localOverrideFile;

  const PermanentCoverBanner({
    super.key,
    required this.userId,
    required this.imageUrl,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.gradientColors = const [Color(0xFF0F2942), Color(0xFF1E4C7A)],
    this.placeholder,
    this.localOverrideFile,
  });

  @override
  State<PermanentCoverBanner> createState() => _PermanentCoverBannerState();
}

class _PermanentCoverBannerState extends State<PermanentCoverBanner> {
  File? _localFile;
  bool _localFileFailed = false;
  bool _networkFailed = false;

  @override
  void initState() {
    super.initState();
    _localFile = PermanentAvatarStorage.getCachedBannerSync(
      userId: widget.userId,
      imageUrl: widget.imageUrl,
    );
    _resolveBanner();
  }

  @override
  void didUpdateWidget(covariant PermanentCoverBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sourceChanged = oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.userId != widget.userId;
    final bool overrideChanged =
        oldWidget.localOverrideFile?.path != widget.localOverrideFile?.path;
    if (sourceChanged || overrideChanged) {
      _localFileFailed = false;
      _networkFailed = false;
      if (sourceChanged) {
        _localFile = PermanentAvatarStorage.getCachedBannerSync(
          userId: widget.userId,
          imageUrl: widget.imageUrl,
        );
        _resolveBanner();
      }
    }
  }

  Future<void> _resolveBanner() async {
    final cleanUrl = widget.imageUrl.trim();
    if (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://')) {
      if (mounted && _localFile != null) {
        setState(() => _localFile = null);
      }
      return;
    }

    final reqUserId = widget.userId;
    final reqUrl = widget.imageUrl;

    final file = await PermanentAvatarStorage.getOrDownloadBanner(
      userId: reqUserId,
      imageUrl: reqUrl,
    );

    if (!mounted ||
        widget.userId != reqUserId ||
        widget.imageUrl != reqUrl) {
      return;
    }

    if (file != null && (_localFile?.path != file.path || _localFileFailed)) {
      setState(() {
        _localFile = file;
        _localFileFailed = false;
      });
    }
  }

  Widget _buildPlaceholder() {
    if (widget.placeholder != null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: widget.placeholder,
      );
    }
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: widget.gradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cleanUrl = widget.imageUrl.trim();
    final bool hasValidUrl =
        cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://');
    final File? activeFile = !_localFileFailed
        ? (widget.localOverrideFile ?? _localFile)
        : null;
    final bool usingNetwork =
        activeFile == null && hasValidUrl && !_networkFailed;

    ImageProvider? imageProvider;
    if (activeFile != null) {
      imageProvider = FileImage(activeFile);
    } else if (usingNetwork) {
      imageProvider = NetworkImage(cleanUrl);
    }

    final Widget content = imageProvider == null
        ? _buildPlaceholder()
        : SizedBox(
            width: widget.width,
            height: widget.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildPlaceholder(),
                Image(
                  image: imageProvider,
                  width: widget.width,
                  height: widget.height,
                  fit: widget.fit,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stackTrace) {
                    if (activeFile != null) {
                      if (widget.localOverrideFile == null) {
                        PermanentAvatarStorage._invalidateCorruptedFile(
                          userId:
                              '${PermanentAvatarStorage.bannerPrefix}${widget.userId.trim()}',
                          imageUrl: widget.imageUrl,
                        );
                      }
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && !_localFileFailed) {
                          setState(() {
                            if (widget.localOverrideFile == null) {
                              _localFile = null;
                            }
                            _localFileFailed = true;
                          });
                        }
                      });
                    } else if (usingNetwork) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && !_networkFailed) {
                          setState(() {
                            _networkFailed = true;
                          });
                        }
                      });
                    }
                    return _buildPlaceholder();
                  },
                ),
              ],
            ),
          );

    if (widget.borderRadius != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius!,
        child: content,
      );
    }
    return content;
  }
}
