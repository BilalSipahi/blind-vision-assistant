import 'dart:async';

import 'package:blindvision/services/vision/frame_source.dart';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _back = CameraDescription(
  name: '0',
  lensDirection: CameraLensDirection.back,
  sensorOrientation: 90,
);

class _FakeController extends CameraController {
  _FakeController(this._ready)
    : super(_back, ResolutionPreset.high, enableAudio: false);

  final Future<void> _ready;
  int streams = 0;
  bool disposed = false;

  @override
  Future<void> initialize() async {
    await _ready;
    value = value.copyWith(isInitialized: true);
  }

  @override
  Future<void> lockCaptureOrientation([DeviceOrientation? orientation]) async {}

  @override
  Future<void> setFocusMode(FocusMode mode) async {}

  @override
  Future<void> setExposureMode(ExposureMode mode) async {}

  @override
  Future<void> startImageStream(
    onLatestImageAvailable onAvailable, {
    ImageFormatGroup? imageFormatGroup,
  }) async {
    streams++;
    value = value.copyWith(isStreamingImages: true);
  }

  @override
  Future<void> stopImageStream() async {
    value = value.copyWith(isStreamingImages: false);
  }

  @override
  // ignore: must_call_super
  Future<void> dispose() async => disposed = true;
}

void main() {
  late List<_FakeController> made;
  late Completer<void> ready;
  late PhoneCameraFrameSource source;

  setUp(() {
    made = <_FakeController>[];
    ready = Completer<void>();
    source = PhoneCameraFrameSource(
      listCameras: () async => const <CameraDescription>[_back],
      createController: (_, _) {
        final c = _FakeController(ready.future);
        made.add(c);
        return c;
      },
    );
  });

  test('açılış ve ön plana dönüş aynı anda isterse kamera bir kez kurulur', () async {
    final both = Future.wait(<Future<void>>[source.start(), source.start()]);
    await pumpEventQueue();
    ready.complete();
    await both;
    expect(made, hasLength(1));
    expect(made.single.streams, 1);
    expect(source.isRunning, isTrue);
  });

  test('kurulum sürerken bırakılan kamera açık kalmaz', () async {
    final start = source.start();
    await pumpEventQueue();
    final release = source.release();
    ready.complete();
    await Future.wait(<Future<void>>[start, release]);
    expect(made.single.disposed, isTrue);
    expect(source.controller, isNull);
    expect(source.isRunning, isFalse);
  });

  test('başarısız kurulumdan sonra yeniden denenebilir', () async {
    final start = source.start();
    final failed = expectLater(start, throwsStateError);
    await pumpEventQueue();
    ready.completeError(StateError('meşgul'));
    await failed;
    expect(made.single.disposed, isTrue);

    ready = Completer<void>()..complete();
    await source.start();
    expect(made, hasLength(2));
    expect(source.isRunning, isTrue);
  });
}
