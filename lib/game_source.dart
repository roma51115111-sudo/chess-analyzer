import 'chesscom_api.dart';
import 'lichess_api.dart';

/// Откуда берутся партии.
enum GameSource { chesscom, lichess }

/// Аккаунт игрока. В SharedPreferences и во всех экранах он хранится одной строкой:
/// ник chess.com как раньше (старые сохранённые аккаунты продолжают работать),
/// ник lichess с префиксом «lichess:».
class Account {
  final GameSource source;
  final String name;
  const Account(this.source, this.name);

  static const _lichessPrefix = 'lichess:';

  factory Account.parse(String stored) {
    final s = stored.trim();
    if (s.toLowerCase().startsWith(_lichessPrefix)) {
      return Account(GameSource.lichess, s.substring(_lichessPrefix.length).trim());
    }
    return Account(GameSource.chesscom, s);
  }

  /// Строка для хранения и для передачи между экранами.
  String get stored => source == GameSource.lichess ? '$_lichessPrefix$name' : name;

  String get siteLabel => source == GameSource.lichess ? 'lichess.org' : 'chess.com';
}

/// Единая точка доступа к партиям и профилю: выбирает API по аккаунту.
/// Экранам не нужно знать, откуда партии: они вызывают [fetchGames] со строкой аккаунта.
class GameSources {
  final ChessComApi chesscom;
  final LichessApi lichess;
  GameSources({ChessComApi? chesscom, LichessApi? lichess})
      : chesscom = chesscom ?? ChessComApi(),
        lichess = lichess ?? LichessApi();

  Future<PlayerProfile> fetchProfile(String account) {
    final a = Account.parse(account);
    return a.source == GameSource.lichess ? lichess.fetchProfile(a.name) : chesscom.fetchProfile(a.name);
  }

  Future<List<GameInfo>> fetchGames(String account, {int months = 1}) {
    final a = Account.parse(account);
    return a.source == GameSource.lichess
        ? lichess.fetchGames(a.name, months: months)
        : chesscom.fetchGames(a.name, months: months);
  }
}
