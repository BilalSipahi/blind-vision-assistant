import 'dart:async';

import 'package:para_tanima/para_tanima.dart';

import '../../../services/logging/app_logger.dart';
import '../../../services/vision/frame_source.dart';
import 'nv21.dart';

/// Kamera karesinden madeni para ve banknotları tanıyan cihaz içi motor.
///
/// Uygulama Bilal'in `para_tanima` paketini ([ParaTanimaRecognizer]) kullanır;
/// testlerde sahte bir uygulama verilir.
abstract interface class MoneyRecognizer {
  /// Modeller yüklü ve kare okumaya hazır mı?
  bool get isReady;

  /// Önceki kare hâlâ işleniyor mu? (Bu sırada gelen kareler atlanır.)
  bool get isBusy;

  /// Modelleri yükler; başarısızsa `false` döner (eski motor devam eder).
  Future<bool> start();

  /// Kareyi okur. Meşgulse veya kare okunamazsa `null` döner.
  Future<MoneyResult?> read(VisionFrame frame);

  /// Modelleri bellekten atar; [start] ile yeniden yüklenebilir.
  Future<void> close();
}

/// Bilal'in internetsiz TL para tanıma paketi (madeni para + banknot).
///
/// Hesap paketin kendi isolate'inde yapılır; kamera ve ses akıcı kalır.
class ParaTanimaRecognizer implements MoneyRecognizer {
  static const String _tag = 'Para';

  MoneyReader? _reader;
  Future<bool>? _starting;
  bool _failed = false;

  /// Yükleme sürerken moddan çıkılırsa biten yükleme hemen bırakılır.
  bool _wanted = false;

  @override
  bool get isReady => _reader != null;

  @override
  bool get isBusy => _reader?.isBusy ?? false;

  @override
  Future<bool> start() {
    _wanted = true;
    if (_reader != null) return Future<bool>.value(true);
    if (_failed) return Future<bool>.value(false);
    return _starting ??= _load();
  }

  Future<bool> _load() async {
    try {
      final sw = Stopwatch()..start();
      final reader = await MoneyReader.start();
      if (!_wanted) {
        await reader.close();
        return false;
      }
      _reader = reader;
      log.info(_tag, 'para_tanima modelleri yüklendi (${sw.elapsedMilliseconds} ms)');
      return true;
    } catch (e, st) {
      // Yüklenemezse bir daha denenmez; eski Kotlin para motoru çalışır.
      _failed = true;
      log.warning(_tag, 'para_tanima yüklenemedi, eski motor kullanılacak', e, st);
      return false;
    } finally {
      _starting = null;
    }
  }

  @override
  Future<MoneyResult?> read(VisionFrame frame) async {
    final reader = _reader;
    if (reader == null || reader.isBusy) return null;
    try {
      final jpeg = frame.jpegBytes;
      if (jpeg != null) return await reader.readImage(jpeg);
      final nv21 = yuv420ToNv21(frame);
      if (nv21 == null) return null;
      final result = await reader.readNv21(
        nv21: nv21,
        width: frame.width,
        height: frame.height,
        sensorOrientation: frame.rotation,
      );
      if (result != null) _logReading(result);
      return result;
    } catch (e, st) {
      log.warning(_tag, 'Para karesi okunamadı', e, st);
      return null;
    }
  }

  /// Tanımanın neden tutmadığı telefonda anlaşılsın. Tutar yazılmaz.
  void _logReading(MoneyResult r) {
    final now = DateTime.now();
    if (r.items.length == _loggedItems && now.difference(_loggedAt) < const Duration(seconds: 5)) return;
    _loggedItems = r.items.length;
    _loggedAt = now;
    log.info(
      _tag,
      'Kare: ${r.items.length} para, ${r.elapsed.inMilliseconds} ms, '
      'parlaklık ${r.brightness.round()}, keskinlik ${r.sharpness.round()}'
      '${r.stacked ? ', üst üste' : ''}${r.unexplained ? ', tanınmayan parça' : ''}'
      ' ${<String>[for (final e in r.stages.entries) if (e.value >= 50) '${e.key}=${e.value}'].join(' ')}',
    );
  }

  int _loggedItems = -1;
  DateTime _loggedAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  Future<void> close() async {
    _wanted = false;
    final reader = _reader;
    _reader = null;
    await reader?.close();
  }
}
