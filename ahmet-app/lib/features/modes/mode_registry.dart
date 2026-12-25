import '../../core/models/app_mode.dart';
import 'free_walk/free_walk_mode.dart';
import 'lost_item/lost_item_mode.dart';
import 'market/market_mode.dart';
import 'mode_controller.dart';
import 'money/money_mode.dart';
import 'reminder/reminder_mode.dart';

/// Her [AppMode] için tek bir denetleyici.
class ModeRegistry {
  ModeRegistry(ModeServices services, ModeHost host)
    : freeWalk = FreeWalkMode(services, host),
      lostItem = LostItemMode(services, host),
      money = MoneyMode(services, host),
      market = MarketMode(services, host),
      reminder = ReminderMode(services, host);

  final FreeWalkMode freeWalk;
  final LostItemMode lostItem;
  final MoneyMode money;
  final MarketMode market;
  final ReminderMode reminder;

  ModeController of(AppMode mode) {
    switch (mode) {
      case AppMode.freeWalk:
        return freeWalk;
      case AppMode.lostItem:
        return lostItem;
      case AppMode.money:
        return money;
      case AppMode.market:
        return market;
      case AppMode.reminder:
        return reminder;
    }
  }
}
