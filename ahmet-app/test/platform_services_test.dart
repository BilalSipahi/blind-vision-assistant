import 'package:blindvision/services/permissions/permission_service.dart';
import 'package:blindvision/services/platform/guidance_foreground_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.blindvision/foreground_service');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late bool running;
  late bool startResult;

  setUp(() {
    calls = <MethodCall>[];
    running = false;
    startResult = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'start':
          running = startResult;
          return startResult;
        case 'isRunning':
          return running;
        case 'stop':
          running = false;
          return null;
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('GuidanceForegroundService', () {
    test('yalnızca izni verilmiş türlerle başlatır', () async {
      final service = GuidanceForegroundService(
        channel: channel,
        supported: true,
      );
      expect(await service.start(camera: true, microphone: false), isTrue);
      expect(calls.single.arguments, <String, dynamic>{
        'camera': true,
        'microphone': false,
      });
      expect(await service.refreshRunning(), isTrue);

      await service.stop();
      expect(service.isRunning, isFalse);
      expect(calls.last.method, 'stop');
    });

    test('hiçbir izin yoksa platformu hiç çağırmaz', () async {
      final service = GuidanceForegroundService(
        channel: channel,
        supported: true,
      );
      expect(await service.start(camera: false, microphone: false), isFalse);
      expect(calls, isEmpty);
    });

    test('sistem reddederse false döner ve çalışmıyor sayılır', () async {
      startResult = false;
      final service = GuidanceForegroundService(
        channel: channel,
        supported: true,
      );
      expect(await service.start(camera: true, microphone: true), isFalse);
      expect(await service.refreshRunning(), isFalse);
    });

    test('Android dışında hiçbir şey yapmaz', () async {
      final service = GuidanceForegroundService(
        channel: channel,
        supported: false,
      );
      expect(await service.start(camera: true, microphone: true), isFalse);
      expect(await service.refreshRunning(), isFalse);
      await service.stop();
      expect(calls, isEmpty);
    });

    test('bildirimden durdurma olayı yayılır', () async {
      final service = GuidanceForegroundService(
        channel: channel,
        supported: true,
      );
      await service.start(camera: true, microphone: true);
      await service.refreshRunning();
      final stopped = service.stoppedByUser.first;

      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onStoppedByUser'),
        ),
        (_) {},
      );
      await stopped;
      expect(service.isRunning, isFalse);
      await service.dispose();
    });
  });

  test('bildirim izni yalnızca Android\'de istenir ve kritik değildir', () {
    expect(AppPermission.notifications.critical, isFalse);
    // Testler Android dışında çalışır: iOS/masaüstünde istenecek izin yok.
    expect(AppPermission.notifications.platformPermissions, isEmpty);
    expect(
      const PermissionIssue(
        permission: AppPermission.notifications,
        status: PermissionStatus.denied,
      ).spokenProblem,
      contains('Bildirim izni yok'),
    );
  });
}
