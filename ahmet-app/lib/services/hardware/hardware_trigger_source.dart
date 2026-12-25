import 'dart:async';

import '../logging/app_logger.dart';
import 'hardware_key_service.dart';

/// Ekrana bakmadan verilen donanım komutları.
enum HardwareTrigger {
  /// Bas-Konuş (sesli komut dinlemeyi aç/kapat).
  pushToTalk,

  /// Aktif modun kısa özeti (çift dokunmanın donanım karşılığı).
  describeScene,

  /// Sonraki mod (sola kaydırma karşılığı).
  nextMode,

  /// Önceki mod (sağa kaydırma karşılığı).
  previousMode,

  /// Süren işi durdur (tuşu basılı tutma).
  stopActive,
}

/// Donanım komutlarının kaynağı (telefon ses tuşu, simülasyon, BLE düğme...).
abstract class HardwareTriggerSource {
  String get name;
  Stream<HardwareTrigger> get triggers;
  Future<void> start();
  Future<void> dispose();
}

/// Telefonun ses tuşu / kulaklık medya tuşu (Kotlin `hardware_keys` kanalı).
class VolumeKeyTriggerSource implements HardwareTriggerSource {
  VolumeKeyTriggerSource({HardwareKeyService? keys})
      : _keys = keys ?? HardwareKeyService();

  final HardwareKeyService _keys;
  final StreamController<HardwareTrigger> _triggers =
      StreamController<HardwareTrigger>.broadcast();
  StreamSubscription<String>? _sub;

  HardwareKeyService get keyService => _keys;

  @override
  String get name => 'ses tuşu';

  @override
  Stream<HardwareTrigger> get triggers => _triggers.stream;

  /// Kotlin tarafının gönderdiği eylem adını komuta çevirir.
  static HardwareTrigger? mapAction(String action) {
    switch (action) {
      case 'push_to_talk':
        return HardwareTrigger.pushToTalk;
      case 'describe_scene':
        return HardwareTrigger.describeScene;
      case 'next_mode':
        return HardwareTrigger.nextMode;
      case 'previous_mode':
        return HardwareTrigger.previousMode;
      case 'stop_active':
        return HardwareTrigger.stopActive;
    }
    return null;
  }

  @override
  Future<void> start() async {
    _keys.initialize();
    _sub ??= _keys.events.listen((action) {
      final trigger = mapAction(action);
      if (trigger == null) {
        log.warning('DonanımTuş', 'Bilinmeyen tuş eylemi: $action');
        return;
      }
      if (!_triggers.isClosed) _triggers.add(trigger);
    });
  }

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await _keys.dispose();
    await _triggers.close();
  }
}

/// Fiziksel prototip olmadan donanım düğmesini taklit eder
/// (testler, geliştirici paneli, dokunma simülasyonu).
class SimulatedTriggerSource implements HardwareTriggerSource {
  final StreamController<HardwareTrigger> _triggers =
      StreamController<HardwareTrigger>.broadcast();

  @override
  String get name => 'simülasyon';

  @override
  Stream<HardwareTrigger> get triggers => _triggers.stream;

  /// Donanım düğmesine basılmış gibi komut üretir.
  void simulate(HardwareTrigger trigger) {
    if (!_triggers.isClosed) _triggers.add(trigger);
  }

  @override
  Future<void> start() async {}

  @override
  Future<void> dispose() => _triggers.close();
}

/// BLE düğme (iskelet). **Donanımda test edilmedi; BLE eklentisi henüz bağlı değil.**
///
/// `firmware-esp32` bugün Klasik Bluetooth SPP kullanıyor. iOS Klasik SPP'ye
/// izin vermediği için düğme ileride BLE GATT bildirimiyle gelecek.
/// Önerilen protokol: tek baytlık bildirim — `0x01` Bas-Konuş, `0x02` özet,
/// `0x03` sonraki mod, `0x04` önceki mod. BLE katmanı gelen her bildirimi
/// [handleNotification] ile buraya iletir.
class BleTriggerSource implements HardwareTriggerSource {
  final StreamController<HardwareTrigger> _triggers =
      StreamController<HardwareTrigger>.broadcast();

  @override
  String get name => 'BLE düğme';

  @override
  Stream<HardwareTrigger> get triggers => _triggers.stream;

  static HardwareTrigger? decode(List<int> payload) {
    if (payload.isEmpty) return null;
    switch (payload.first) {
      case 0x01:
        return HardwareTrigger.pushToTalk;
      case 0x02:
        return HardwareTrigger.describeScene;
      case 0x03:
        return HardwareTrigger.nextMode;
      case 0x04:
        return HardwareTrigger.previousMode;
    }
    return null;
  }

  /// BLE karakteristik bildirimi geldiğinde çağrılır.
  void handleNotification(List<int> payload) {
    final trigger = decode(payload);
    if (trigger == null) {
      log.warning('BLE', 'Tanınmayan düğme bildirimi (${payload.length} bayt)');
      return;
    }
    if (!_triggers.isClosed) _triggers.add(trigger);
  }

  @override
  Future<void> start() async {
    log.info('BLE', 'BLE düğme iskeleti: tarama henüz uygulanmadı');
  }

  @override
  Future<void> dispose() => _triggers.close();
}

/// Birden çok kaynağı tek komut akışında birleştirir; çok hızlı tekrarlanan
/// aynı komutu (tuş sıçraması) [debounce] içinde bir kez geçirir.
class HardwareTriggerHub {
  HardwareTriggerHub({
    required this.sources,
    this.debounce = const Duration(milliseconds: 250),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Dinlenen kaynaklar (sırayla başlatılır).
  final List<HardwareTriggerSource> sources;
  final Duration debounce;
  final DateTime Function() _clock;
  final StreamController<HardwareTrigger> _triggers =
      StreamController<HardwareTrigger>.broadcast();
  final List<StreamSubscription<HardwareTrigger>> _subs =
      <StreamSubscription<HardwareTrigger>>[];
  final Map<HardwareTrigger, DateTime> _lastAt = <HardwareTrigger, DateTime>{};

  Stream<HardwareTrigger> get triggers => _triggers.stream;

  T? sourceOf<T extends HardwareTriggerSource>() {
    for (final s in sources) {
      if (s is T) return s;
    }
    return null;
  }

  Future<void> start() async {
    for (final source in sources) {
      _subs.add(source.triggers.listen((t) => _forward(source, t)));
      try {
        await source.start();
      } catch (e, st) {
        log.warning('DonanımTuş', '${source.name} başlatılamadı', e, st);
      }
    }
  }

  void _forward(HardwareTriggerSource source, HardwareTrigger trigger) {
    final now = _clock();
    final last = _lastAt[trigger];
    if (last != null && now.difference(last) < debounce) return;
    _lastAt[trigger] = now;
    log.debug('DonanımTuş', '${source.name}: ${trigger.name}');
    if (!_triggers.isClosed) _triggers.add(trigger);
  }

  Future<void> dispose() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    for (final source in sources) {
      await source.dispose();
    }
    await _triggers.close();
  }
}
