import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// OpenAI uyumlu görsel dil modeli sunucusu ayarları.
///
/// Koda adres, model adı ya da anahtar gömülmez. Değerler önce
/// `--dart-define` ile gelir (`VLM_BASE_URL`, `VLM_MODEL`, `VLM_API_KEY`),
/// sonra uygulama içi ayar dosyası (`vlm_config.json`) bunları ezer.
///
/// Örnek: `flutter run --dart-define=VLM_BASE_URL=http://192.168.1.20:11434
/// --dart-define=VLM_MODEL=qwen2.5vl:7b` (Ollama).
class VlmConfig {
  const VlmConfig({
    this.baseUrl = '',
    this.model = '',
    this.apiKey = '',
    this.timeout = const Duration(seconds: 6),
    this.connectTimeout = const Duration(seconds: 2),
    this.maxImageSide = 512,
  });

  factory VlmConfig.fromEnvironment() => const VlmConfig(
        baseUrl: String.fromEnvironment('VLM_BASE_URL'),
        model: String.fromEnvironment('VLM_MODEL'),
        apiKey: String.fromEnvironment('VLM_API_KEY'),
      );

  factory VlmConfig.fromJson(Map<String, dynamic> json, {VlmConfig base = const VlmConfig()}) {
    String str(String key, String fallback) {
      final v = json[key];
      return v is String ? v.trim() : fallback;
    }

    int ms(String key, Duration fallback) {
      final v = json[key];
      return v is num && v > 0 ? v.toInt() : fallback.inMilliseconds;
    }

    final side = json['max_image_side'];
    return VlmConfig(
      baseUrl: str('base_url', base.baseUrl),
      model: str('model', base.model),
      apiKey: str('api_key', base.apiKey),
      timeout: Duration(milliseconds: ms('timeout_ms', base.timeout)),
      connectTimeout: Duration(milliseconds: ms('connect_timeout_ms', base.connectTimeout)),
      maxImageSide: side is num && side >= 128 ? side.toInt() : base.maxImageSide,
    );
  }

  /// Örn. `http://192.168.1.20:11434` ya da `.../v1`.
  final String baseUrl;

  /// Örn. `qwen2.5vl:7b`, `llava:13b`, `Qwen/Qwen2-VL-7B-Instruct`.
  final String model;

  /// Gerekmiyorsa boş (yerel Ollama / llama.cpp).
  final String apiKey;

  /// Tüm istek için üst süre.
  final Duration timeout;

  /// Sunucuya ulaşma süresi (sağlık kontrolü bunu kullanır).
  final Duration connectTimeout;

  /// Gönderilen JPEG'in uzun kenarı (piksel).
  final int maxImageSide;

  bool get isConfigured => baseUrl.isNotEmpty && model.isNotEmpty;

  bool get hasApiKey => apiKey.isNotEmpty;

  /// `.../v1/chat/completions` adresi.
  Uri get chatCompletionsUri => _endpoint('chat/completions');

  /// `.../v1/models` adresi (bağlantı denemesi için).
  Uri get modelsUri => _endpoint('models');

  Uri _endpoint(String path) {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.endsWith('/chat/completions')) {
      base = base.substring(0, base.length - '/chat/completions'.length);
    }
    if (!base.endsWith('/v1')) base = '$base/v1';
    return Uri.parse('$base/$path');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'base_url': baseUrl,
        'model': model,
        'api_key': apiKey,
        'timeout_ms': timeout.inMilliseconds,
        'connect_timeout_ms': connectTimeout.inMilliseconds,
        'max_image_side': maxImageSide,
      };

  VlmConfig copyWith({String? baseUrl, String? model, String? apiKey}) => VlmConfig(
        baseUrl: baseUrl ?? this.baseUrl,
        model: model ?? this.model,
        apiKey: apiKey ?? this.apiKey,
        timeout: timeout,
        connectTimeout: connectTimeout,
        maxImageSide: maxImageSide,
      );

  @override
  String toString() => 'VlmConfig($baseUrl, $model, anahtar: ${hasApiKey ? 'var' : 'yok'})';
}

/// Ayarları uygulamanın özel klasöründeki `vlm_config.json` dosyasında tutar.
/// (Anahtar düz metin olarak, yalnızca uygulamanın erişebildiği klasörde durur.)
class VlmConfigStore {
  VlmConfigStore({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationSupportDirectory;

  static const String fileName = 'vlm_config.json';

  final Future<Directory> Function() _directory;

  Future<File> _file() async => File('${(await _directory()).path}${Platform.pathSeparator}$fileName');

  /// `--dart-define` değerleri + dosyadaki değerler. Dosya yok ya da bozuksa
  /// yalnızca `--dart-define` değerleri döner (hata fırlatmaz).
  Future<VlmConfig> load({VlmConfig? defaults}) async {
    final base = defaults ?? VlmConfig.fromEnvironment();
    try {
      final file = await _file();
      if (!await file.exists()) return base;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return base;
      return VlmConfig.fromJson(decoded, base: base);
    } catch (_) {
      return base;
    }
  }

  Future<void> save(VlmConfig config) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(config.toJson()));
  }
}
