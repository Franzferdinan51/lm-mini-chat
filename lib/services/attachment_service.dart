import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// Raised when a picked attachment is rejected (too large, unreadable).
class AttachmentException implements Exception {
  const AttachmentException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Extracts JPEG preview frames sampled from a video file.
typedef VideoFrameExtractor = Future<List<Uint8List>> Function(
  String videoPath, {
  int maxFrames,
});

/// What kind of media is attached to a user message.
enum AttachmentKind { image, video }

/// A local attachment owned by the app (copied into the app documents
/// directory so it survives the picker's cache cleanup) and sent to the
/// model as a base64 data URL in the OpenAI-compatible request.
class ChatAttachment {
  const ChatAttachment({
    required this.path,
    required this.kind,
    required this.mimeType,
    this.name = '',
    this.thumbnailPath,
    this.framePaths = const [],
  });

  final String path;
  final AttachmentKind kind;
  final String mimeType;
  final String name;

  /// For videos, path to the first locally generated preview frame (used as
  /// the UI thumbnail). Servers like LM Studio accept `image_url`, not
  /// `video_url`, so frames are what actually reach the model.
  final String? thumbnailPath;

  /// For videos, paths to frames sampled across the whole video. They are
  /// sent to the model as multiple `image_url` parts in chronological order.
  final List<String> framePaths;

  bool get isImage => kind == AttachmentKind.image;
  bool get isVideo => kind == AttachmentKind.video;

  Map<String, dynamic> toJson() => {
        'path': path,
        'kind': kind.name,
        'mime': mimeType,
        'name': name,
        if (thumbnailPath != null) 'thumbnail': thumbnailPath,
        if (framePaths.isNotEmpty) 'frames': framePaths,
      };

  static ChatAttachment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    if (path is! String || path.trim().isEmpty) return null;
    final kind = AttachmentKind.values.firstWhere(
      (k) => k.name == raw['kind'],
      orElse: () => AttachmentKind.image,
    );
    final mime = raw['mime'];
    final thumb = raw['thumbnail'];
    final rawFrames = raw['frames'];
    final frames = rawFrames is List
        ? rawFrames
            .whereType<String>()
            .where((f) => f.trim().isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    return ChatAttachment(
      path: path,
      kind: kind,
      mimeType: mime is String && mime.contains('/')
          ? mime
          : AttachmentService.mimeForPath(path),
      name: raw['name'] is String ? raw['name'] as String : p.basename(path),
      thumbnailPath: thumb is String && thumb.trim().isNotEmpty ? thumb : null,
      framePaths: frames,
    );
  }

  /// Parse the JSON array stored in the messages.attachments column.
  static List<ChatAttachment> listFromJson(String? encoded) {
    if (encoded == null || encoded.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return const [];
      return decoded
          .map(ChatAttachment.fromJson)
          .whereType<ChatAttachment>()
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  /// Encode a list for the messages.attachments column.
  static String encodeList(List<ChatAttachment> attachments) =>
      jsonEncode(attachments.map((a) => a.toJson()).toList());

  bool sameFile(ChatAttachment other) => path == other.path;
}

/// Picker seam so widget tests can supply files without a platform channel.
abstract class AttachmentPicker {
  Future<List<XFile>> pickImages();
  Future<XFile?> pickCameraImage();
  Future<XFile?> pickVideo();
}

/// Production picker backed by image_picker (gallery photo picker + camera).
class DeviceAttachmentPicker implements AttachmentPicker {
  DeviceAttachmentPicker([ImagePicker? picker])
      : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  @override
  Future<List<XFile>> pickImages() async {
    final files = await _picker.pickMultiImage(
      imageQuality: 88,
      maxWidth: 2048,
      maxHeight: 2048,
    );
    return files.where((f) => f.path.trim().isNotEmpty).toList(growable: false);
  }

  @override
  Future<XFile?> pickCameraImage() => _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 88,
        maxWidth: 2048,
        maxHeight: 2048,
      );

  @override
  Future<XFile?> pickVideo() => _picker.pickVideo(
        source: ImageSource.gallery,
        maxDuration: const Duration(minutes: 10),
      );
}

/// Copies picked media into app storage and describes it as a
/// [ChatAttachment]. Nothing is uploaded until a message is sent.
class AttachmentService {
  AttachmentService({
    AttachmentPicker? picker,
    Future<Directory> Function()? directoryProvider,
    this.maxImageBytes = 8 * 1024 * 1024,
    this.maxVideoBytes = 500 * 1024 * 1024,
    this.videoFrameExtractor,
    this.videoFrameCount = 8,
  })  : _picker = picker ?? DeviceAttachmentPicker(),
        _directoryProvider =
            directoryProvider ?? getApplicationDocumentsDirectory;

  final AttachmentPicker _picker;
  final Future<Directory> Function() _directoryProvider;

  /// Optional: samples frames from picked videos. Injected so tests don't
  /// hit a platform channel.
  final VideoFrameExtractor? videoFrameExtractor;

  /// How many frames to sample across a picked video (first frame doubles as
  /// the UI thumbnail).
  final int videoFrameCount;

  /// Size limits keep the base64 request body (about 1.37x the file) within
  /// memory limits and sane server payload sizes. Configurable for tests.
  final int maxImageBytes;
  final int maxVideoBytes;

  /// Per message: up to 4 images and 1 video (in addition to images).
  static const int maxImagesPerMessage = 4;

  Future<List<ChatAttachment>> pickImages() async {
    final files = await _picker.pickImages();
    final stored = <ChatAttachment>[];
    try {
      for (final file in files) {
        if (stored.length >= maxImagesPerMessage) break;
        stored.add(await storeFile(file, fallbackKind: AttachmentKind.image));
      }
    } catch (_) {
      // A rejected file later in the batch must not leave earlier copies
      // behind as orphaned files in app storage.
      for (final attachment in stored) {
        await deleteFile(attachment);
      }
      rethrow;
    }
    return stored;
  }

  Future<ChatAttachment?> pickCameraImage() async {
    final file = await _picker.pickCameraImage();
    if (file == null) return null;
    return storeFile(file, fallbackKind: AttachmentKind.image);
  }

  Future<ChatAttachment?> pickVideo() async {
    final file = await _picker.pickVideo();
    if (file == null) return null;
    return storeFile(file, fallbackKind: AttachmentKind.video);
  }

  /// Copy [file] into `<app documents>/attachments/` with a unique name.
  Future<ChatAttachment> storeFile(
    XFile file, {
    AttachmentKind? fallbackKind,
  }) async {
    final originalName =
        file.name.isNotEmpty ? file.name : p.basename(file.path);
    final declared = (file.mimeType != null && file.mimeType!.contains('/'))
        ? file.mimeType
        : null;
    var mime = mimeForPath(originalName, declared: declared);
    if (mime == 'application/octet-stream' && declared == null) {
      mime = mimeForPath(file.path);
    }
    var kind = kindForMime(mime) ?? fallbackKind;
    if (kind == null) {
      kind = mime.startsWith('video/')
          ? AttachmentKind.video
          : AttachmentKind.image;
    }
    if (mime == 'application/octet-stream') {
      mime = kind == AttachmentKind.video ? 'video/mp4' : 'image/jpeg';
    }

    final source = File(file.path);
    final length = await source.length();
    final maxBytes =
        kind == AttachmentKind.video ? maxVideoBytes : maxImageBytes;
    if (length > maxBytes) {
      final limitMb = (maxBytes / (1024 * 1024)).round();
      throw AttachmentException(
        '${kind == AttachmentKind.video ? 'Video' : 'Image'} is too large '
        '(${(length / (1024 * 1024)).toStringAsFixed(1)} MB). '
        'The limit is $limitMb MB.',
      );
    }

    final dir = await _attachmentsDirectory();
    var ext = p.extension(originalName);
    if (ext.isEmpty) ext = kind == AttachmentKind.video ? '.mp4' : '.jpg';
    final dest = p.join(dir.path, '${const Uuid().v4()}$ext');
    await source.copy(dest);

    String? thumbnailPath;
    final framePaths = <String>[];
    if (kind == AttachmentKind.video && videoFrameExtractor != null) {
      try {
        final frames = await videoFrameExtractor!(
          source.path,
          maxFrames: videoFrameCount,
        );
        for (var i = 0; i < frames.length; i++) {
          final bytes = frames[i];
          if (bytes.isEmpty) continue;
          final frameDest =
              p.join(dir.path, '${const Uuid().v4()}_frame$i.jpg');
          await File(frameDest).writeAsBytes(bytes);
          framePaths.add(frameDest);
        }
        if (framePaths.isNotEmpty) thumbnailPath = framePaths.first;
      } catch (_) {
        // Missing frames are non-fatal: the request falls back to a text
        // description of the video instead of failing.
      }
    }

    return ChatAttachment(
      path: dest,
      kind: kind,
      mimeType: mime,
      name: originalName,
      thumbnailPath: thumbnailPath,
      framePaths: framePaths,
    );
  }

  Future<Directory> _attachmentsDirectory() async {
    final base = await _directoryProvider();
    final dir = Directory(p.join(base.path, 'attachments'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Re-point an attachment whose stored absolute path no longer exists
  /// (for example an iOS data container UUID that changed after a backup
  /// restore or reinstall). Attachments always live directly under
  /// `<documents>/attachments/`, so relocating by basename is safe; paths
  /// that are still present are left untouched. Also re-points video
  /// thumbnail/frame paths the same way.
  Future<ChatAttachment> resolveAttachment(ChatAttachment attachment) async {
    final Directory dir;
    try {
      dir = await _attachmentsDirectory();
    } catch (_) {
      // No documents directory available (e.g. platform channel absent in a
      // unit test or during very early startup): leave the paths untouched.
      return attachment;
    }
    final resolved = <String, String>{};
    Future<String> fix(String path) async {
      if (resolved.containsKey(path)) return resolved[path]!;
      String next = path;
      if (!await File(path).exists()) {
        final candidate = p.join(dir.path, p.basename(path));
        if (await File(candidate).exists()) next = candidate;
      }
      resolved[path] = next;
      return next;
    }

    final path = await fix(attachment.path);
    final thumb = attachment.thumbnailPath == null
        ? null
        : await fix(attachment.thumbnailPath!);
    final frames = <String>[
      for (final frame in attachment.framePaths) await fix(frame),
    ];
    if (path == attachment.path &&
        thumb == attachment.thumbnailPath &&
        _sameStrings(frames, attachment.framePaths)) {
      return attachment;
    }
    return ChatAttachment(
      path: path,
      kind: attachment.kind,
      mimeType: attachment.mimeType,
      name: attachment.name,
      thumbnailPath: thumb,
      framePaths: frames,
    );
  }

  Future<List<ChatAttachment>> resolveAttachments(
    List<ChatAttachment> attachments,
  ) async =>
      [for (final attachment in attachments) await resolveAttachment(attachment)];

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Remove a stored attachment from disk (best-effort).
  Future<void> deleteFile(ChatAttachment attachment) async {
    try {
      final file = File(attachment.path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Leaving an orphan file is harmless.
    }
    final generated = <String>{
      if (attachment.thumbnailPath != null &&
          attachment.thumbnailPath!.isNotEmpty)
        attachment.thumbnailPath!,
      ...attachment.framePaths,
    };
    for (final path in generated) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best effort.
      }
    }
  }

  static AttachmentKind? kindForMime(String mime) {
    if (mime.startsWith('image/')) return AttachmentKind.image;
    if (mime.startsWith('video/')) return AttachmentKind.video;
    return null;
  }

  static const Map<String, String> _mimeByExtension = {
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.png': 'image/png',
    '.webp': 'image/webp',
    '.gif': 'image/gif',
    '.bmp': 'image/bmp',
    '.heic': 'image/heic',
    '.heif': 'image/heif',
    '.mp4': 'video/mp4',
    '.m4v': 'video/mp4',
    '.mov': 'video/quicktime',
    '.webm': 'video/webm',
    '.mkv': 'video/x-matroska',
    '.3gp': 'video/3gpp',
  };

  /// MIME type from the file extension, falling back to [declared] when the
  /// extension is unknown.
  static String mimeForPath(String path, {String? declared}) {
    final ext = p.extension(path).toLowerCase();
    final known = _mimeByExtension[ext];
    if (known != null) return known;
    if (declared != null && declared.contains('/')) return declared;
    return 'application/octet-stream';
  }
}

/// Collects every local attachment path referenced by a list of stored
/// attachment JSON payloads. Branched chats share paths with their source,
/// so a file may only be deleted once no remaining message references it.
Set<String> attachmentPathsFromPayloads(Iterable<String> payloads) {
  final paths = <String>{};
  for (final payload in payloads) {
    for (final attachment in ChatAttachment.listFromJson(payload)) {
      paths.add(attachment.path);
    }
  }
  return paths;
}
