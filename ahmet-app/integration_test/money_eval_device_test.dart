// Para hattını gerçek cihazda/emülatörde ölçer (kullanıcı arayüzü olmadan).
//
//   adb push para_test /sdcard/Android/data/com.example.blindvision/files/
//   flutter test integration_test/money_eval_device_test.dart -d <cihaz>
//   adb pull /sdcard/Android/data/com.example.blindvision/files/para_sonuclari/
//
// Uygulamadaki "Para Modeli Ölçümü" sayfasıyla aynı koşucuyu ve aynı
// `detectCurrencyJpeg` kanalını kullanır.
import 'dart:io';

import 'package:blindvision/features/money/data/banknote_detector.dart';
import 'package:blindvision/features/money/evaluation/money_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('para hattı ölçümü', (tester) async {
    final base = (await getExternalStorageDirectory())!;
    final root = Directory('${base.path}/para_test');
    final skipped = <String>[];
    final samples = await MoneyEvalRunner.scan(root, skipped: skipped);
    // ignore: avoid_print
    print('OLCUM: ${samples.length} fotoğraf, ${skipped.length} atlandı, kök ${root.path}');
    expect(samples, isNotEmpty, reason: 'Önce fotoğrafları ${root.path} altına gönder');

    final runner = MoneyEvalRunner(detector: const ChannelBanknoteDetector());
    final predictions = await tester.runAsync(() => runner.run(
          samples,
          onProgress: (done, total) {
            // ignore: avoid_print
            if (done % 50 == 0 || done == total) print('OLCUM: ilerleme $done/$total');
          },
        ));
    final out = Directory('${base.path}/para_sonuclari')..createSync(recursive: true);
    final file = File('${out.path}/para_tahminleri_cihaz.csv');
    await file.writeAsString(MoneyEvalRunner.toCsv(predictions!));
    final summary = EvalSummary(predictions);
    // ignore: avoid_print
    print('OLCUM: ${summary.spoken}');
    // ignore: avoid_print
    print('OLCUM: csv ${file.path}');
  }, timeout: const Timeout(Duration(minutes: 40)));
}
