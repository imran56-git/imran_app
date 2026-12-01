import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/message_model.dart';
import '../screens/media_preview_editor_screen.dart';
import '../services/chat_service.dart';
import 'media_shortcut_tray.dart';

class ChatInputBar extends StatefulWidget {
  final String chatRoomId;
  final String senderId;
  final String receiverId;
  final Function(bool) onTypingChanged;
  final String? replyToMessageId;
  final String? replyToText;
  final VoidCallback? onCancelReply;
  final bool isMutedByTeacher;
  final String? disabledReasonText;
  final String initialMessageCategory;
  final String senderName;
  final String senderRole;
  final ValueNotifier<List<File>>? externalMediaNotifier;
  final void Function(MessageModel pendingMessage)? onOptimisticMessageAdded;
  final void Function(String pendingMessageId, {bool failed})?
      onOptimisticMessageResolved;
  final Future<void> Function(
          List<File> files, String? caption, String category)?
      onCustomSendImages;
  final Future<void> Function(File file, String? caption, String category)?
      onCustomSendVideo;
  final Future<void> Function(File file, String fileName, String category)?
      onCustomSendDocument;
  final Future<void> Function(File file)? onCustomSendAudio;

  const ChatInputBar({
    super.key,
    required this.chatRoomId,
    required this.senderId,
    required this.receiverId,
    required this.onTypingChanged,
    this.replyToMessageId,
    this.replyToText,
    this.onCancelReply,
    this.isMutedByTeacher = false,
    this.disabledReasonText,
    this.initialMessageCategory = 'general',
    this.senderName = '',
    this.senderRole = 'student',
    this.externalMediaNotifier,
    this.onOptimisticMessageAdded,
    this.onOptimisticMessageResolved,
    this.onCustomSendImages,
    this.onCustomSendVideo,
    this.onCustomSendDocument,
    this.onCustomSendAudio,
  });

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ChatService _chatService = ChatService();
  final ImagePicker _imagePicker = ImagePicker();

  FlutterSoundRecorder? _audioRecorder;
  bool _isRecorderInitialized = false;
  String? _activeRecordingPath;

  bool _isTyping = false;
  bool _isUploading = false;
  bool _showEmojiPanel = false;
  bool _isRecordingVoice = false;
  int _recordingSeconds = 0;
  Timer? _recordingTimer;

  final List<TrayMediaItem> _trayItems = [];

  String _attachmentCategory = 'general';
  String? _failedMessageText;
  String? _failedReplyId;
  String? _failedReplyText;

  static const Color _primaryNavy = Color(0xFF0F172A);
  static const Color _brandBlue = Color(0xFF1E4C7A);
  static const Color _accentBlue = Color(0xFF2563EB);

  static const List<String> _commonEmojis = [
    '😀', '😂', '😊', '😍', '🤔', '😎', '😢', '😭',
    '👍', '👎', '👏', '🙏', '🔥', '🎉', '❤️', '💯',
    '📚', '✏️', '📝', '🎓', '✅', '❌', '⭐', '💡',
    '📌', '📢', '🏆', '🤝', '🙋‍♂️', '🙋‍♀️', '⏰', '🚀',
  ];

  static const List<Map<String, String>> _quickStickers = [
    {'emoji': '📚✨', 'label': 'Study Hard!'},
    {'emoji': '✅👍', 'label': 'Well Done!'},
    {'emoji': '❓🙋', 'label': 'I have a doubt'},
    {'emoji': '📝⏰', 'label': 'Homework Due'},
    {'emoji': '🎯🏆', 'label': 'Keep Going!'},
    {'emoji': '🙏📘', 'label': 'Thank You Sir'},
  ];

  String get _effectiveChatRoomId {
    final direct = widget.chatRoomId.trim();
    if (direct.isNotEmpty) {
      return direct;
    }
    return '${widget.receiverId}_${widget.senderId}';
  }

  bool get _canSend =>
      _isTyping || _trayItems.isNotEmpty || _controller.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _attachmentCategory = widget.initialMessageCategory;
    _controller.addListener(_onTextChanged);
    _focusNode.addListener(() {
      if (_focusNode.hasFocus && _showEmojiPanel && mounted) {
        setState(() => _showEmojiPanel = false);
      }
    });
    widget.externalMediaNotifier?.addListener(_onExternalMediaReceived);
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialMessageCategory != widget.initialMessageCategory) {
      _attachmentCategory = widget.initialMessageCategory;
    }
    if (oldWidget.externalMediaNotifier != widget.externalMediaNotifier) {
      oldWidget.externalMediaNotifier?.removeListener(_onExternalMediaReceived);
      widget.externalMediaNotifier?.addListener(_onExternalMediaReceived);
    }
  }

  void _onExternalMediaReceived() {
    final files = widget.externalMediaNotifier?.value;
    if (files == null || files.isEmpty || !mounted) return;

    final List<File> incoming = List<File>.from(files);
    widget.externalMediaNotifier!.value = const <File>[];

    if (incoming.length == 1 && _trayItems.isEmpty) {
      _openSinglePhotoPreview(incoming.first);
      return;
    }

    setState(() {
      for (final file in incoming) {
        final name = file.path.split(Platform.pathSeparator).last;
        _trayItems.add(
          TrayMediaItem(
            id: '${DateTime.now().microsecondsSinceEpoch}_${file.path.hashCode}',
            file: file,
            isImage: true,
            fileName: name,
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    widget.externalMediaNotifier?.removeListener(_onExternalMediaReceived);
    _recordingTimer?.cancel();
    if (_audioRecorder != null) {
      if (_audioRecorder!.isRecording) {
        _audioRecorder!.stopRecorder();
      }
      _audioRecorder!.closeRecorder();
      _audioRecorder = null;
    }
    if (_isTyping) {
      _chatService.updateTypingStatus(
          _effectiveChatRoomId, widget.senderId, false);
    }
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final bool typing = _controller.text.trim().isNotEmpty;
    if (_isTyping != typing) {
      if (mounted) {
        setState(() => _isTyping = typing);
      }
      widget.onTypingChanged(_isTyping);
      _chatService.updateTypingStatus(
          _effectiveChatRoomId, widget.senderId, _isTyping);
    }
  }

  void _toggleEmojiPanel() {
    if (widget.isMutedByTeacher) return;
    HapticFeedback.lightImpact();
    if (_showEmojiPanel) {
      setState(() => _showEmojiPanel = false);
      _focusNode.requestFocus();
    } else {
      FocusScope.of(context).unfocus();
      setState(() => _showEmojiPanel = true);
    }
  }

  void _insertEmoji(String emoji) {
    HapticFeedback.selectionClick();
    final text = _controller.text;
    final selection = _controller.selection;
    final int start = selection.start >= 0 ? selection.start : text.length;
    final int end = selection.end >= 0 ? selection.end : text.length;
    final String newText = text.replaceRange(start, end, emoji);
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
  }

  Future<void> _sendQuickSticker(String stickerText) async {
    if (widget.isMutedByTeacher) return;
    HapticFeedback.lightImpact();
    setState(() => _showEmojiPanel = false);
    try {
      await _chatService.sendMessage(
        chatId: _effectiveChatRoomId,
        senderId: widget.senderId,
        receiverId: widget.receiverId,
        message: stickerText,
        type: 'text',
        replyToMessageId: widget.replyToMessageId,
        replyToText: widget.replyToText,
        clientMessageId:
            '${widget.senderId}_${DateTime.now().millisecondsSinceEpoch}',
      );
      if (widget.onCancelReply != null) {
        widget.onCancelReply!();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to send sticker: $e')),
        );
      }
    }
  }

  MessageModel _createOptimisticMessage({
    required String type,
    required String content,
    String? caption,
    List<String>? mediaUrls,
    Map<String, dynamic>? mediaMetaData,
  }) {
    final String nowStamp =
        '${DateTime.now().microsecondsSinceEpoch}_${widget.senderId}';
    return MessageModel(
      messageId: 'pending_$nowStamp',
      senderId: widget.senderId,
      receiverId: widget.receiverId,
      content: content,
      timestamp: DateTime.now(),
      type: type,
      status: 'sending',
      isDeletedForEveryone: false,
      deletedForUsers: const <String>[],
      starredBy: const <String>[],
      reactions: const <String, String>{},
      replyToMessageId: widget.replyToMessageId,
      replyText: widget.replyToText,
      mediaMetaData: {
        ...?mediaMetaData,
        'isUploading': true,
      },
      mediaUrls: mediaUrls,
      caption: caption,
      senderName: widget.senderName,
      senderRole: widget.senderRole,
      messageCategory: _attachmentCategory,
      deliveredTo: [widget.senderId],
      readBy: [widget.senderId],
      clientMessageId: nowStamp,
      isSyncedWithServer: false,
    );
  }

  Future<void> _openSinglePhotoPreview(File singleFile) async {
    if (!mounted) return;
    final MediaEditorResult? result = await Navigator.push<MediaEditorResult>(
      context,
      MaterialPageRoute(
        builder: (_) => MediaPreviewEditorScreen(file: singleFile),
      ),
    );
    if (result != null) {
      await _sendImagesOptimistically(
        files: [result.file],
        caption: result.caption,
      );
    }
  }

  Future<void> _sendImagesOptimistically({
    required List<File> files,
    required String caption,
  }) async {
    if (files.isEmpty) return;

    final String cleanCaption = caption.trim();
    final List<String> localPaths = files.map((f) => f.path).toList();
    final MessageModel pendingMsg = _createOptimisticMessage(
      type: files.length > 1 ? 'album' : 'image',
      content: cleanCaption.isNotEmpty ? cleanCaption : localPaths.first,
      caption: cleanCaption.isNotEmpty ? cleanCaption : null,
      mediaUrls: localPaths,
      mediaMetaData: {
        'localFilePath': localPaths.first,
        'localFilePaths': localPaths,
        'imageUrls': localPaths,
        'count': localPaths.length,
      },
    );

    widget.onOptimisticMessageAdded?.call(pendingMsg);
    if (widget.onCancelReply != null) {
      widget.onCancelReply!();
    }

    if (mounted) setState(() => _isUploading = true);
    try {
      if (widget.onCustomSendImages != null) {
        await widget.onCustomSendImages!(
          files,
          cleanCaption.isNotEmpty ? cleanCaption : null,
          _attachmentCategory,
        );
      } else {
        await _chatService.sendMediaAlbum(
          chatRoomId: _effectiveChatRoomId,
          senderId: widget.senderId,
          receiverId: widget.receiverId,
          files: files,
          caption: cleanCaption.isNotEmpty ? cleanCaption : null,
          messageCategory: _attachmentCategory,
        );
      }
      widget.onOptimisticMessageResolved?.call(pendingMsg.messageId, failed: false);
    } catch (e) {
      widget.onOptimisticMessageResolved?.call(pendingMsg.messageId, failed: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to send photos: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _sendAudioOptimistically(File file) async {
    final MessageModel pendingMsg = _createOptimisticMessage(
      type: 'audio',
      content: file.path,
      mediaMetaData: {
        'localFilePath': file.path,
      },
    );

    widget.onOptimisticMessageAdded?.call(pendingMsg);
    if (widget.onCancelReply != null) {
      widget.onCancelReply!();
    }

    if (mounted) setState(() => _isUploading = true);
    try {
      if (widget.onCustomSendAudio != null) {
        await widget.onCustomSendAudio!(file);
      } else {
        await _chatService.sendAudioFile(
          chatRoomId: _effectiveChatRoomId,
          senderId: widget.senderId,
          receiverId: widget.receiverId,
          file: file,
        );
      }
      widget.onOptimisticMessageResolved?.call(pendingMsg.messageId, failed: false);
    } catch (e) {
      widget.onOptimisticMessageResolved?.call(pendingMsg.messageId, failed: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to send voice note: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _showAttachmentBottomSheet() {
    if (widget.isMutedByTeacher) return;
    HapticFeedback.mediumImpact();

    final bool isGroupChat = widget.receiverId == 'group';
    final List<Map<String, String>> groupCategories = [
      {'key': 'general', 'label': 'General'},
      {'key': 'study_material', 'label': 'Study Material'},
      {'key': 'homework', 'label': 'Homework'},
      {'key': 'assignment', 'label': 'Assignment'},
      {'key': 'announcement', 'label': 'Announcement'},
    ];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: _primaryNavy.withOpacity(0.12),
                    blurRadius: 20,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    "Send Attachment",
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: _brandBlue,
                    ),
                  ),
                  if (isGroupChat) ...[
                    const SizedBox(height: 12),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: groupCategories.map((cat) {
                          final bool isSel =
                              _attachmentCategory == cat['key'];
                          return Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(
                                cat['label']!,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: isSel,
                              selectedColor: _brandBlue.withOpacity(0.15),
                              labelStyle: TextStyle(
                                color: isSel ? _brandBlue : Colors.black87,
                                fontWeight:
                                    isSel ? FontWeight.bold : FontWeight.normal,
                              ),
                              onSelected: (_) {
                                setSheetState(() {
                                  _attachmentCategory = cat['key']!;
                                });
                                setState(() {
                                  _attachmentCategory = cat['key']!;
                                });
                              },
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    children: [
                      _attachmentTile(Icons.photo_library_rounded, "Gallery",
                          Colors.purple, 'gallery'),
                      _attachmentTile(Icons.camera_alt_rounded, "Camera",
                          Colors.pink, 'camera'),
                      _attachmentTile(Icons.description_rounded,
                          "PDF / Document", Colors.blue, 'document'),
                      _attachmentTile(Icons.audiotrack_rounded, "Audio File",
                          Colors.orange, 'audio'),
                      _attachmentTile(Icons.video_library_rounded, "Video",
                          Colors.red, 'video'),
                      _attachmentTile(Icons.location_on_rounded, "Location",
                          Colors.teal, 'location'),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _attachmentTile(
      IconData icon, String label, Color color, String type) {
    return InkWell(
      onTap: () async {
        Navigator.pop(context);
        await _handleAttachmentPick(type);
      },
      borderRadius: BorderRadius.circular(16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: color.withOpacity(0.12),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleAttachmentPick(String type) async {
    try {
      if (type == 'gallery') {
        final List<XFile> images =
            await _imagePicker.pickMultiImage(imageQuality: 80);
        if (images.isEmpty) return;

        if (images.length == 1 && _trayItems.isEmpty) {
          await _openSinglePhotoPreview(File(images.first.path));
        } else {
          if (!mounted) return;
          setState(() {
            for (final xFile in images) {
              final file = File(xFile.path);
              final name = xFile.name.isNotEmpty
                  ? xFile.name
                  : file.path.split(Platform.pathSeparator).last;
              _trayItems.add(
                TrayMediaItem(
                  id: '${DateTime.now().microsecondsSinceEpoch}_${file.path.hashCode}',
                  file: file,
                  isImage: true,
                  fileName: name,
                ),
              );
            }
          });
          _focusNode.requestFocus();
        }
      } else if (type == 'camera') {
        final XFile? image = await _imagePicker.pickImage(
          source: ImageSource.camera,
          imageQuality: 80,
        );
        if (image == null || image.path.isEmpty) return;
        await _openSinglePhotoPreview(File(image.path));
      } else if (type == 'document') {
        final FilePickerResult? result = await FilePicker.platform.pickFiles(
          allowMultiple: true,
          type: FileType.custom,
          allowedExtensions: [
            'pdf',
            'doc',
            'docx',
            'ppt',
            'pptx',
            'xls',
            'xlsx',
            'txt',
            'zip'
          ],
        );
        if (result == null || result.files.isEmpty) return;
        final validFiles = result.files
            .where((f) => f.path != null && f.path!.isNotEmpty)
            .toList();
        if (validFiles.isEmpty) return;

        if (validFiles.length == 1 && _trayItems.isEmpty) {
          final single = validFiles.first;
          final singleFile = File(single.path!);
          if (!mounted) return;
          final MediaEditorResult? editResult =
              await Navigator.push<MediaEditorResult>(
            context,
            MaterialPageRoute(
              builder: (_) => MediaPreviewEditorScreen(file: singleFile),
            ),
          );
          if (editResult != null) {
            await _sendSingleProcessedDocument(
              file: editResult.file,
              fileName: single.name,
              caption: editResult.caption,
            );
          }
        } else {
          setState(() {
            for (final f in validFiles) {
              _trayItems.add(
                TrayMediaItem(
                  id: '${DateTime.now().microsecondsSinceEpoch}_${f.name}',
                  file: File(f.path!),
                  isImage: false,
                  fileName: f.name,
                ),
              );
            }
          });
        }
      } else if (type == 'video') {
        final XFile? video =
            await _imagePicker.pickVideo(source: ImageSource.gallery);
        if (video != null && video.path.isNotEmpty) {
          final singleFile = File(video.path);
          if (!mounted) return;
          final MediaEditorResult? result =
              await Navigator.push<MediaEditorResult>(
            context,
            MaterialPageRoute(
              builder: (_) => MediaPreviewEditorScreen(
                file: singleFile,
                isVideo: true,
              ),
            ),
          );
          if (result != null) {
            final pendingMsg = _createOptimisticMessage(
              type: 'video',
              content: result.file.path,
              caption: result.caption.trim().isNotEmpty
                  ? result.caption.trim()
                  : null,
              mediaMetaData: {'localFilePath': result.file.path},
            );
            widget.onOptimisticMessageAdded?.call(pendingMsg);
            if (mounted) setState(() => _isUploading = true);
            try {
              if (widget.onCustomSendVideo != null) {
                await widget.onCustomSendVideo!(
                  result.file,
                  result.caption.trim().isNotEmpty
                      ? result.caption.trim()
                      : null,
                  _attachmentCategory,
                );
              } else {
                await _chatService.sendVideoFile(
                  chatRoomId: _effectiveChatRoomId,
                  senderId: widget.senderId,
                  receiverId: widget.receiverId,
                  file: result.file,
                  caption: result.caption,
                  messageCategory: _attachmentCategory,
                );
              }
              widget.onOptimisticMessageResolved
                  ?.call(pendingMsg.messageId, failed: false);
            } catch (e) {
              widget.onOptimisticMessageResolved
                  ?.call(pendingMsg.messageId, failed: true);
              rethrow;
            }
          }
        }
      } else if (type == 'audio') {
        final FilePickerResult? result =
            await FilePicker.platform.pickFiles(type: FileType.audio);
        if (result != null &&
            result.files.isNotEmpty &&
            result.files.single.path != null &&
            result.files.single.path!.isNotEmpty) {
          await _sendAudioOptimistically(File(result.files.single.path!));
        }
      } else if (type == 'location') {
        await _chatService.sendLocation(
          _effectiveChatRoomId,
          widget.senderId,
          widget.receiverId,
          22.5726,
          88.3639,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to process attachment: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  Future<void> _sendSingleProcessedDocument({
    required File file,
    required String fileName,
    required String caption,
  }) async {
    final pendingMsg = _createOptimisticMessage(
      type: 'document',
      content: file.path,
      mediaMetaData: {
        'fileName': fileName,
        'localFilePath': file.path,
      },
    );
    widget.onOptimisticMessageAdded?.call(pendingMsg);
    if (mounted) setState(() => _isUploading = true);
    try {
      if (widget.onCustomSendDocument != null) {
        await widget.onCustomSendDocument!(
            file, fileName, _attachmentCategory);
      } else {
        await _chatService.sendDocumentFile(
          chatRoomId: _effectiveChatRoomId,
          senderId: widget.senderId,
          receiverId: widget.receiverId,
          file: file,
          fileName: fileName,
          messageCategory: _attachmentCategory,
        );
      }
      widget.onOptimisticMessageResolved
          ?.call(pendingMsg.messageId, failed: false);

      if (caption.trim().isNotEmpty) {
        await _chatService.sendMessage(
          chatId: _effectiveChatRoomId,
          senderId: widget.senderId,
          receiverId: widget.receiverId,
          message: caption.trim(),
          type: 'text',
          messageCategory: _attachmentCategory,
        );
      }
    } catch (e) {
      widget.onOptimisticMessageResolved
          ?.call(pendingMsg.messageId, failed: true);
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _removeInlineTrayItem(int index) {
    if (index < 0 || index >= _trayItems.length) return;
    HapticFeedback.lightImpact();
    setState(() {
      _trayItems.removeAt(index);
    });
  }

  void _clearAllTrayItems() {
    HapticFeedback.lightImpact();
    setState(() {
      _trayItems.clear();
    });
  }

  Future<void> _sendTrayItemsWithCaption(String captionText) async {
    final List<TrayMediaItem> itemsToSend = List<TrayMediaItem>.from(_trayItems);
    if (itemsToSend.isEmpty) return;

    setState(() {
      _trayItems.clear();
    });

    final List<TrayMediaItem> imageItems =
        itemsToSend.where((i) => i.isImage).toList();
    final List<TrayMediaItem> nonImageItems =
        itemsToSend.where((i) => !i.isImage).toList();

    if (imageItems.isNotEmpty) {
      final List<File> files = imageItems.map((i) => i.file).toList();
      await _sendImagesOptimistically(
        files: files,
        caption: captionText,
      );
    }

    for (int i = 0; i < nonImageItems.length; i++) {
      final item = nonImageItems[i];
      await _sendSingleProcessedDocument(
        file: item.file,
        fileName: item.fileName,
        caption: (imageItems.isEmpty && i == nonImageItems.length - 1)
            ? captionText
            : '',
      );
    }
  }

  Future<void> _handleSend() async {
    if (widget.isMutedByTeacher) return;

    final String text = _controller.text.trim();
    final bool hasTray = _trayItems.isNotEmpty;
    if (!hasTray && text.isEmpty) return;

    HapticFeedback.lightImpact();
    final String? currentReplyId = widget.replyToMessageId;
    final String? currentReplyText = widget.replyToText;

    _controller.clear();
    if (mounted) {
      setState(() {
        _isTyping = false;
        _failedMessageText = null;
      });
    }
    widget.onTypingChanged(false);
    _chatService.updateTypingStatus(
        _effectiveChatRoomId, widget.senderId, false);

    if (hasTray) {
      await _sendTrayItemsWithCaption(text);
      return;
    }

    if (widget.onCancelReply != null) {
      widget.onCancelReply!();
    }

    final String clientMsgId =
        '${widget.senderId}_${DateTime.now().millisecondsSinceEpoch}';

    try {
      await _chatService.sendMessage(
        chatId: _effectiveChatRoomId,
        senderId: widget.senderId,
        receiverId: widget.receiverId,
        message: text,
        type: 'text',
        replyToMessageId: currentReplyId,
        replyToText: currentReplyText,
        messageCategory: widget.initialMessageCategory,
        clientMessageId: clientMsgId,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _failedMessageText = text;
          _failedReplyId = currentReplyId;
          _failedReplyText = currentReplyText;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Network error. Tap Retry to resend: $e')),
        );
      }
    }
  }

  Future<void> _retryFailedMessage() async {
    final String? textToRetry = _failedMessageText;
    if (textToRetry == null || textToRetry.isEmpty) return;

    setState(() => _failedMessageText = null);
    try {
      await _chatService.sendMessage(
        chatId: _effectiveChatRoomId,
        senderId: widget.senderId,
        receiverId: widget.receiverId,
        message: textToRetry,
        type: 'text',
        replyToMessageId: _failedReplyId,
        replyToText: _failedReplyText,
        messageCategory: widget.initialMessageCategory,
        clientMessageId:
            '${widget.senderId}_${DateTime.now().millisecondsSinceEpoch}',
      );
    } catch (e) {
      if (mounted) {
        setState(() => _failedMessageText = textToRetry);
      }
    }
  }

  Future<void> _startVoiceNoteSession() async {
    if (widget.isMutedByTeacher || _isRecordingVoice) return;

    final status = await Permission.microphone.request();
    if (!status.isGranted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Microphone permission is required to record voice notes'),
          ),
        );
      }
      return;
    }

    try {
      _audioRecorder ??= FlutterSoundRecorder();
      if (!_isRecorderInitialized) {
        await _audioRecorder!.openRecorder();
        _isRecorderInitialized = true;
      }

      final tempDir = await getTemporaryDirectory();
      final String outputPath =
          '${tempDir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.aac';

      await _audioRecorder!.startRecorder(
        toFile: outputPath,
        codec: Codec.aacADTS,
      );

      HapticFeedback.heavyImpact();
      _recordingTimer?.cancel();
      if (mounted) {
        setState(() {
          _isRecordingVoice = true;
          _recordingSeconds = 0;
          _activeRecordingPath = outputPath;
        });
      }
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() => _recordingSeconds++);
        }
      });
    } catch (e) {
      _recordingTimer?.cancel();
      if (mounted) {
        setState(() {
          _isRecordingVoice = false;
          _recordingSeconds = 0;
          _activeRecordingPath = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to start audio recording: $e')),
        );
      }
    }
  }

  Future<void> _cancelVoiceNoteSession() async {
    _recordingTimer?.cancel();
    final String? pathToDelete = _activeRecordingPath;
    setState(() {
      _isRecordingVoice = false;
      _recordingSeconds = 0;
      _activeRecordingPath = null;
    });

    try {
      if (_audioRecorder != null && _audioRecorder!.isRecording) {
        await _audioRecorder!.stopRecorder();
      }
      if (pathToDelete != null) {
        final f = File(pathToDelete);
        if (f.existsSync()) {
          await f.delete();
        }
      }
    } catch (_) {}
  }

  Future<void> _finishAndSendVoiceNote() async {
    _recordingTimer?.cancel();
    final String? fallbackPath = _activeRecordingPath;
    setState(() {
      _isRecordingVoice = false;
      _recordingSeconds = 0;
      _activeRecordingPath = null;
    });

    try {
      String? recordedPath;
      if (_audioRecorder != null && _audioRecorder!.isRecording) {
        recordedPath = await _audioRecorder!.stopRecorder();
      }

      final String? finalPath =
          (recordedPath != null && recordedPath.trim().isNotEmpty)
              ? recordedPath.trim()
              : fallbackPath;

      if (finalPath == null || finalPath.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No recorded voice note found')),
          );
        }
        return;
      }

      final File audioFile = File(finalPath);
      if (!audioFile.existsSync() || audioFile.lengthSync() == 0) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Recorded voice note was empty')),
          );
        }
        return;
      }

      await _sendAudioOptimistically(audioFile);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to stop and send voice note: $e')),
        );
      }
    }
  }

  String _formatDuration(int totalSeconds) {
    final int mins = totalSeconds ~/ 60;
    final int secs = totalSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  Widget _buildInlineMediaStrip() {
    if (_trayItems.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(color: Colors.grey.shade200),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            child: Row(
              children: [
                Text(
                  '${_trayItems.length} attachment${_trayItems.length > 1 ? 's' : ''} ready',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: _brandBlue,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: _clearAllTrayItems,
                  child: const Text(
                    'Clear all',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 80,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              itemCount: _trayItems.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final item = _trayItems[index];
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 68,
                      height: 68,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFFCBD5E1),
                          width: 1,
                        ),
                        color: const Color(0xFFF1F5F9),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: item.isImage
                          ? Image.file(
                              item.file,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => const Icon(
                                Icons.broken_image_rounded,
                                color: Colors.grey,
                              ),
                            )
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.insert_drive_file_rounded,
                                  color: _brandBlue,
                                  size: 24,
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 4),
                                  child: Text(
                                    item.fileName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w600,
                                      color: _primaryNavy,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    Positioned(
                      top: 3,
                      right: 3,
                      child: GestureDetector(
                        onTap: () => _removeInlineTrayItem(index),
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.72),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1),
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmojiAndStickerPanel() {
    if (!_showEmojiPanel) return const SizedBox.shrink();

    return Container(
      height: 230,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 38,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _quickStickers.length,
              itemBuilder: (context, index) {
                final item = _quickStickers[index];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ActionChip(
                    backgroundColor: Colors.blue.shade50,
                    label: Text(
                      "${item['emoji']} ${item['label']}",
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _brandBlue,
                      ),
                    ),
                    onPressed: () =>
                        _sendQuickSticker("${item['emoji']} ${item['label']}"),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: GridView.builder(
              itemCount: _commonEmojis.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 8,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemBuilder: (context, index) {
                final emoji = _commonEmojis[index];
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _insertEmoji(emoji),
                  child: Center(
                    child: Text(
                      emoji,
                      style: const TextStyle(fontSize: 22),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isMutedByTeacher) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        color: Colors.white,
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  enabled: false,
                  readOnly: true,
                  decoration: InputDecoration(
                    hintText: widget.disabledReasonText ?? "Muted by teacher",
                    hintStyle: TextStyle(
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                    prefixIcon: Icon(
                      Icons.mic_off_rounded,
                      color: Colors.red.shade600,
                      size: 20,
                    ),
                    filled: true,
                    fillColor: Colors.red.shade50,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    disabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: Colors.red.shade200),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              CircleAvatar(
                radius: 22,
                backgroundColor: Colors.grey.shade300,
                child: Icon(
                  Icons.send_rounded,
                  color: Colors.grey.shade500,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_isUploading)
          const LinearProgressIndicator(
            backgroundColor: Colors.transparent,
            valueColor: AlwaysStoppedAnimation<Color>(_brandBlue),
            minHeight: 2.5,
          ),
        if (_failedMessageText != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: Colors.red.shade50,
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded,
                    color: Colors.redAccent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "Failed to send: $_failedMessageText",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.redAccent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _retryFailedMessage,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text("Retry"),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 16, color: Colors.grey),
                  onPressed: () => setState(() => _failedMessageText = null),
                ),
              ],
            ),
          ),
        if (widget.replyToMessageId != null && widget.replyToText != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: const Border(
                left: BorderSide(color: _brandBlue, width: 4),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Replying to Message",
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _brandBlue,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.replyToText!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.black.withOpacity(0.85),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded,
                      size: 18, color: Colors.grey),
                  onPressed: widget.onCancelReply,
                ),
              ],
            ),
          ),
        _buildInlineMediaStrip(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
          child: _isRecordingVoice
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(26),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.fiber_manual_record_rounded,
                          color: Colors.redAccent, size: 18),
                      const SizedBox(width: 8),
                      Text(
                        "Voice Note  ${_formatDuration(_recordingSeconds)}",
                        style: TextStyle(
                          color: Colors.red.shade700,
                          fontWeight: FontWeight.bold,
                          fontSize: 13.5,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: _cancelVoiceNoteSession,
                        child: const Text(
                          "Cancel",
                          style: TextStyle(color: Colors.grey),
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: _finishAndSendVoiceNote,
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: const BoxDecoration(
                            color: _accentBlue,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.send_rounded,
                            color: Colors.white,
                            size: 19,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : Row(
                  children: [
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(26.0),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                          boxShadow: [
                            BoxShadow(
                              color: _primaryNavy.withOpacity(0.04),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: IconButton(
                                icon: Icon(
                                  _showEmojiPanel
                                      ? Icons.keyboard_alt_outlined
                                      : Icons.emoji_emotions_outlined,
                                  color: _showEmojiPanel
                                      ? _brandBlue
                                      : Colors.grey.shade600,
                                  size: 22,
                                ),
                                onPressed: _toggleEmojiPanel,
                              ),
                            ),
                            Expanded(
                              child: Scrollbar(
                                child: TextField(
                                  controller: _controller,
                                  focusNode: _focusNode,
                                  keyboardType: TextInputType.multiline,
                                  minLines: 1,
                                  maxLines: 5,
                                  scrollPhysics: const BouncingScrollPhysics(),
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    color: Color(0xFF0F172A),
                                  ),
                                  decoration: InputDecoration(
                                    hintText: _trayItems.isNotEmpty
                                        ? 'Add a caption...'
                                        : 'Type a message...',
                                    hintStyle: TextStyle(
                                      color: Colors.grey.shade400,
                                      fontSize: 14,
                                    ),
                                    border: InputBorder.none,
                                    contentPadding: const EdgeInsets.symmetric(
                                      vertical: 10.0,
                                      horizontal: 4,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: IconButton(
                                icon: Icon(Icons.attach_file_rounded,
                                    color: Colors.grey.shade600, size: 22),
                                onPressed: _showAttachmentBottomSheet,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8.0),
                    GestureDetector(
                      onTap: _canSend ? _handleSend : _startVoiceNoteSession,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: _canSend ? _accentBlue : _brandBlue,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: (_canSend ? _accentBlue : _brandBlue)
                                  .withOpacity(0.28),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            transitionBuilder: (child, animation) {
                              return ScaleTransition(
                                scale: animation,
                                child: RotationTransition(
                                  turns: Tween<double>(begin: 0.75, end: 1.0)
                                      .animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: _canSend
                                ? const Icon(
                                    Icons.send_rounded,
                                    key: ValueKey('send_action_btn'),
                                    color: Colors.white,
                                    size: 20,
                                  )
                                : const Icon(
                                    Icons.mic_rounded,
                                    key: ValueKey('mic_action_btn'),
                                    color: Colors.white,
                                    size: 20,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        _buildEmojiAndStickerPanel(),
      ],
    );
  }
}