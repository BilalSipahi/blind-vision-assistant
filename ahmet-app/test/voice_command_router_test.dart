import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('VoiceCommandRouter (%100 Gözsüz Merkezi Türkçe Sesli Komut Motoru)', () {
    test('navigasyon ve konum komutlarını harita ekranına gerek kalmadan ayrıştırır', () {
      final pharmacy = VoiceCommandRouter.parse('En yakın eczaneye götür');
      expect(pharmacy.type, VoiceCommandType.navigateToDestination);
      expect(pharmacy.destination, 'en yakın eczane');

      final taksim = VoiceCommandRouter.parse("Beni Taksim'e götür");
      expect(taksim.type, VoiceCommandType.navigateToDestination);
      expect(taksim.destination, 'Taksim');

      final where = VoiceCommandRouter.parse('Şu an neredeyim?');
      expect(where.type, VoiceCommandType.readLocation);
    });

    test('ESP32 USB, Bluetooth ve bağlantı durumu komutlarını ayar menüsü olmadan ayrıştırır', () {
      expect(
        VoiceCommandRouter.parse('Sensöre bağlan').type,
        VoiceCommandType.connectSensorAuto,
      );
      expect(
        VoiceCommandRouter.parse('USB bağla').type,
        VoiceCommandType.connectUsb,
      );
      expect(
        VoiceCommandRouter.parse('USB kapat').type,
        VoiceCommandType.disconnectUsb,
      );
      expect(
        VoiceCommandRouter.parse('Bluetooth bağla').type,
        VoiceCommandType.connectBluetooth,
      );
      expect(
        VoiceCommandRouter.parse('Bluetooth kapat').type,
        VoiceCommandType.disconnectBluetooth,
      );
      expect(
        VoiceCommandRouter.parse('Sensörü kapat').type,
        VoiceCommandType.disconnectSensors,
      );
      expect(
        VoiceCommandRouter.parse('Bağlantı durumu').type,
        VoiceCommandType.reportConnectionStatus,
      );
    });

    test('3B ses testi, sonar, susturma, mod seçimi ve yardım komutlarını tanır', () {
      expect(
        VoiceCommandRouter.parse('Ses testi yap').type,
        VoiceCommandType.runAudioTest,
      );
      expect(
        VoiceCommandRouter.parse('Sonarı kapat').type,
        VoiceCommandType.toggleSonarOff,
      );
      expect(
        VoiceCommandRouter.parse('Sonarı aç').type,
        VoiceCommandType.toggleSonarOn,
      );
      expect(
        VoiceCommandRouter.parse('Sus').type,
        VoiceCommandType.pauseAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Devam et').type,
        VoiceCommandType.resumeAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Yardım').type,
        VoiceCommandType.readHelp,
      );

      final detailed = VoiceCommandRouter.parse('Detaylı moda geç');
      expect(detailed.type, VoiceCommandType.switchMode);
      expect(detailed.targetMode, AppMode.detailedDescription);

      final ocr = VoiceCommandRouter.parse('İlaç modu');
      expect(ocr.type, VoiceCommandType.switchMode);
      expect(ocr.targetMode, AppMode.textReading);

      final money = VoiceCommandRouter.parse('Para tanıma modu');
      expect(money.type, VoiceCommandType.switchMode);
      expect(money.targetMode, AppMode.currencyRecognition);
    });

    test('fener sesli onayını ve serbest çevre sorularını doğru yönlendirir', () {
      expect(
        VoiceCommandRouter.parse('Evet', awaitingTorchConsent: true).type,
        VoiceCommandType.torchOn,
      );
      expect(
        VoiceCommandRouter.parse('Hayır', awaitingTorchConsent: true).type,
        VoiceCommandType.torchDecline,
      );
      expect(
        VoiceCommandRouter.parse('Feneri kapat').type,
        VoiceCommandType.torchOff,
      );
      expect(
        VoiceCommandRouter.parse('Önümde ne var?').type,
        VoiceCommandType.askSceneAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Elimdeki ilacın son kullanma tarihi ne?').type,
        VoiceCommandType.askSceneAssistant,
      );
    });
  });
}
