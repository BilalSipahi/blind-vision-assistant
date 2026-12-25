import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../domain/study_record.dart';

/// Kayıtları telefonda CSV ve JSON olarak tutar. Klasör, kabloyla bilgisayara
/// alınabilsin diye uygulamanın dış klasöründedir.
class StudyStore {
  StudyStore({Future<Directory> Function()? directory}) : _directory = directory ?? _defaultDirectory;

  final Future<Directory> Function() _directory;

  static Future<Directory> _defaultDirectory() async {
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) return external;
    } catch (_) {
      // iOS ve masaüstünde dış klasör yok.
    }
    return getApplicationDocumentsDirectory();
  }

  Future<Directory> folder() async =>
      Directory('${(await _directory()).path}${Platform.pathSeparator}kullanici_testi').create(recursive: true);

  Future<File> _file(String extension) async =>
      File('${(await folder()).path}${Platform.pathSeparator}test_kayitlari.$extension');

  Future<List<StudyRecord>> load() async {
    final file = await _file('json');
    if (!await file.exists()) return <StudyRecord>[];
    final json = jsonDecode(await file.readAsString()) as List<Object?>;
    return <StudyRecord>[
      for (final r in json)
        if (r is Map<String, Object?>) ?StudyRecord.fromJson(r),
    ];
  }

  Future<void> save(List<StudyRecord> records) async {
    await _replace(await _file('json'), const JsonEncoder.withIndent('  ').convert(<Object>[for (final r in records) r.toJson()]));
    await _replace(await _file('csv'), StudyRecord.toCsv(records));
  }

  /// Yazma yarıda kalırsa eski kayıt bozulmasın.
  static Future<void> _replace(File file, String content) async {
    final temp = File('${file.path}.yeni');
    await temp.writeAsString(content, flush: true);
    await temp.rename(file.path);
  }
}
