import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:path/path.dart' as p;

enum FileType { any, custom }

class PlatformFile {
  const PlatformFile._(this.name, this.path);

  final String name;
  final String? path;

  Future<int?> length() => _file().length();
  Future<Uint8List> readAsBytes() => _file().readAsBytes();

  File _file() {
    final selected = path;
    if (selected == null || selected.isEmpty) {
      throw const FileSystemException('无法读取所选文件');
    }
    return File(selected);
  }
}

abstract final class FilePicker {
  static const _channel = MethodChannel('guoapp/ohos/documents');

  static Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    bool allowMultiple = true,
  }) async {
    final extensions = type == FileType.custom ? allowedExtensions : null;
    final files = await _channel.invokeListMethod<Object?>('select', {
      'multiple': allowMultiple,
      'suffixes': [for (final ext in extensions ?? const <String>[]) '.$ext'],
    });
    if (files == null) return const [];
    return files.map((value) {
      if (value is! String || !File(value).isAbsolute || value.endsWith('/')) {
        throw const FormatException('无效的沙箱文件路径');
      }
      return PlatformFile._(p.basename(value), value);
    }).toList();
  }

  static Future<PlatformFile?> pickFile({
    required FileType type,
    required List<String> allowedExtensions,
  }) async {
    final files = await pickFiles(
      type: type,
      allowedExtensions: allowedExtensions,
      allowMultiple: false,
    );
    return files.firstOrNull;
  }

  static Future<Uri?> saveFile({
    String? dialogTitle,
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
  }) async {
    final saved = await _channel.invokeMethod<String>('save', {
      'name': fileName,
      'bytes': bytes,
    });
    if (saved == null || saved.isEmpty) return null;
    final uri = Uri.parse(saved);
    if (uri.scheme != 'file') throw const FormatException('无效的保存地址');
    return uri;
  }

  // OHOS storage and merge screens use app directories directly.
  static Future<String?> getDirectoryPath({String? dialogTitle}) async => null;
}
