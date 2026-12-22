import 'dart:io';

import 'package:audio_session/audio_session.dart' show AudioInterruptionType;
import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/audio_interruption_service.dart';
import 'package:blindvision/services/logging/app_logger.dart';
import 'package:blindvision/services/permissions/permission_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';

class _MemorySink implements LogSink {
  final List<String> lines = <String>[];

  @override
  Future<void> write(String line) async => lines.add(line);

  @override
  Future<void> flush() async {}
}

class _FakeGateway implements PermissionGateway {
  _FakeGateway(this.statuses);

  final Map<Permission, PermissionStatus> statuses;
  int openSettingsCount = 0;
  bool throwOnRequest = false;

  @override
  Future<Map<Permission, PermissionStatus>> request(List<Permission> permissions) async {
    if (throwOnRequest) throw StateError('platform hatası');
    return {for (final p in permissions) p: statuses[p] ?? PermissionStatus.granted};
  }

  @override
  Future<PermissionStatus> status(Permission permission) async =>
      statuses[permission] ?? PermissionStatus.granted;

  @override
  Future<bool> openSettings() async {
    openSettingsCount++;
    return true;
  }
}

void main() {
  group('AppLogger', () {
    test('seviye filtresi uygular, satırı biçimler ve gizli verileri maskeler', () {
      final sink = _MemorySink();
      final logger = AppLogger(
        sink: sink,
        minLevel: LogLevel.info,
        mirrorToConsole: false,
        clock: () => DateTime(2026, 12, 22, 9, 30, 15, 123, 456),
      );

      logger.debug('Test', 'görünmemeli');
      logger.info('Konuşma', 'Komut alındı: "beni eve götür"');
      logger.warning('Konum', 'Konum güncellendi 41.0369, 28.98512');
      logger.error('Kamera', 'Açılamadı', StateError('meşgul'));

      expect(sink.lines, hasLength(3));
      expect(sink.lines[0], startsWith('2026-12-22T09:30:15.123456 I/Konuşma: '));
      expect(sink.lines[0], contains('"<metin>"'));
      expect(sink.lines[0], isNot(contains('eve')));
      expect(sink.lines[1], isNot(contains('41.0369')));
      expect(sink.lines[1], contains('<sayı>'));
      expect(sink.lines[2], contains('E/Kamera'));
      expect(sink.lines[2], contains('StateError'));
    });

    test('aynı uyarı 10 sn içinde tekrar yazılmaz; bastırılanlar sayılır', () {
      final sink = _MemorySink();
      var now = DateTime(2026, 12, 22, 9, 30);
      final logger = AppLogger(sink: sink, mirrorToConsole: false, clock: () => now);

      for (var i = 0; i < 30; i++) {
        logger.warning('YOLO', 'detectCameraFrame başarısız');
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(sink.lines, hasLength(1));

      now = now.add(const Duration(seconds: 10));
      logger.warning('YOLO', 'detectCameraFrame başarısız');
      expect(sink.lines, hasLength(2));
      expect(sink.lines[1], contains('+29 tekrar bastırıldı'));
    });

    test('dosya hedefi sınırı aşınca döndürür; diskte en fazla iki dosya kalır', () async {
      final dir = await Directory.systemTemp.createTemp('bv_log_test');
      addTearDown(() => dir.delete(recursive: true));
      final sink = RotatingFileLogSink(directory: dir, maxBytes: 200);

      for (var i = 0; i < 40; i++) {
        await sink.write('satır $i ${'x' * 20}');
      }
      await sink.flush();

      expect(sink.currentFile.existsSync(), isTrue);
      expect(sink.rotatedFile.existsSync(), isTrue);
      expect(sink.currentFile.lengthSync(), lessThanOrEqualTo(200));
      expect(sink.rotatedFile.lengthSync(), lessThanOrEqualTo(200));
      expect(dir.listSync(), hasLength(2));
      expect(sink.currentFile.readAsStringSync(), contains('satır 39'));
    });
  });

  group('PermissionService', () {
    test('verilmeyen izinler önce kritik olanlar sıralanır ve sorun + çözüm söylenir', () async {
      final service = PermissionService(
        gateway: _FakeGateway(<Permission, PermissionStatus>{
          Permission.locationWhenInUse: PermissionStatus.denied,
          Permission.microphone: PermissionStatus.denied,
        }),
      );

      final issues = await service.requestAll();

      expect(issues.map((i) => i.permission), <AppPermission>[
        AppPermission.microphone,
        AppPermission.location,
      ]);
      expect(issues.first.spokenProblem, contains('Mikrofon izni yok'));
      expect(issues.first.spokenFix, contains('yeniden aç'));
      final summary = PermissionService.spokenSummary(issues)!;
      expect(summary, contains('Mikrofon'));
      expect(summary, contains('Konum'));
      expect(PermissionService.spokenSummary(const <PermissionIssue>[]), isNull);
    });

    test('kalıcı ret ayarlardan açmayı söyler; kritik kalıcı retlerde ayarlar oturumda bir kez açılır', () async {
      final gateway = _FakeGateway(<Permission, PermissionStatus>{
        Permission.camera: PermissionStatus.permanentlyDenied,
      });
      final service = PermissionService(gateway: gateway);

      final issues = await service.requestAll();
      expect(issues.single.permission, AppPermission.camera);
      expect(issues.single.needsSettings, isTrue);
      expect(issues.single.spokenFix, contains('ayarları aç de'));

      expect(await service.openSettingsForCriticalIfNeeded(issues), isTrue);
      expect(await service.openSettingsForCriticalIfNeeded(issues), isFalse);
      expect(gateway.openSettingsCount, 1);
    });

    test('kritik olmayan kalıcı ret ayarları kendiliğinden açmaz', () async {
      final gateway = _FakeGateway(<Permission, PermissionStatus>{
        Permission.bluetoothScan: PermissionStatus.permanentlyDenied,
      });
      final service = PermissionService(gateway: gateway);

      final issues = await service.requestAll();
      expect(issues.single.permission, AppPermission.bluetooth);
      expect(await service.openSettingsForCriticalIfNeeded(issues), isFalse);
      expect(gateway.openSettingsCount, 0);
    });

    test('izin isteme hatası sessiz kalmaz; durumlar tek tek okunur', () async {
      final gateway = _FakeGateway(<Permission, PermissionStatus>{
        Permission.camera: PermissionStatus.denied,
      })..throwOnRequest = true;
      final issues = await PermissionService(gateway: gateway).requestAll();
      expect(issues.single.permission, AppPermission.camera);
    });

    test('ayarlardan sonradan verilen izin checkAll ile görülür', () async {
      final gateway = _FakeGateway(<Permission, PermissionStatus>{
        Permission.camera: PermissionStatus.permanentlyDenied,
      });
      final service = PermissionService(gateway: gateway);
      expect(await service.isGranted(AppPermission.camera), isFalse);

      gateway.statuses[Permission.camera] = PermissionStatus.granted;
      expect(await service.checkAll(), isEmpty);
      expect(await service.isGranted(AppPermission.camera), isTrue);
    });

    test('"ayarları aç" sesli komutu geliştirici panelinden ayrıdır', () {
      expect(
        VoiceCommandRouter.parse('Ayarları aç').type,
        VoiceCommandType.openAppSettings,
      );
      expect(
        VoiceCommandRouter.parse('İzinleri aç').type,
        VoiceCommandType.openAppSettings,
      );
      expect(
        VoiceCommandRouter.parse('Ayar panelini aç').type,
        VoiceCommandType.openDeveloperPanel,
      );
    });
  });

  group('Çağrı ve ses kesintileri', () {
    test('çağrı ve iOS kesintisi susturur; ses kısma (duck) susturmaz', () {
      final policy = AudioInterruptionPolicy();
      expect(policy.suspended, isFalse);

      expect(policy.updateSystemInterruption(begin: true, type: AudioInterruptionType.duck), isFalse);
      expect(policy.suspended, isFalse);

      expect(policy.updateCallState(true), isTrue);
      expect(policy.reason, AudioSuspendReason.phoneCall);
      expect(policy.updateCallState(true), isFalse);

      expect(policy.updateSystemInterruption(begin: true, type: AudioInterruptionType.pause), isFalse);
      expect(policy.updateCallState(false), isFalse);
      expect(policy.reason, AudioSuspendReason.systemInterruption);
      expect(policy.updateSystemInterruption(begin: false, type: AudioInterruptionType.pause), isTrue);
      expect(policy.suspended, isFalse);
    });

    test('servis çağrı başlayınca ve bitince olay yayar', () async {
      var inCall = false;
      final service = AudioInterruptionService(
        isInCall: () async => inCall,
        useSystemInterruptions: false,
        pollInterval: const Duration(hours: 1),
      );
      final changes = <bool>[];
      final sub = service.changes.listen((c) => changes.add(c.suspended));

      await service.pollNow();
      inCall = true;
      await service.pollNow();
      await service.pollNow();
      inCall = false;
      await service.pollNow();
      await Future<void>.delayed(Duration.zero);

      expect(changes, <bool>[true, false]);
      await sub.cancel();
      await service.dispose();
    });

    test('askıdayken koordinatör hiçbir sesi çalmaz ve meşgul görünür; açılınca devam eder', () async {
      final spoken = <String>[];
      var speaking = false;
      var sonar = 0;
      final coordinator = AudioCoordinator(
        onSpeak: (text, {required bool force}) async {
          speaking = true;
          spoken.add(text);
          return SpeakOutcome.started;
        },
        onStopSpeech: () async => speaking = false,
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async => sonar++,
        onStopSonar: () async {},
      );

      await coordinator.speak('Önünde masa.', priority: AudioPriority.normalAnnouncement);
      await coordinator.suspendOutput();
      expect(speaking, isFalse, reason: 'askıya alınınca konuşma kesilir');
      expect(coordinator.isSpeechBusy, isTrue);
      expect(coordinator.isCriticalSpeechBusy, isTrue);

      const critical = ObstacleAlert(
        objectLabel: 'sandalye',
        distanceCm: 70,
        azimuth: 0,
        directionText: 'Önünde',
        urgency: AlertUrgency.critical,
        shouldSpeak: true,
        shouldVibrate: true,
        shouldPlaySonar: true,
        isUltrasonicFused: false,
        isTransparentObstacleWarning: false,
        spokenMessage: 'Dikkat, önünde sandalye.',
      );
      expect(await coordinator.handleObstacleAlert(critical), isFalse);
      expect(
        await coordinator.speak('Mod değişti.', priority: AudioPriority.userInteraction),
        isFalse,
      );
      expect(sonar, 0);

      coordinator.resumeOutput();
      expect(coordinator.isOutputSuspended, isFalse);
      expect(await coordinator.handleObstacleAlert(critical), isTrue);
      expect(spoken, <String>['Önünde masa.', 'Dikkat, önünde sandalye.']);
    });
  });
}
