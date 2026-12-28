import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../core/engines/currency_parser.dart';
import '../core/engines/decision_engine.dart';
import '../core/engines/local_assistant_engine.dart';
import '../core/engines/object_finder_engine.dart';
import '../features/lost_item/data/openai_compatible_vlm_detector.dart';
import '../features/lost_item/data/vlm_config.dart';
import '../features/market/application/market_controller.dart';
import '../features/market/application/market_session.dart';
import '../features/market/application/product_recognizer.dart';
import '../features/market/data/market_database.dart';
import '../features/market/data/market_vlm.dart';
import '../features/market/data/product_catalog.dart';
import '../features/market/data/zxing_barcode_scanner.dart';
import '../features/market/evaluation/market_trial_controller.dart';
import '../features/reminder/application/medication_reminder_controller.dart';
import '../services/audio/audio_coordinator.dart';
import '../services/audio/audio_interruption_service.dart';
import '../services/audio/haptic_service.dart';
import '../services/audio/spatial_audio_service.dart';
import '../services/audio/voice_assistant_service.dart';
import '../services/hardware/device_sensors_service.dart';
import '../services/hardware/hardware_trigger_source.dart';
import '../services/location/location_navigation_service.dart';
import '../services/permissions/permission_service.dart';
import '../services/platform/guidance_foreground_service.dart';
import '../services/platform/medication_alarm_platform.dart';
import '../services/sensor/sensor_connection_manager.dart';
import '../features/money/data/money_recognizer.dart';
import '../services/vision/vision_pipeline_service.dart';

/// Uygulama genelindeki servislerin tek kaynağı.
///
/// Her servis uygulama ömrü boyunca bir kez kurulur ve [ProviderScope]
/// kapanınca burada kapatılır. Ana ekran servisleri artık kendisi oluşturmaz.

/// Kamera, GPS, mikrofon gibi platform servisleri gerçekten başlatılsın mı?
/// Widget testlerinde `false` ile geçersiz kılınır.
final platformServicesEnabledProvider = Provider<bool>((ref) => true);

// --- Saf karar motorları -----------------------------------------------------

final decisionEngineProvider = Provider<DecisionEngine>((ref) => DecisionEngine());

final currencyVisionEngineProvider =
    Provider<CurrencyVisionEngine>((ref) => CurrencyVisionEngine());

final localAssistantEngineProvider = Provider<LocalAssistantEngine>(
  (ref) => LocalAssistantEngine(decisionEngine: ref.watch(decisionEngineProvider)),
);

final objectFinderEngineProvider = Provider<ObjectFinderEngine>(
  (ref) => ObjectFinderEngine(decisionEngine: ref.watch(decisionEngineProvider)),
);

// --- Kayıp Eşya: yerel ağdaki VLM katmanı ---------------------------------

final vlmConfigStoreProvider = Provider<VlmConfigStore>((ref) => VlmConfigStore());

/// `--dart-define` ayarlarıyla kurulur, ardından `vlm_config.json` okunur.
/// Ayar yoksa katman "ayarlanmadı" durumunda kalır; uygulama yerel modelle sürer.
final vlmDetectorProvider = Provider<OpenAiCompatibleVlmDetector>((ref) {
  final detector = OpenAiCompatibleVlmDetector(config: VlmConfig.fromEnvironment());
  if (ref.watch(platformServicesEnabledProvider)) {
    unawaited(ref.read(vlmConfigStoreProvider).load().then((c) => detector.config = c));
  }
  ref.onDispose(() => unawaited(detector.dispose()));
  return detector;
});

// --- Ses ve titreşim ---------------------------------------------------------

final spatialAudioServiceProvider = Provider<SpatialAudioService>((ref) {
  final service = SpatialAudioService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final voiceAssistantServiceProvider = Provider<VoiceAssistantService>((ref) {
  final service = VoiceAssistantService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final hapticServiceProvider = Provider<HapticService>((ref) => HapticService());

/// Tek ses hakemi: konuşma, sonar, kısa sesler ve mikrofon kilidi.
final audioCoordinatorProvider = Provider<AudioCoordinator>((ref) {
  final coordinator = AudioCoordinator.fromServices(
    voice: ref.watch(voiceAssistantServiceProvider),
    spatial: ref.watch(spatialAudioServiceProvider),
    haptics: ref.watch(hapticServiceProvider),
  );
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

final audioInterruptionServiceProvider = Provider<AudioInterruptionService>((ref) {
  final voice = ref.watch(voiceAssistantServiceProvider);
  final service = AudioInterruptionService(isOwnMicrophoneOpen: () => voice.isListening);
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

// --- Donanım tetikleri ve sensörler ----------------------------------------

final volumeKeyTriggerSourceProvider =
    Provider<VolumeKeyTriggerSource>((ref) => VolumeKeyTriggerSource());

final simulatedTriggerSourceProvider =
    Provider<SimulatedTriggerSource>((ref) => SimulatedTriggerSource());

/// Ses tuşu + simülasyon + BLE düğme iskeleti tek komut akışında.
/// Kaynakları merkez kapatır.
final hardwareTriggerHubProvider = Provider<HardwareTriggerHub>((ref) {
  final hub = HardwareTriggerHub(
    sources: <HardwareTriggerSource>[
      ref.watch(volumeKeyTriggerSourceProvider),
      ref.watch(simulatedTriggerSourceProvider),
      BleTriggerSource(),
    ],
  );
  ref.onDispose(() => unawaited(hub.dispose()));
  return hub;
});

final deviceSensorsServiceProvider = Provider<DeviceSensorsService>((ref) {
  final service = DeviceSensorsService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final sensorConnectionManagerProvider = Provider<SensorConnectionManager>((ref) {
  final manager = SensorConnectionManager(
    enablePlatformChannels: ref.watch(platformServicesEnabledProvider),
  );
  ref.onDispose(() => unawaited(manager.dispose()));
  return manager;
});

final locationNavigationServiceProvider = Provider<LocationNavigationService>((ref) {
  final service = LocationNavigationService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

// --- Görüntü ve izinler ------------------------------------------------------

final visionPipelineServiceProvider = Provider<VisionPipelineService>((ref) {
  final pipeline = VisionPipelineService(
    moneyRecognizer: ParaTanimaRecognizer(),
    barcodeScanner: ZxingBarcodeScanner(),
  );
  ref.onDispose(() => unawaited(pipeline.dispose()));
  return pipeline;
});

// --- Market Modu -------------------------------------------------------------

final marketDatabaseProvider = Provider<MarketDatabase>((ref) {
  final database = MarketDatabase();
  ref.onDispose(() => unawaited(database.close()));
  return database;
});

/// Ürün kataloglarına giden tek HTTP istemcisi.
final marketHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// Ek katalog adresinin ayarlar tablosundaki anahtarı.
const String marketCatalogUrlKey = 'catalog_url';

/// Aynı tablodaki uygulama ayarları.
const String amountVoiceKey = 'amount_voice';
const String coinsEnabledKey = 'coins_enabled';

/// Madeni para varsayılan olarak sayılır; yalnızca kapatılınca yazılır.
const String coinsOff = 'off';
const String onlineSpeechKey = 'online_speech';

final productRecognizerProvider = Provider<ProductRecognizer>((ref) {
  final database = ref.watch(marketDatabaseProvider);
  final client = ref.watch(marketHttpClientProvider);
  final food = OpenFactsCatalog.food(client);
  final beauty = OpenFactsCatalog.beauty(client);
  return LayeredProductRecognizer(
    database: database,
    catalogs: () async {
      final template = await database.setting(marketCatalogUrlKey);
      return <ProductCatalog>[
        if (template != null) ?OpenFactsCatalog.custom(template, client),
        food,
        beauty,
      ];
    },
  );
});

final marketSessionProvider = Provider<MarketSession>((ref) {
  final session = MarketSession(
    recognizer: ref.watch(productRecognizerProvider),
    database: ref.watch(marketDatabaseProvider),
    camera: ref.watch(visionPipelineServiceProvider),
    vlm: LocalMarketVlm(ref.watch(vlmDetectorProvider)),
    ui: ref.watch(marketControllerProvider.notifier),
    trial: ref.watch(marketTrialProvider.notifier),
  );
  ref.onDispose(() => unawaited(session.dispose()));
  return session;
});

final permissionServiceProvider =
    Provider<PermissionService>((ref) => PermissionService());

/// İlaç alarmı: kayıt ve alarm Android tarafında, kurallar denetleyicide.
final medicationAlarmProvider = Provider<MedicationAlarmPlatform>((ref) {
  final platform = MethodChannelMedicationAlarm(
    supported: ref.watch(platformServicesEnabledProvider) ? null : false,
  );
  ref.onDispose(() => unawaited(platform.dispose()));
  return platform;
});

final medicationReminderProvider = Provider<MedicationReminderController>(
  (ref) => MedicationReminderController(
    platform: ref.watch(medicationAlarmProvider),
  ),
);

/// Android: ekran kapalıyken rehberliği sürdüren kamera + mikrofon ön plan servisi.
final guidanceForegroundServiceProvider = Provider<GuidanceForegroundService>((ref) {
  final service = GuidanceForegroundService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});
