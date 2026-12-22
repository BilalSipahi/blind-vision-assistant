import 'dart:io';

import 'package:permission_handler/permission_handler.dart';

import '../logging/app_logger.dart';

/// Uygulamanın ihtiyaç duyduğu izin grupları.
enum AppPermission {
  /// Engel, para ve metin tanıma için zorunlu.
  camera(critical: true),

  /// Sesli komutlar için zorunlu.
  microphone(critical: true),

  /// "Neredeyim" ve yol tarifi için.
  location(critical: false),

  /// ESP32 mesafe sensörü için (Android 12+ bağlan + tara).
  bluetooth(critical: false),

  /// Android 13+: ekran kapalıyken çalışan ön plan servisinin bildirimi ve
  /// "Durdur" düğmesi için. iOS'ta ön plan servisi olmadığı için istenmez.
  notifications(critical: false);

  const AppPermission({required this.critical});

  /// Uygulamanın temel işi bu izin olmadan yapılamıyorsa `true`.
  final bool critical;

  List<Permission> get platformPermissions {
    switch (this) {
      case AppPermission.camera:
        return <Permission>[Permission.camera];
      case AppPermission.microphone:
        return <Permission>[Permission.microphone];
      case AppPermission.location:
        return <Permission>[Permission.locationWhenInUse];
      case AppPermission.bluetooth:
        return <Permission>[
          Permission.bluetoothConnect,
          Permission.bluetoothScan,
        ];
      case AppPermission.notifications:
        return Platform.isAndroid
            ? <Permission>[Permission.notification]
            : const <Permission>[];
    }
  }
}

/// İzin işlemlerinin platform tarafı (testte sahte sürümüyle değiştirilir).
abstract class PermissionGateway {
  Future<Map<Permission, PermissionStatus>> request(
    List<Permission> permissions,
  );
  Future<PermissionStatus> status(Permission permission);
  Future<bool> openSettings();
}

class PermissionHandlerGateway implements PermissionGateway {
  const PermissionHandlerGateway();

  @override
  Future<Map<Permission, PermissionStatus>> request(
    List<Permission> permissions,
  ) => permissions.request();

  @override
  Future<PermissionStatus> status(Permission permission) => permission.status;

  @override
  Future<bool> openSettings() => openAppSettings();
}

/// Verilmemiş bir iznin sesli açıklaması.
class PermissionIssue {
  const PermissionIssue({required this.permission, required this.status});

  final AppPermission permission;
  final PermissionStatus status;

  /// Kullanıcı tekrar sorulsa bile izin veremiyor; yalnızca ayarlardan açılabilir.
  bool get needsSettings =>
      status == PermissionStatus.permanentlyDenied ||
      status == PermissionStatus.restricted;

  /// Sorunun ne olduğu ve neyin çalışmayacağı.
  String get spokenProblem {
    switch (permission) {
      case AppPermission.camera:
        return 'Kamera izni yok, engelleri ve parayı göremiyorum.';
      case AppPermission.microphone:
        return 'Mikrofon izni yok, sesli komutlarını duyamıyorum.';
      case AppPermission.location:
        return 'Konum izni yok, neredeyim ve yol tarifi çalışmaz.';
      case AppPermission.bluetooth:
        return 'Bluetooth izni yok, mesafe sensörüne bağlanamam.';
      case AppPermission.notifications:
        return 'Bildirim izni yok. Ekran kapalıyken de çalışırım ama bunu bildirim çubuğunda göremez, oradan durduramazsın.';
    }
  }

  /// Kullanıcının ne yapması gerektiği.
  String get spokenFix {
    if (status == PermissionStatus.restricted) {
      return 'Bu izin cihaz kısıtlaması nedeniyle kapalı; cihaz yöneticisinden açılması gerekiyor.';
    }
    if (needsSettings) {
      return 'Telefon ayarlarında BlindVision, İzinler bölümünden açabilirsin. Ayarları açmak için ayarları aç de.';
    }
    return 'İzni vermek için uygulamayı kapatıp yeniden aç ve sorulduğunda izin ver.';
  }

  String get spokenMessage => '$spokenProblem $spokenFix';
}

/// İzinleri ister, sonuçları değerlendirir ve sesli açıklama üretir.
class PermissionService {
  PermissionService({PermissionGateway? gateway})
    : _gateway = gateway ?? const PermissionHandlerGateway();

  static const String _tag = 'İzin';

  final PermissionGateway _gateway;
  bool _settingsOpenedThisSession = false;

  /// Tüm temel izinleri ister ve verilmeyenleri (önce kritik olanlar) döner.
  Future<List<PermissionIssue>> requestAll() async {
    final all = <Permission>[
      for (final p in AppPermission.values) ...p.platformPermissions,
    ];
    Map<Permission, PermissionStatus> results;
    try {
      results = await _gateway.request(all);
    } catch (e, st) {
      log.error(_tag, 'İzinler istenemedi', e, st);
      results = <Permission, PermissionStatus>{};
      for (final p in all) {
        results[p] = await _safeStatus(p);
      }
    }
    return _issuesFrom(results);
  }

  /// İzin durumlarını sormadan yeniden okur (ör. ayarlardan dönünce).
  Future<List<PermissionIssue>> checkAll() async {
    final results = <Permission, PermissionStatus>{};
    for (final app in AppPermission.values) {
      for (final p in app.platformPermissions) {
        results[p] = await _safeStatus(p);
      }
    }
    return _issuesFrom(results);
  }

  Future<bool> isGranted(AppPermission permission) async {
    for (final p in permission.platformPermissions) {
      if (!_isUsable(await _safeStatus(p))) return false;
    }
    return true;
  }

  /// Uygulama ayarlarını açar.
  Future<bool> openSettings() async {
    try {
      final opened = await _gateway.openSettings();
      if (!opened) log.warning(_tag, 'Uygulama ayarları açılamadı');
      return opened;
    } catch (e, st) {
      log.error(_tag, 'Uygulama ayarları açılamadı', e, st);
      return false;
    }
  }

  /// Kritik bir izin kalıcı olarak reddedildiyse ayarları **oturum başına bir kez**
  /// kendiliğinden açar. Açıldıysa `true` döner.
  Future<bool> openSettingsForCriticalIfNeeded(
    List<PermissionIssue> issues,
  ) async {
    if (_settingsOpenedThisSession) return false;
    final mustOpen = issues.any(
      (i) =>
          i.permission.critical &&
          i.status == PermissionStatus.permanentlyDenied,
    );
    if (!mustOpen) return false;
    _settingsOpenedThisSession = true;
    return openSettings();
  }

  /// Sorunları tek bir sesli mesajda birleştirir (yoksa `null`).
  static String? spokenSummary(List<PermissionIssue> issues) {
    if (issues.isEmpty) return null;
    return issues.map((i) => i.spokenMessage).join(' ');
  }

  Future<PermissionStatus> _safeStatus(Permission p) async {
    try {
      return await _gateway.status(p);
    } catch (e, st) {
      log.warning(_tag, 'İzin durumu okunamadı: $p', e, st);
      return PermissionStatus.denied;
    }
  }

  static bool _isUsable(PermissionStatus s) =>
      s == PermissionStatus.granted ||
      s == PermissionStatus.limited ||
      s == PermissionStatus.provisional;

  List<PermissionIssue> _issuesFrom(Map<Permission, PermissionStatus> results) {
    final issues = <PermissionIssue>[];
    for (final app in AppPermission.values) {
      PermissionStatus? worst;
      for (final p in app.platformPermissions) {
        final s = results[p] ?? PermissionStatus.denied;
        if (_isUsable(s)) continue;
        if (worst == null || _severity(s) > _severity(worst)) worst = s;
      }
      if (worst != null) {
        issues.add(PermissionIssue(permission: app, status: worst));
        log.warning(_tag, '${app.name} izni yok (${worst.name})');
      }
    }
    issues.sort((a, b) {
      if (a.permission.critical == b.permission.critical) {
        return a.permission.index.compareTo(b.permission.index);
      }
      return a.permission.critical ? -1 : 1;
    });
    return issues;
  }

  static int _severity(PermissionStatus s) {
    switch (s) {
      case PermissionStatus.restricted:
        return 3;
      case PermissionStatus.permanentlyDenied:
        return 2;
      case PermissionStatus.denied:
        return 1;
      default:
        return 0;
    }
  }
}
