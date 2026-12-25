import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../domain/packaging_text.dart';
import 'market_trial_log.dart';

/// Yazı okuyucu karşılaştırması için gerçek ambalaj örnekleri.
///
/// Fotoğraf ve ML Kit'in okuduğu metin `ocr_ornekleri/` klasöründe birikir;
/// `ai_training/ocr_karsilastir.py` aynı fotoğrafları PaddleOCR ile okuyup ikisini
/// elle yazılan doğru metne göre puanlar. Fotoğraflar telefondan kendiliğinden
/// çıkmaz.
class OcrSampleStore {
  OcrSampleStore({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _directory;

  static const List<String> header = <String>[
    'dosya', 'ambalaj_tipi', 'motor', 'sure_ms', 'okunan_metin', 'gercek_metin', 'gercek_skt', 'gercek_fiyat', //
  ];

  Future<Directory> folder() async =>
      Directory('${(await _directory()).path}${Platform.pathSeparator}ocr_ornekleri').create(recursive: true);

  /// Fotoğrafı saklar, [reader] ile okur ve `ornekler.csv`'ye ekler. Doğru
  /// metin sütunları boş kalır; deneyen kişi doldurur.
  Future<int> add(String photoPath, PackagingTextReader reader, PackagingType packaging) async {
    final dir = await folder();
    final csv = File('${dir.path}${Platform.pathSeparator}ornekler.csv');
    final count = await dir.list().where((f) => f.path.endsWith('.jpg')).length + 1;
    final name = '${count.toString().padLeft(4, '0')}.jpg';
    await File(photoPath).copy('${dir.path}${Platform.pathSeparator}$name');
    final watch = Stopwatch()..start();
    final text = await reader.readImageFile(photoPath);
    watch.stop();
    final row = <String>[
      name, packaging.logName, reader.engineName, '${watch.elapsedMilliseconds}', text?.fullText ?? '', '', '', '', //
    ].map((c) => '"${c.replaceAll('"', '""')}"').join(',');
    if (!await csv.exists()) await csv.writeAsString('\uFEFF${header.join(',')}\n');
    await csv.writeAsString('$row\n', mode: FileMode.append);
    return count;
  }
}
