import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('guoapp/ohos/documents');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  Object? reply;

  setUp(() {
    calls = [];
    reply = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final result = reply;
      if (result is PlatformException) throw result;
      return result;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<PlatformFile?> selectOne() => FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['json', 'zip'],
  );
  Future<Uri?> save() => FilePicker.saveFile(
    fileName: 'backup.zip',
    bytes: Uint8List.fromList([0, 128, 255]),
    mimeType: 'application/zip',
  );

  test(
    'single selection filters extensions and reads the sandbox file',
    () async {
      final directory = await Directory.systemTemp.createTemp('guoapp-picker-');
      addTearDown(() => directory.delete(recursive: true));
      final source = File.fromUri(directory.uri.resolve('备份 1.zip'));
      await source.writeAsBytes([4, 5, 6, 7]);
      reply = [source.path];

      final file = (await selectOne())!;
      expect(calls.single.method, 'select');
      expect(calls.single.arguments, {
        'multiple': false,
        'suffixes': ['.json', '.zip'],
      });
      expect(file.path, source.path);
      expect(file.name, '备份 1.zip');
      expect(await file.length(), 4);
      expect(await file.readAsBytes(), [4, 5, 6, 7]);
      await source.delete();
      await expectLater(
        file.readAsBytes(),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'multiple selection preserves order and ignores filters for any type',
    () async {
      final paths = [File('b.mp4').absolute.path, File('a.ts').absolute.path];
      reply = paths;
      final files = await FilePicker.pickFiles(allowedExtensions: ['json']);
      expect(calls.single.method, 'select');
      expect(calls.single.arguments, {'multiple': true, 'suffixes': []});
      expect(files.map((file) => file.path), paths);
    },
  );

  test('empty or null selection means cancellation', () async {
    for (final response in [<String>[], null]) {
      reply = response;
      expect(await selectOne(), isNull);
      expect(await FilePicker.pickFiles(), isEmpty);
    }
  });

  test('selection rejects malformed entries', () async {
    for (final value in [
      42,
      null,
      '',
      'relative.zip',
      'file:///tmp/test.zip',
    ]) {
      reply = [value];
      await expectLater(FilePicker.pickFiles(), throwsFormatException);
    }
  });

  test('save forwards binary data and returns the document URI', () async {
    const destination = 'file://docs/storage/Backup%201.zip';
    reply = destination;
    expect(await save(), Uri.parse(destination));
    expect(calls.single.method, 'save');
    final arguments = calls.single.arguments as Map<Object?, Object?>;
    expect(arguments['name'], 'backup.zip');
    expect(arguments['bytes'], isA<Uint8List>());
    expect(arguments['bytes'], [0, 128, 255]);
  });

  test('save treats null and empty responses as cancellation', () async {
    expect(await save(), isNull);
    reply = '';
    expect(await save(), isNull);
  });

  test('save rejects non-file URIs', () async {
    reply = 'https://example.invalid/backup.zip';
    await expectLater(save(), throwsFormatException);
  });

  test(
    'native errors propagate without being treated as cancellation',
    () async {
      for (final code in ['busy', 'document_io']) {
        reply = PlatformException(code: code);
        final error = throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', code),
        );
        await expectLater(selectOne(), error);
        await expectLater(save(), error);
      }
    },
  );
}
