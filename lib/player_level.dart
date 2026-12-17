import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:shared_preferences/shared_preferences.dart';

import 'chesscom_api.dart';

/// Уровень игрока определяет, насколько подробно объяснять разбор.
enum PlayerLevel { beginner, club, advanced }

/// Границы по рейтингу: до 1000 — новичок, от 1800 — продвинутый.
const int kBeginnerBelow = 1000;
const int kAdvancedFrom = 1800;

const kLevelNameRu = {
  PlayerLevel.beginner: 'Новичок',
  PlayerLevel.club: 'Любитель',
  PlayerLevel.advanced: 'Продвинутый',
};

/// Неизвестный рейтинг считаем средним уровнем: он ничего не прячет и не перегружает.
PlayerLevel levelForRating(int? rating) {
  if (rating == null) return PlayerLevel.club;
  if (rating < kBeginnerBelow) return PlayerLevel.beginner;
  if (rating >= kAdvancedFrom) return PlayerLevel.advanced;
  return PlayerLevel.club;
}

/// Типичный рейтинг: медиана рейтинга в последних [sample] недневных партиях
/// (устойчива к случайным победам над сильными игроками и серии поражений).
int? typicalRating(List<GameInfo> games, {int sample = 20}) {
  final rated = games.where((g) => g.userRating != null).toList()
    ..sort((a, b) => b.date.compareTo(a.date));
  final live = rated.where((g) => g.timeClass != 'daily').toList();
  final pool = (live.isNotEmpty ? live : rated).take(sample).map((g) => g.userRating!).toList()..sort();
  if (pool.isEmpty) return null;
  final mid = pool.length ~/ 2;
  return pool.length.isOdd ? pool[mid] : ((pool[mid - 1] + pool[mid]) / 2).round();
}

/// Сколько деталей показывать в разборе хода.
class LevelDetail {
  /// Сколько полуходов линии движка показывать (0 = не показывать совсем).
  final int linePlies;

  /// Показывать потерю в процентных пунктах (иначе словами).
  final bool numericLoss;

  const LevelDetail(this.linePlies, this.numericLoss);

  static LevelDetail of(PlayerLevel l) {
    switch (l) {
      case PlayerLevel.beginner:
        return const LevelDetail(0, false);
      case PlayerLevel.club:
        return const LevelDetail(4, true);
      case PlayerLevel.advanced:
        return const LevelDetail(8, true);
    }
  }

  /// Подпись потери хода.
  String lossText(double loss) {
    if (numericLoss) return 'Потеря: ${loss.toStringAsFixed(1)} п.п. вероятности победы';
    if (loss >= 20) return 'Эта ошибка сильно ухудшила позицию';
    if (loss >= 10) return 'Эта ошибка заметно ухудшила позицию';
    return 'Небольшая неточность';
  }
}

/// Оставляет первые [plies] ходов линии («Nf3 d5 e4 ...»); 0 — пустая строка.
String trimLine(String line, int plies) {
  if (plies <= 0) return '';
  final t = line.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
  return t.take(plies).join(' ');
}

/// Уровень пользователя: считается по рейтингу из загруженных партий или задаётся вручную.
class PlayerLevelStore extends ChangeNotifier {
  static final PlayerLevelStore instance = PlayerLevelStore._();
  PlayerLevelStore._();
  PlayerLevelStore.forTest();

  static const _ratingKey = 'level_rating';
  static const _overrideKey = 'level_override';

  int? rating;
  PlayerLevel? manual;
  bool _loaded = false;

  PlayerLevel get level => manual ?? levelForRating(rating);

  Future<void> load() async {
    if (_loaded) return;
    final p = await SharedPreferences.getInstance();
    rating = p.getInt(_ratingKey);
    final m = p.getString(_overrideKey);
    manual = PlayerLevel.values.where((e) => e.name == m).firstOrNull;
    _loaded = true;
    notifyListeners();
  }

  Future<void> updateFromGames(List<GameInfo> games) async {
    await load();
    final r = typicalRating(games);
    if (r == null || r == rating) return;
    rating = r;
    (await SharedPreferences.getInstance()).setInt(_ratingKey, r);
    notifyListeners();
  }

  /// null = определять по рейтингу автоматически.
  Future<void> setManual(PlayerLevel? l) async {
    await load();
    manual = l;
    final p = await SharedPreferences.getInstance();
    if (l == null) {
      await p.remove(_overrideKey);
    } else {
      await p.setString(_overrideKey, l.name);
    }
    notifyListeners();
  }
}
