import 'dart:typed_data';

import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/features/money/data/nv21.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('YUV420 → NV21', () {
    test('satır adımlı Y ve aralıklı UV düzlemleri sıkışık NV21 olur', () {
      // 4x2 kare, Y satır adımı 6 (2 bayt dolgu); UV piksel adımı 2 (Android yarı düzlemli).
      final y = Uint8List.fromList(<int>[1, 2, 3, 4, 0, 0, 5, 6, 7, 8, 0, 0]);
      final u = Uint8List.fromList(<int>[10, 99, 11, 99]);
      final v = Uint8List.fromList(<int>[20, 99, 21, 99]);
      final frame = VisionFrame.yuv420(
        width: 4,
        height: 2,
        rotation: 90,
        planes: <FramePlane>[
          FramePlane(bytes: y, bytesPerRow: 6, bytesPerPixel: 1),
          FramePlane(bytes: u, bytesPerRow: 4, bytesPerPixel: 2),
          FramePlane(bytes: v, bytesPerRow: 4, bytesPerPixel: 2),
        ],
      );
      expect(yuv420ToNv21(frame), <int>[1, 2, 3, 4, 5, 6, 7, 8, 20, 10, 21, 11]);
    });

    test('düzlemi eksik veya kısa kare reddedilir', () {
      expect(yuv420ToNv21(VisionFrame.jpeg(bytes: Uint8List(4))), isNull);
      final short = VisionFrame.yuv420(
        width: 4,
        height: 2,
        rotation: 0,
        planes: <FramePlane>[
          FramePlane(bytes: Uint8List(3), bytesPerRow: 4),
          FramePlane(bytes: Uint8List(2), bytesPerRow: 2),
          FramePlane(bytes: Uint8List(2), bytesPerRow: 2),
        ],
      );
      expect(yuv420ToNv21(short), isNull);
    });
  });

  group('Para sayma sesli komutları', () {
    VoiceCommandType parse(String s) => VoiceCommandRouter.parse(s).type;

    test('Türkçe sayma komutları ayrıştırılır', () {
      expect(parse('Saymaya başla'), VoiceCommandType.moneyStartCounting);
      expect(parse('tek tek say'), VoiceCommandType.moneyStartCounting);
      expect(parse('Saymayı bitir'), VoiceCommandType.moneyFinishCounting);
      expect(parse('sonuncuyu sil'), VoiceCommandType.moneyUndoLast);
      expect(parse('Toplam ne kadar?'), VoiceCommandType.moneyTotal);
      expect(parse('sıfırla'), VoiceCommandType.moneyResetCounting);
    });

    test('mod geçişi ve arama komutları bozulmaz', () {
      expect(parse('para moduna geç'), VoiceCommandType.switchMode);
      expect(parse('aramayı durdur'), VoiceCommandType.stopLostItemSearch);
    });
  });
}
