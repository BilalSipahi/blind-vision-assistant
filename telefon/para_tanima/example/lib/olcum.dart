import 'dart:convert';
import 'dart:io';

import 'package:para_tanima/para_tanima.dart';
import 'package:path_provider/path_provider.dart';

/// Geliştirici ölçümü: `adb push` ile /data/local/tmp/para_olcum içine konan fotoğrafları okur,
/// sonucu uygulamanın kendi klasöründeki sonuc.json dosyasına yazar. Klasör yoksa hiçbir şey yapmaz.
Future<bool> runBatch(MoneyReader reader, void Function(String) show) async {
  final base = await getExternalStorageDirectory();
  if (base == null) return false;
  final dir = Directory('/data/local/tmp/para_olcum');
  if (!dir.existsSync()) return false;
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.jpg')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) return false;
  final out = <Map<String, Object?>>[];
  for (final (i, f) in files.indexed) {
    show('Ölçüm ${i + 1} / ${files.length}');
    try {
      final r = (await reader.readImage(f.readAsBytesSync()))!;
      out.add(<String, Object?>{
        'dosya': f.uri.pathSegments.last,
        'ms': r.elapsed.inMilliseconds,
        'asama': r.stages,
        'parlak': r.brightness,
        'keskin': r.sharpness,
        'ustuste': r.stacked,
        'eksik': r.unexplained,
        'para': <Object>[
          for (final m in r.items)
            <Object>[m.key, m.confidence, m.box.left, m.box.top, m.box.right, m.box.bottom],
        ],
      });
    } on Object catch (e) {
      out.add(<String, Object?>{'dosya': f.uri.pathSegments.last, 'hata': '$e'});
    }
  }
  File('${base.path}/sonuc.json').writeAsStringSync(jsonEncode(out));
  show('Ölçüm bitti: ${files.length} fotoğraf');
  return true;
}
