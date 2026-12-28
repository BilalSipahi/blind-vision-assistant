import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../logging/app_logger.dart';

/// Bir görüntü düzlemi (YUV420'de Y, U veya V).
class FramePlane {
  const FramePlane({
    required this.bytes,
    required this.bytesPerRow,
    this.bytesPerPixel,
  });

  final Uint8List bytes;
  final int bytesPerRow;
  final int? bytesPerPixel;
}

/// Kaynaktan bağımsız tek kamera karesi.
///
/// Telefon kamerası YUV420 düzlemleri, ESP32-CAM ise JPEG baytları üretir.
/// YOLO ve OCR servisleri yalnızca bu tipi görür; kameranın nereden geldiğini bilmez.
class VisionFrame {
  const VisionFrame.yuv420({
    required this.width,
    required this.height,
    required this.rotation,
    required List<FramePlane> planes,
    this.rawFormat,
  })  : yuvPlanes = planes,
        jpegBytes = null;

  const VisionFrame.jpeg({
    required Uint8List bytes,
    this.width = 0,
    this.height = 0,
    this.rotation = 0,
  })  : jpegBytes = bytes,
        yuvPlanes = null,
        rawFormat = null;

  factory VisionFrame.fromCameraImage(CameraImage image, {required int rotation}) {
    return VisionFrame.yuv420(
      width: image.width,
      height: image.height,
      rotation: rotation,
      rawFormat: image.format.raw,
      planes: <FramePlane>[
        for (final p in image.planes)
          FramePlane(
            bytes: p.bytes,
            bytesPerRow: p.bytesPerRow,
            bytesPerPixel: p.bytesPerPixel,
          ),
      ],
    );
  }

  final int width;
  final int height;

  /// Sensör yönü (derece): 0, 90, 180, 270.
  final int rotation;

  final List<FramePlane>? yuvPlanes;
  final Uint8List? jpegBytes;

  /// Tek düzlemli karelerde platform piksel biçimi (ör. iOS BGRA).
  final Object? rawFormat;

  bool get isJpeg => jpegBytes != null;

  /// Android Camera2 YUV_420_888 (3 düzlem) mi?
  bool get isYuv420 => (yuvPlanes?.length ?? 0) >= 3;
}

/// Kamera karelerinin kaynağı (telefon kamerası, ESP32-CAM, ...).
abstract class FrameSource {
  /// Kayıtlarda görünen kısa ad.
  String get name;

  bool get isRunning;

  /// Kareler geldikçe yayılır (geniş yayın).
  Stream<VisionFrame> get frames;

  Future<void> start();
  Future<void> stop();
  Future<void> dispose();
}

/// 1. uygulama: telefonun arka kamerası.
///
/// Önizleme için [controller] dışarı açıktır; fener ve tek kare çekim de buradan yapılır.
class PhoneCameraFrameSource implements FrameSource {
  PhoneCameraFrameSource({
    this.resolution = ResolutionPreset.high,
    this._listCameras = availableCameras,
    this._createController = _defaultController,
  });

  static CameraController _defaultController(
    CameraDescription camera,
    ResolutionPreset resolution,
  ) => CameraController(
    camera,
    resolution,
    enableAudio: false,
    // En hızlı model saniyede birkaç kare işler; fazlası yalnızca kopyalanıp
    // atılır ve işlemciyi modellerden alır. Bilal'in para uygulaması da 15 kullanır.
    fps: 15,
    imageFormatGroup: ImageFormatGroup.yuv420,
  );

  static const String _tag = 'Kamera';

  final ResolutionPreset resolution;
  final Future<List<CameraDescription>> Function() _listCameras;
  final CameraController Function(CameraDescription, ResolutionPreset) _createController;

  /// Süren kurulum. Açılış ile ön plana dönüş aynı anda kamera isteyebilir;
  /// ikinci bir kurulum başlarsa Android ikisini de reddeder.
  Future<void>? _initializing;
  final StreamController<VisionFrame> _frames =
      StreamController<VisionFrame>.broadcast();

  CameraController? _controller;
  CameraDescription? _camera;
  bool _isStreaming = false;

  @override
  String get name => 'telefon kamerası';

  CameraController? get controller => _controller;
  bool get isInitialized => _controller?.value.isInitialized ?? false;

  @override
  bool get isRunning => _isStreaming;

  @override
  Stream<VisionFrame> get frames => _frames.stream;

  /// Kamerayı (gerekiyorsa) kurar. Kamera yoksa [StateError] fırlatır.
  Future<void> initialize() {
    final running = _initializing;
    if (running != null) return running;
    if (isInitialized) return Future<void>.value();
    late final Future<void> setup;
    setup = _setUp().whenComplete(() {
      if (identical(_initializing, setup)) _initializing = null;
    });
    return _initializing = setup;
  }

  Future<void> _setUp() async {
    final cameras = await _listCameras();
    if (cameras.isEmpty) {
      throw StateError('Cihazda kullanılabilir kamera bulunamadı.');
    }
    _camera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = _createController(_camera!, resolution);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
    _controller = controller;

    // Netlik ve sabit dikey piksel oranı için sürekli oto-odak, oto-pozlama ve dikey kilit
    try {
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
    } catch (e, st) {
      log.warning(_tag, 'Yön kilidi ayarlanamadı', e, st);
    }
    try {
      await controller.setFocusMode(FocusMode.auto);
    } catch (e, st) {
      log.warning(_tag, 'Odak modu ayarlanamadı', e, st);
    }
    try {
      await controller.setExposureMode(ExposureMode.auto);
    } catch (e, st) {
      log.warning(_tag, 'Pozlama modu ayarlanamadı', e, st);
    }
  }

  @override
  Future<void> start() async {
    await initialize();
    final controller = _controller;
    if (controller == null || _isStreaming) return;
    if (controller.value.isStreamingImages) {
      _isStreaming = true;
      return;
    }
    _isStreaming = true;
    final rotation = _camera?.sensorOrientation ?? 90;
    await controller.startImageStream((CameraImage image) {
      if (_frames.isClosed) return;
      _frames.add(VisionFrame.fromCameraImage(image, rotation: rotation));
    });
  }

  @override
  Future<void> stop() async {
    final controller = _controller;
    if (controller == null || !_isStreaming) return;
    _isStreaming = false;
    try {
      await controller.stopImageStream();
    } catch (e, st) {
      log.warning(_tag, 'Görüntü akışı durdurulamadı', e, st);
    }
  }

  /// Kamerayı tamamen bırakır (arka plana geçiş). Denetleyici önce `null`
  /// yapılır ki arayüz serbest bırakılmış denetleyiciyi çizmesin.
  Future<void> release() async {
    // Yarım kalan kurulum bırakıldıktan sonra kamerayı açık bırakmasın.
    if (_initializing case final running?) {
      try {
        await running;
      } catch (_) {
        // Hatayı kurulumu isteyen bildirir.
      }
    }
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    _isStreaming = false;
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (e, st) {
      log.warning(_tag, 'Bırakırken görüntü akışı durdurulamadı', e, st);
    }
    try {
      await controller.dispose();
    } catch (e, st) {
      log.warning(_tag, 'Kamera denetleyicisi kapatılamadı', e, st);
    }
  }

  @override
  Future<void> dispose() async {
    await release();
    await _frames.close();
  }
}

/// MJPEG akışını tek tek JPEG karelerine ayıran saf ayrıştırıcı.
///
/// `multipart/x-mixed-replace` sınır başlıklarına güvenmez; JPEG başlangıç
/// (`FF D8`) ve bitiş (`FF D9`) işaretlerini arar. Böylece farklı ESP32-CAM
/// yazılımlarının sınır adlarından bağımsız çalışır.
class MjpegFrameParser {
  MjpegFrameParser({this.maxFrameBytes = 2 * 1024 * 1024});

  /// Bu boyutu aşan yarım kare atılır (bozuk akış belleği şişirmesin).
  final int maxFrameBytes;

  final BytesBuilder _buffer = BytesBuilder(copy: false);

  /// Gelen parçayı ekler ve tamamlanan JPEG karelerini döner.
  List<Uint8List> addChunk(List<int> chunk) {
    _buffer.add(chunk);
    var data = _buffer.takeBytes();
    final frames = <Uint8List>[];

    var searchFrom = 0;
    while (true) {
      final start = _indexOf(data, 0xD8, searchFrom);
      if (start < 0) {
        // Başlangıç yoksa yalnızca son bayt (yarım FF olabilir) tutulur.
        data = data.isNotEmpty && data.last == 0xFF
            ? Uint8List.fromList(<int>[0xFF])
            : Uint8List(0);
        break;
      }
      final end = _indexOf(data, 0xD9, start + 2);
      if (end < 0) {
        data = Uint8List.sublistView(data, start);
        break;
      }
      frames.add(Uint8List.fromList(Uint8List.sublistView(data, start, end + 2)));
      searchFrom = end + 2;
      if (searchFrom >= data.length) {
        data = Uint8List(0);
        break;
      }
    }

    if (data.length > maxFrameBytes) {
      log.warning('MJPEG', 'Yarım kare sınırı aştı, atıldı (${data.length} bayt)');
      data = Uint8List(0);
    }
    _buffer.add(data);
    return frames;
  }

  /// `FF <marker>` dizisinin ilk baytının konumu.
  static int _indexOf(Uint8List data, int marker, int from) {
    for (var i = from; i < data.length - 1; i++) {
      if (data[i] == 0xFF && data[i + 1] == marker) return i;
    }
    return -1;
  }
}

/// 2. uygulama (iskelet): ESP32-CAM MJPEG akışı (ör. `http://192.168.4.1:81/stream`).
///
/// **Donanımda test edilmedi.** Fiziksel prototip yok; ayrıştırıcı birim
/// testleriyle doğrulandı. Bağlantı koparsa [reconnectDelay] sonra yeniden dener.
class Esp32MjpegFrameSource implements FrameSource {
  Esp32MjpegFrameSource({
    required this.streamUri,
    this.rotation = 0,
    this.reconnectDelay = const Duration(seconds: 3),
    HttpClient Function()? httpClientFactory,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const String _tag = 'ESP32CAM';

  final Uri streamUri;
  final int rotation;
  final Duration reconnectDelay;
  final HttpClient Function() _httpClientFactory;
  final StreamController<VisionFrame> _frames =
      StreamController<VisionFrame>.broadcast();

  HttpClient? _client;
  StreamSubscription<List<int>>? _sub;
  Timer? _reconnectTimer;
  bool _wantRunning = false;

  @override
  String get name => 'ESP32-CAM';

  @override
  bool get isRunning => _sub != null;

  @override
  Stream<VisionFrame> get frames => _frames.stream;

  @override
  Future<void> start() async {
    _wantRunning = true;
    await _connect();
  }

  Future<void> _connect() async {
    if (!_wantRunning || _sub != null) return;
    final parser = MjpegFrameParser();
    try {
      final client = _client ??= _httpClientFactory()
        ..connectionTimeout = const Duration(seconds: 5);
      final request = await client.getUrl(streamUri);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('ESP32-CAM yanıtı ${response.statusCode}', uri: streamUri);
      }
      log.info(_tag, 'Akış bağlandı');
      _sub = response.listen(
        (chunk) {
          for (final jpeg in parser.addChunk(chunk)) {
            if (_frames.isClosed) return;
            _frames.add(VisionFrame.jpeg(bytes: jpeg, rotation: rotation));
          }
        },
        onError: (Object e, StackTrace st) {
          log.warning(_tag, 'Akış hatası', e, st);
          _scheduleReconnect();
        },
        onDone: () {
          log.warning(_tag, 'Akış kapandı');
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (e, st) {
      log.warning(_tag, 'Akışa bağlanılamadı', e, st);
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _sub = null;
    if (!_wantRunning) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(reconnectDelay, () => unawaited(_connect()));
  }

  @override
  Future<void> stop() async {
    _wantRunning = false;
    _reconnectTimer?.cancel();
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
  }

  @override
  Future<void> dispose() async {
    await stop();
    _client?.close(force: true);
    _client = null;
    await _frames.close();
  }
}
