import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Kayıt seviyeleri (artan önem sırasıyla).
enum LogLevel {
  debug('D'),
  info('I'),
  warning('W'),
  error('E');

  const LogLevel(this.code);
  final String code;
}

/// Kayıt satırlarının yazıldığı hedef.
abstract class LogSink {
  Future<void> write(String line);
  Future<void> flush() async {}
}

/// Sınırlı boyutlu dosya hedefi: `app.log` [maxBytes] boyutunu aşınca
/// `app.log.1` olarak döndürülür (eski `.1` silinir). Diskte en fazla
/// yaklaşık 2 × [maxBytes] yer kaplar.
class RotatingFileLogSink implements LogSink {
  RotatingFileLogSink({
    required this.directory,
    this.fileName = 'app.log',
    this.maxBytes = 256 * 1024,
  });

  final Directory directory;
  final String fileName;
  final int maxBytes;

  Future<void> _pending = Future<void>.value();

  File get currentFile => File('${directory.path}/$fileName');
  File get rotatedFile => File('${directory.path}/$fileName.1');

  @override
  Future<void> write(String line) {
    // Satırlar sırayla ve tek tek yazılır; eşzamanlı yazmalar dosyayı bozmasın.
    _pending = _pending.then((_) => _writeNow(line)).catchError((Object e) {
      debugPrint('Kayıt dosyasına yazılamadı: $e');
    });
    return _pending;
  }

  Future<void> _writeNow(String line) async {
    if (!directory.existsSync()) {
      await directory.create(recursive: true);
    }
    final file = currentFile;
    final bytes = '$line\n';
    if (file.existsSync() && file.lengthSync() + bytes.length > maxBytes) {
      if (rotatedFile.existsSync()) await rotatedFile.delete();
      await file.rename(rotatedFile.path);
    }
    await currentFile.writeAsString(bytes, mode: FileMode.append, flush: false);
  }

  @override
  Future<void> flush() => _pending;
}

/// Uygulama geneli seviyeli kayıt.
///
/// **Gizlilik kuralı:** Kamera görüntüsü, kullanıcının konuşma metni, okunan
/// metin ve konum kaydedilmez. Mesajlar yalnızca olay ve hata türünü içermelidir.
/// Ek güvence olarak her satır [sanitize] ile temizlenir: tırnak içindeki
/// metinler ve koordinata benzeyen ondalık sayılar maskelenir.
class AppLogger {
  AppLogger({
    this.sink,
    this.minLevel = LogLevel.info,
    // Release'te de logcat'e yazılır: satırlar temizlenmiştir ve telefondaki
    // arızanın nedeni başka türlü görülemiyor.
    this.mirrorToConsole = true,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Satırların yazıldığı hedef; `null` ise yalnızca konsola yazılır.
  LogSink? sink;
  LogLevel minLevel;
  final bool mirrorToConsole;
  final DateTime Function() _clock;

  /// Uygulamanın paylaşılan kaydedicisi. [initializeFileLogging] çağrılana kadar
  /// yalnızca konsola yazar.
  static AppLogger instance = AppLogger();

  /// Kayıt dosyasını uygulama destek dizininde açar.
  static Future<void> initializeFileLogging({int maxBytes = 256 * 1024}) async {
    try {
      final base = await getApplicationSupportDirectory();
      instance.sink = RotatingFileLogSink(
        directory: Directory('${base.path}/logs'),
        maxBytes: maxBytes,
      );
    } catch (e) {
      debugPrint('Kayıt dosyası açılamadı, yalnızca konsola yazılacak: $e');
    }
  }

  void debug(String tag, String message) => log(LogLevel.debug, tag, message);
  void info(String tag, String message) => log(LogLevel.info, tag, message);

  /// Aynı etiket + mesajlı uyarılar [warningThrottle] içinde bir kez yazılır;
  /// bastırılanların sayısı bir sonraki satıra eklenir (kare başına hata seli olmasın).
  void warning(String tag, String message, [Object? error, StackTrace? stack]) {
    final key = '$tag|$message';
    final now = _clock();
    final last = _lastWarningAt[key];
    if (last != null && now.difference(last) < warningThrottle) {
      _suppressed[key] = (_suppressed[key] ?? 0) + 1;
      return;
    }
    _lastWarningAt[key] = now;
    final suppressed = _suppressed.remove(key);
    final suffix = suppressed == null ? '' : ' (+$suppressed tekrar bastırıldı)';
    log(LogLevel.warning, tag, '$message$suffix', error: error, stackTrace: stack);
  }

  Duration warningThrottle = const Duration(seconds: 10);
  final Map<String, DateTime> _lastWarningAt = <String, DateTime>{};
  final Map<String, int> _suppressed = <String, int>{};

  void error(String tag, String message, [Object? error, StackTrace? stack]) =>
      log(LogLevel.error, tag, message, error: error, stackTrace: stack);

  void log(
    LogLevel level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (level.index < minLevel.index) return;
    final body = StringBuffer()
      ..write(tag)
      ..write(': ')
      ..write(message);
    if (error != null) body.write(' | ${error.runtimeType}: $error');
    if (stackTrace != null && level == LogLevel.error) {
      final frames = stackTrace.toString().split('\n').take(6).join(' <- ');
      body.write(' | $frames');
    }
    // Zaman damgası maskelenmez; yalnızca mesaj gövdesi temizlenir.
    final line = '${_clock().toIso8601String()} ${level.code}/'
        '${sanitize(body.toString().replaceAll('\n', ' '))}';
    if (mirrorToConsole) debugPrint(line);
    final target = sink;
    if (target != null) unawaited(target.write(line));
  }

  Future<void> flush() async => sink?.flush();

  static final RegExp _quoted = RegExp(r'"[^"]*"|“[^”]*”');
  static final RegExp _coordinate = RegExp(r'-?\d{1,3}\.\d{4,}');

  /// Tırnak içindeki serbest metinleri ve koordinata benzeyen sayıları maskeler.
  static String sanitize(String line) {
    return line
        .replaceAll(_quoted, '"<metin>"')
        .replaceAll(_coordinate, '<sayı>');
  }
}

/// Kısa erişim: `log.warning('Kamera', 'Odak ayarlanamadı', e, st)`.
AppLogger get log => AppLogger.instance;
