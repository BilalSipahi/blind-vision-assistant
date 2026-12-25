import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:para_tanima/para_tanima.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'olcum.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(
    title: 'Para Tanıma',
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(useMaterial3: true),
    home: const MoneyScreen(),
  ));
}

class MoneyScreen extends StatefulWidget {
  const MoneyScreen({super.key});

  @override
  State<MoneyScreen> createState() => _MoneyScreenState();
}

class _MoneyScreenState extends State<MoneyScreen> with WidgetsBindingObserver {
  final FlutterTts _tts = FlutterTts();
  final MoneySession _session = MoneySession();
  MoneyReader? _reader;
  CameraController? _camera;
  MoneyResult? _result;
  String _text = 'Hazırlanıyor';
  bool _torch = false, _ready = false, _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.5);
      await WakelockPlus.enable();
      _reader = await MoneyReader.start();
      // Bilgisayardan ölçüm fotoğrafı konmuşsa önce onlar okunur (geliştirici ölçümü)
      if (await runBatch(_reader!, (s) => _show(s))) return;
      if (!(await Permission.camera.request()).isGranted) {
        _speak('Kamera izni gerekli. Ayarlardan izin verin.');
        return;
      }
      _ready = true;
      await _openCamera();
      _speak('Para tanıma hazır. Paraları üst üste gelmeyecek şekilde yayın. Telefonu otuz santim yukarıda tutun.');
    } on Object catch (e) {
      _speak('Başlatılamadı.');
      debugPrint('$e');
    }
  }

  Future<void> _openCamera() async {
    if (_opening || _camera != null) return;
    _opening = true;
    try {
      await _open();
    } finally {
      _opening = false;
    }
  }

  Future<void> _open() async {
    final cams = await availableCameras();
    final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
    final c = CameraController(back, ResolutionPreset.high, enableAudio: false, fps: 15, imageFormatGroup: ImageFormatGroup.nv21);
    await c.initialize();
    if (!mounted) return c.dispose();
    await c.startImageStream(_onFrame);
    setState(() => _camera = c);
  }

  Future<void> _onFrame(CameraImage image) async {
    final reader = _reader, camera = _camera;
    if (reader == null || camera == null || reader.isBusy) return;
    final nv21 = _nv21(image);
    if (nv21 == null) return;
    try {
      final r = await reader.readNv21(
          nv21: nv21, width: image.width, height: image.height, sensorOrientation: camera.description.sensorOrientation);
      if (r == null || !mounted) return;
      final say = _session.add(r);
      setState(() => _result = r);
      if (say != null) {
        if (!r.isEmpty) unawaited(HapticFeedback.mediumImpact());
        _speak(say);
      }
    } on Object catch (e) {
      debugPrint('$e');
    }
  }

  /// Satır sonu boşluklarını atarak bitişik NV21 üretir.
  static Uint8List? _nv21(CameraImage im) {
    if (im.planes.length != 1) return null;
    final p = im.planes.first, w = im.width, h = im.height, rows = h * 3 ~/ 2;
    if (p.bytesPerRow == w || p.bytesPerRow == 0) return p.bytes;
    if (p.bytes.length < p.bytesPerRow * (rows - 1) + w) return p.bytes.length >= w * rows ? p.bytes : null;
    final o = Uint8List(w * rows);
    for (var y = 0; y < rows; y++) {
      o.setRange(y * w, (y + 1) * w, p.bytes, y * p.bytesPerRow);
    }
    return o;
  }

  void _show(String s) {
    if (mounted) setState(() => _text = s);
  }

  void _speak(String s) {
    _show(s);
    unawaited(_tts.stop().then((_) => _tts.speak(s)));
  }

  Future<void> _toggleTorch() async {
    _torch = !_torch;
    await _camera?.setFlashMode(_torch ? FlashMode.torch : FlashMode.off);
    _speak(_torch ? 'Işık açık.' : 'Işık kapalı.');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      final c = _camera;
      setState(() => _camera = null);
      unawaited(c?.dispose());
      unawaited(_tts.stop());
    } else if (state == AppLifecycleState.resumed && _ready) {
      unawaited(_openCamera().catchError((Object e) => debugPrint('$e')));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_camera?.dispose());
    unawaited(_reader?.close());
    unawaited(_tts.stop());
    super.dispose();
  }

  Widget _button(String label, VoidCallback onTap) => Expanded(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: SizedBox(
            height: 84,
            child: FilledButton(
              onPressed: onTap,
              style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
              child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = _camera, r = _result;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: Semantics(
                button: true,
                label: 'Kamera. Son sonucu tekrar dinlemek için iki kez dokunun.',
                child: GestureDetector(
                  onTap: () => _speak(_session.repeat()),
                  child: ExcludeSemantics(
                    child: c == null || !c.value.isInitialized
                        ? const ColoredBox(color: Colors.black, child: SizedBox.expand())
                        : Center(
                            child: CameraPreview(c, child: CustomPaint(painter: _Boxes(r?.items ?? const <MoneyItem>[]))),
                          ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Text(_text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
            ),
            if (r != null)
              ExcludeSemantics(child: Text('${r.elapsed.inMilliseconds} ms', style: const TextStyle(color: Colors.white38))),
            Row(children: <Widget>[
              if (_session.isCounting) ...<Widget>[
                _button('Geri al', () => _speak(_session.undo())),
                _button('Bitir', () => _speak(_session.finishCounting())),
              ] else ...<Widget>[
                _button('Tek tek say', () => _speak(_session.startCounting())),
                _button('Işık', _toggleTorch),
              ],
            ]),
          ],
        ),
      ),
    );
  }
}

class _Boxes extends CustomPainter {
  _Boxes(this.items);
  final List<MoneyItem> items;

  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.limeAccent;
    for (final i in items) {
      final b = Rect.fromLTRB(i.box.left * s.width, i.box.top * s.height, i.box.right * s.width, i.box.bottom * s.height);
      canvas.drawRRect(RRect.fromRectAndRadius(b, const Radius.circular(8)), p);
      (TextPainter(
        text: TextSpan(
            text: ' ${i.code} ',
            style: const TextStyle(color: Colors.black, backgroundColor: Colors.limeAccent, fontSize: 15, fontWeight: FontWeight.bold)),
        textDirection: TextDirection.ltr,
      )..layout())
          .paint(canvas, b.topLeft);
    }
  }

  @override
  bool shouldRepaint(_Boxes old) => !identical(old.items, items);
}
