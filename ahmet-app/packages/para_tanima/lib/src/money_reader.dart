import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;
import 'package:flutter/services.dart' show rootBundle;

import 'money_engine.dart';
import 'money_models.dart';

/// Para tanıyıcı. Hesap ayrı isolate'te yapılır; kamera ve ses akıcı kalır.
///
/// ```dart
/// final reader = await MoneyReader.start();
/// final result = await reader.readNv21(nv21: bytes, width: w, height: h, sensorOrientation: 90);
/// print(result?.sentence);
/// ```
class MoneyReader {
  MoneyReader._(this._isolate, this._send, this._receive, Stream<Object?> events) {
    _sub = events.listen(_onMessage);
  }

  static const String _dir = 'packages/para_tanima/assets/modeller/';

  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _receive;
  late final StreamSubscription<Object?> _sub;
  Completer<MoneyResult?>? _pending;
  bool _closed = false;

  /// Bir kare işlenirken true. Bu sırada gelen kareler atlanır.
  bool get isBusy => _pending != null;

  /// Modelleri yükler. Uygulama başına bir kez çağırmak yeterlidir.
  static Future<MoneyReader> start({int threads = 6}) async {
    final parts = <TransferableTypedData>[];
    for (final f in MoneyAssets.files) {
      final d = await rootBundle.load('$_dir$f');
      parts.add(TransferableTypedData.fromList(<TypedData>[d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes)]));
      rootBundle.evict('$_dir$f');
    }
    final receive = ReceivePort();
    final events = receive.asBroadcastStream();
    final ready = events.first;
    final iso = await Isolate.spawn(_worker, (receive.sendPort, parts, threads), errorsAreFatal: false, debugName: 'para_tanima');
    final first = await ready;
    if (first is! SendPort) {
      receive.close();
      iso.kill();
      throw StateError('Para tanıma modelleri yüklenemedi: $first');
    }
    return MoneyReader._(iso, first, receive, events);
  }

  /// Kamera karesini okur. Önceki kare bitmediyse beklemeden null döner.
  Future<MoneyResult?> readNv21({
    required Uint8List nv21,
    required int width,
    required int height,
    required int sensorOrientation,
  }) =>
      _ask(<Object>['nv21', TransferableTypedData.fromList(<TypedData>[nv21]), width, height, sensorOrientation]);

  /// JPEG/PNG dosyasının içeriğini okur (deneme ve ölçüm için).
  Future<MoneyResult?> readImage(Uint8List bytes) => _ask(<Object>['img', TransferableTypedData.fromList(<TypedData>[bytes])]);

  Future<MoneyResult?> _ask(List<Object> msg) {
    if (_closed || _pending != null) return Future<MoneyResult?>.value();
    final c = _pending = Completer<MoneyResult?>();
    _send.send(msg);
    return c.future;
  }

  void _onMessage(Object? m) {
    final c = _pending;
    _pending = null;
    if (c == null) return;
    if (m is MoneyResult) {
      c.complete(m);
    } else {
      c.completeError(StateError('Para okunamadı: $m'));
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final c = _pending;
    _pending = null;
    c?.complete(null);
    // Süren hesap bitince isolate modelleri bırakıp kendi kapanır
    _send.send(null);
    await _sub.cancel();
    _receive.close();
    Timer(const Duration(seconds: 10), _isolate.kill);
  }

  static void _worker((SendPort, List<TransferableTypedData>, int) a) {
    final (out, parts, threads) = a;
    final MoneyEngine engine;
    try {
      engine = MoneyEngine(
          MoneyAssets.fromList(<Uint8List>[for (final p in parts) p.materialize().asUint8List()]),
          threads: threads);
    } on Object catch (e) {
      out.send('$e');
      return;
    }
    final port = ReceivePort();
    port.listen((Object? m) {
      if (m is! List<Object>) {
        engine.close();
        port.close();
        return;
      }
      try {
        final bytes = (m[1] as TransferableTypedData).materialize().asUint8List();
        if (m[0] == 'nv21') {
          out.send(engine.readNv21(bytes, m[2] as int, m[3] as int, m[4] as int));
        } else {
          final f = cv.imdecode(bytes, cv.IMREAD_COLOR);
          out.send(engine.readBgr(f));
          f.dispose();
        }
      } on Object catch (e) {
        out.send('$e');
      }
    });
    out.send(port.sendPort);
  }
}
