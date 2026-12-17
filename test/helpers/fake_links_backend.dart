import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/game_source.dart';
import 'package:chess_analyzer/lichess_oauth.dart';
import 'package:chess_analyzer/links_backend.dart';

/// Сервер привязок в памяти: ready == есть хотя бы одна привязка (правило "any").
class FakeLinksBackend implements LinksBackend {
  FakeLinksBackend({List<ChessLink> links = const [], this.plan = 'free', this.required = 'any'}) : links = List.of(links);

  List<ChessLink> links;
  String plan;
  String required;

  int meCalls = 0;
  int challengeCalls = 0;
  int verifyCalls = 0;
  int unlinkCalls = 0;
  final bearers = <String>[];
  final receivedLichessTokens = <String>[];

  Duration meDelay = Duration.zero;

  /// Что бросать (пока не сброшено в null).
  Object? meError;
  Object? lichessError;
  Object? challengeError;
  Object? verifyError;
  Object? unlinkError;

  /// Есть ли код в профиле chess.com (verify).
  bool codeInProfile = true;
  String lichessName = 'magnus';

  /// Очередь одноразовых ошибок для me() (раньше meError).
  final meErrors = <Object>[];

  @override
  Future<MeInfo> me(String accessToken) async {
    meCalls++;
    bearers.add(accessToken);
    if (meDelay > Duration.zero) await Future<void>.delayed(meDelay);
    if (meErrors.isNotEmpty) throw meErrors.removeAt(0);
    if (meError != null) throw meError!;
    return MeInfo(links: List.of(links), required: required, ready: links.isNotEmpty, plan: plan);
  }

  @override
  Future<ChessLink> linkLichess(String accessToken, String lichessToken) async {
    receivedLichessTokens.add(lichessToken);
    if (lichessError != null) throw lichessError!;
    if (links.any((l) => l.provider == GameSource.lichess)) {
      throw const ApiException(409, 'provider_already_linked', '');
    }
    final l = ChessLink(GameSource.lichess, lichessName);
    links.add(l);
    return l;
  }

  @override
  Future<ChesscomChallenge> chesscomChallenge(String accessToken, String username) async {
    challengeCalls++;
    if (challengeError != null) throw challengeError!;
    return ChesscomChallenge('CODE-123', DateTime.utc(2026, 12, 17, 12, 30));
  }

  @override
  Future<ChessLink> chesscomVerify(String accessToken, String username) async {
    verifyCalls++;
    if (verifyError != null) throw verifyError!;
    if (!codeInProfile) throw const ApiException(422, 'code_not_found', '');
    final l = ChessLink(GameSource.chesscom, username);
    links.removeWhere((x) => x.provider == GameSource.chesscom);
    links.add(l);
    return l;
  }

  @override
  Future<void> unlink(String accessToken, GameSource provider) async {
    unlinkCalls++;
    if (unlinkError != null) throw unlinkError!;
    links.removeWhere((l) => l.provider == provider);
  }
}

class FakeLichessOAuth implements LichessOAuth {
  /// Что вернёт вход; null = человек закрыл окно.
  String? token = 'lichess-secret-token-9f3a';
  Object? error;
  int calls = 0;

  @override
  Future<String?> authorize() async {
    calls++;
    if (error != null) throw error!;
    return token;
  }
}
