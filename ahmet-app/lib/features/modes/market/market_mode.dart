import '../../../core/models/app_mode.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../market/application/market_controller.dart' show MarketTask;
import '../../market/application/market_session.dart';
import '../../market/domain/barcode.dart';
import '../../market/domain/market_command.dart';
import '../../market/domain/packaging_text.dart';
import '../mode_controller.dart';

/// Market: ürün tarama, ambalaj ve fiyat etiketi okuma, sepet ve liste.
///
/// İş mantığı [MarketSession]'dadır; burada mod olayları ona aktarılır. Bu
/// modda engel ve trafik modeli bellekte değildir; giriş cümlesi bunu söyler.
class MarketMode extends ModeController {
  MarketMode(super.services, super.host);

  @override
  AppMode get mode => AppMode.market;

  @override
  Earcon get earcon => Earcon.modeMarket;

  @override
  void onBarcode(ProductBarcode code, DateTime now) =>
      services.market?.onBarcode(code, now);

  @override
  void onPackagingText(PackagingText text, DateTime now) =>
      services.market?.onPackagingText(text, now);

  /// Sesli market komutu; ürünle ilgili değilse `null`.
  Future<String?> handle(MarketCommand command) async => services.market?.handle(command);

  @override
  List<String> get subFunctions => <String>[for (final t in MarketTask.values) t.title];

  @override
  int get subFunctionIndex => services.market?.task.index ?? 0;

  @override
  Future<String> selectSubFunction(int index) async =>
      services.market?.selectTask(MarketTask.values[index]) ?? subFunctions[index];

  @override
  void onExit() {
    services.market?.exit();
    super.onExit();
  }

  @override
  String buildSummary() =>
      services.market?.summary() ?? 'Ürün görünmüyor. Barkodu kameraya tutun.';
}
