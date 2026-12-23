import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lm_mini_chat/services/attachment_service.dart';
import 'package:path/path.dart' as p;

class _FakePicker implements AttachmentPicker {
  _FakePicker({
    this.images = const [],
    this.camera,
    this.video,
  });

  final List<XFile> images;
  final XFile? camera;
  final XFile? video;

  @override
  Future<List<XFile>> pickImages() async => images;

  @override
  Future<XFile?> pickCameraImage() async => camera;

  @override
  Future<XFile?> pickVideo() async => video;
}

void main() {
  late Directory tempDir;
  late Directory pickDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('lmmc-attach-test-');
    pickDir = Directory.systemTemp.createTempSync('lmmc-pick-test-');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    if (pickDir.existsSync()) pickDir.deleteSync(recursive: true);
  });

  XFile pickFile(String name, List<int> bytes) {
    final file = File(p.join(pickDir.path, name))..writeAsBytesSync(bytes);
    return XFile(file.path);
  }

  AttachmentService service(_FakePicker picker) => AttachmentService(
        picker: picker,
        directoryProvider: () async => tempDir,
      );

  group('mimeForPath', () {
    test('maps common image and video extensions', () {
      expect(AttachmentService.mimeForPath('a.JPG'), 'image/jpeg');
      expect(AttachmentService.mimeForPath('a.png'), 'image/png');
      expect(AttachmentService.mimeForPath('a.webp'), 'image/webp');
      expect(AttachmentService.mimeForPath('a.mp4'), 'video/mp4');
      expect(AttachmentService.mimeForPath('a.MOV'), 'video/quicktime');
      expect(AttachmentService.mimeForPath('a.webm'), 'video/webm');
    });

    test('falls back to declared mime then octet-stream', () {
      expect(
        AttachmentService.mimeForPath('blob.xyz', declared: 'image/png'),
        'image/png',
      );
      expect(
        AttachmentService.mimeForPath('blob.xyz', declared: 'bogus'),
        'application/octet-stream',
      );
    });
  });

  group('storeFile', () {
    test('copies into attachments dir with a unique name and mime', () async {
      final file = pickFile('photo.jpg', [1, 2, 3, 4]);
      final attachment = await service(_FakePicker()).storeFile(file);

      expect(attachment.kind, AttachmentKind.image);
      expect(attachment.mimeType, 'image/jpeg');
      expect(attachment.name, 'photo.jpg');
      expect(p.dirname(attachment.path), p.join(tempDir.path, 'attachments'));
      expect(p.extension(attachment.path), '.jpg');
      expect(File(attachment.path).readAsBytesSync(), [1, 2, 3, 4]);
      expect(attachment.path, isNot(file.path));
    });

    test('stores videos with a video kind', () async {
      final file = pickFile('clip.mp4', [9, 8, 7]);
      final attachment = await service(_FakePicker()).storeFile(file);
      expect(attachment.kind, AttachmentKind.video);
      expect(attachment.isVideo, isTrue);
      expect(attachment.mimeType, 'video/mp4');
      expect(File(attachment.path).readAsBytesSync(), [9, 8, 7]);
    });

    test(
        'storeFile extracts sampled frames for videos when an extractor is set',
        () async {
      final svc = AttachmentService(
        picker: _FakePicker(),
        directoryProvider: () async => tempDir,
        videoFrameExtractor: (_, {maxFrames = 8}) async => [
          Uint8List.fromList([9, 9, 9]),
          Uint8List.fromList([8, 8]),
        ],
      );
      final result = await svc.storeFile(pickFile('clip.mp4', [1, 2]),
          fallbackKind: AttachmentKind.video);
      expect(result.framePaths, hasLength(2));
      expect(result.thumbnailPath, result.framePaths.first);
      expect(File(result.thumbnailPath!).readAsBytesSync(), [9, 9, 9]);
      expect(File(result.framePaths.last).readAsBytesSync(), [8, 8]);
      expect(File(result.path).existsSync(), isTrue);
    });

    test('pickImages stores every picked file', () async {
      final svc = service(_FakePicker(images: [
        pickFile('a.png', [1]),
        pickFile('b.jpg', [2]),
      ]));
      final result = await svc.pickImages();
      expect(result, hasLength(2));
      expect(result.map((a) => a.name), ['a.png', 'b.jpg']);
      expect(result.every((a) => a.kind == AttachmentKind.image), isTrue);
    });

    test('pickImages caps at maxImagesPerMessage', () async {
      final svc = service(_FakePicker(images: [
        for (var i = 0; i < 6; i++) pickFile('p$i.png', [i]),
      ]));
      final result = await svc.pickImages();
      expect(result, hasLength(AttachmentService.maxImagesPerMessage));
    });

    test('cleans up earlier copies when a later image is too large', () async {
      final svc = AttachmentService(
        picker: _FakePicker(images: [
          pickFile('ok.png', [1]),
          pickFile('big.png', [1, 2, 3, 4, 5]),
        ]),
        directoryProvider: () async => tempDir,
        maxImageBytes: 4,
      );
      await expectLater(svc.pickImages(), throwsA(isA<AttachmentException>()));
      final attachmentsDir = Directory(p.join(tempDir.path, 'attachments'));
      expect(
        attachmentsDir.existsSync()
            ? attachmentsDir.listSync()
            : const <FileSystemEntity>[],
        isEmpty,
      );
    });

    test('rejects oversized files without copying them', () async {
      final svc = AttachmentService(
        picker: _FakePicker(),
        directoryProvider: () async => tempDir,
        maxImageBytes: 4,
        maxVideoBytes: 4,
      );
      final big = pickFile('big.png', [1, 2, 3, 4, 5]);
      await expectLater(
        svc.storeFile(big),
        throwsA(
          isA<AttachmentException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      final attachmentsDir = Directory(p.join(tempDir.path, 'attachments'));
      expect(
        attachmentsDir.existsSync()
            ? attachmentsDir.listSync()
            : const <FileSystemEntity>[],
        isEmpty,
      );
    });

    test('pickCameraImage and pickVideo return null when cancelled', () async {
      final svc = service(_FakePicker());
      expect(await svc.pickCameraImage(), isNull);
      expect(await svc.pickVideo(), isNull);
    });

    test('pickCameraImage stores a captured photo', () async {
      final svc = service(_FakePicker(camera: pickFile('shot.jpg', [7])));
      final picture = await svc.pickCameraImage();
      expect(picture, isNotNull);
      expect(picture!.kind, AttachmentKind.image);
      expect(picture.mimeType, 'image/jpeg');
      expect(File(picture.path).readAsBytesSync(), [7]);
    });

    test('pickVideo stores a chosen video', () async {
      final svc = service(_FakePicker(video: pickFile('holiday.mov', [5])));
      final video = await svc.pickVideo();
      expect(video, isNotNull);
      expect(video!.kind, AttachmentKind.video);
      expect(video.mimeType, 'video/quicktime');
    });

    test('deleteFile removes the stored copy and tolerates missing files',
        () async {
      final attachment =
          await service(_FakePicker()).storeFile(pickFile('x.png', [1]));
      await service(_FakePicker()).deleteFile(attachment);
      expect(File(attachment.path).existsSync(), isFalse);
      await service(_FakePicker()).deleteFile(attachment); // no throw
    });
  });

  group('resolveAttachment', () {
    test('re-points moved image and video frames by basename', () async {
      final dir = Directory(p.join(tempDir.path, 'attachments'))
        ..createSync(recursive: true);
      final img = File(p.join(dir.path, 'pic.jpg'))..writeAsBytesSync([1]);
      final frame = File(p.join(dir.path, 'frame0.jpg'))
        ..writeAsBytesSync([2]);
      final moved = ChatAttachment(
        path: '/old/container/Documents/attachments/pic.jpg',
        kind: AttachmentKind.video,
        mimeType: 'video/mp4',
        name: 'clip.mp4',
        thumbnailPath: '/old/container/Documents/attachments/frame0.jpg',
        framePaths: const ['/old/container/Documents/attachments/frame0.jpg'],
      );
      final resolved = await service(_FakePicker()).resolveAttachment(moved);
      expect(resolved.path, img.path);
      expect(resolved.thumbnailPath, frame.path);
      expect(resolved.framePaths, [frame.path]);

      final existing = await service(_FakePicker())
          .resolveAttachment(resolved);
      expect(identical(existing, resolved), isTrue);
    });

    test('leaves truly missing files unchanged', () async {
      const missing = ChatAttachment(
        path: '/old/container/Documents/attachments/gone.jpg',
        kind: AttachmentKind.image,
        mimeType: 'image/jpeg',
        name: 'gone.jpg',
      );
      final resolved =
          await service(_FakePicker()).resolveAttachment(missing);
      expect(identical(resolved, missing), isTrue);
    });
  });

  group('ChatAttachment serialisation', () {
    test('round-trips through JSON list encoding', () {
      final list = [
        const ChatAttachment(
          path: '/tmp/a.png',
          kind: AttachmentKind.image,
          mimeType: 'image/png',
          name: 'a.png',
        ),
        const ChatAttachment(
          path: '/tmp/b.mp4',
          kind: AttachmentKind.video,
          mimeType: 'video/mp4',
          name: 'b.mp4',
        ),
      ];
      final decoded =
          ChatAttachment.listFromJson(ChatAttachment.encodeList(list));
      expect(decoded, hasLength(2));
      expect(decoded[0].path, '/tmp/a.png');
      expect(decoded[0].kind, AttachmentKind.image);
      expect(decoded[1].kind, AttachmentKind.video);
      expect(decoded[1].mimeType, 'video/mp4');
    });

    test('tolerates null, empty and malformed JSON', () {
      expect(ChatAttachment.listFromJson(null), isEmpty);
      expect(ChatAttachment.listFromJson(''), isEmpty);
      expect(ChatAttachment.listFromJson('not json'), isEmpty);
      expect(ChatAttachment.listFromJson('{"a":1}'), isEmpty);
      expect(ChatAttachment.listFromJson('[{"path":""}]'), isEmpty);
      expect(ChatAttachment.listFromJson('[{"path":"/tmp/x"}'), isEmpty);
    });

    test('infers mime type from path when stored mime is missing', () {
      final list = ChatAttachment.listFromJson(
        '[{"path":"/tmp/x.mp4","kind":"video","name":"x.mp4"}]',
      );
      expect(list.single.mimeType, 'video/mp4');
    });
  });
}
