import 'analyzer.dart' show MoveClass;
import 'chesscom_api.dart';
import 'openings.dart';
import 'stats.dart';
import 'game_source.dart';
import 'training.dart';

// ================= НАСТРОЙКА: куда пользователи отправляют партии =================
// Заполните хотя бы одно поле. Пока оба пустые, в приложении будет только кнопка «Скопировать».

/// Ваш Telegram без @ (например, 'my_channel').
const kCreatorTelegram = '';

/// Ваша почта (например, 'me@example.com').
const kCreatorEmail = '';

// Длинные ссылки (Telegram, почта) ограничены, поэтому сообщение для них при необходимости сокращается.
const kMaxEncodedLength = 1800;

String _date(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

String _result(String outcome) => switch (outcome) {
      'win' => 'победа',
      'loss' => 'поражение',
      _ => 'ничья',
    };

class ShareMessage {
  final String full; // полный текст (для буфера обмена и предпросмотра)
  final String short; // версия, которая гарантированно влезает в ссылку
  const ShareMessage(this.full, this.short);
  bool get isTrimmed => full != short;
}

/// Собирает сообщение с разбором партии. [summary] и ключевые моменты берутся из сохранённого разбора.
ShareMessage buildShareMessage({
  required GameInfo game,
  required String user,
  required GameSummary? summary,
  required String comment,
}) {
  // самые тяжёлые ошибки этой партии (задачи тренировки хранят их вместе с лучшим ходом)
  final moments = TrainingStore.instance.all
      .where((p) => p.id.startsWith('${game.url}#'))
      .toList()
    ..sort((a, b) => b.loss.compareTo(a.loss));

  String build(int maxMoments, String cmt) {
    final o = parseOpening(game.pgn);
    final b = StringBuffer()
      ..writeln('Разбор партии для видео')
      ..writeln()
      ..writeln('Ник: @${Account.parse(user).name} (${Account.parse(user).siteLabel})')
      ..writeln('Партия: ${game.url}')
      ..write('${_date(game.date)} · ${timeClassName(game.timeClass)} · ${game.userIsWhite ? 'белыми' : 'чёрными'}')
      ..writeln(' · против ${game.opponent}'
          '${game.opponentRating != null ? ' (${game.opponentRating})' : ''}')
      ..writeln('Результат: ${_result(game.outcome)}');
    if (o != null) {
      b.writeln('Дебют: ${o.family}${o.variation.isEmpty ? '' : ' · ${o.variation}'}');
    }
    if (summary != null) {
      b.writeln('Точность: ${summary.accuracy.round()}% · неточностей ${summary.inaccuracies}, '
          'ошибок ${summary.mistakes}, грубых ошибок ${summary.blunders}, блестящих ходов ${summary.brilliants}');
    } else {
      b.writeln('Партия в приложении ещё не разобрана.');
    }
    final shown = moments.take(maxMoments).toList();
    if (shown.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Ключевые моменты:');
      for (final m in shown) {
        final label = '${m.ply ~/ 2 + 1}${m.userIsWhite ? '.' : '...'} ${m.playedSan}';
        final kind = m.moveClass == MoveClass.blunder ? 'грубая ошибка' : 'ошибка';
        b.writeln('• $label — $kind (−${m.loss.round()}%), лучше: ${m.bestSan.isEmpty ? m.bestUci : m.bestSan}');
      }
    }
    final c = cmt.trim();
    if (c.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Комментарий: $c');
    }
    return b.toString().trim();
  }

  final full = build(3, comment);

  // для ссылок: убираем ключевые моменты по одному, затем режем комментарий
  var short = full;
  for (var n = 3; n >= 0 && Uri.encodeComponent(short).length > kMaxEncodedLength; n--) {
    short = build(n, comment);
  }
  var cut = comment.trim();
  while (Uri.encodeComponent(short).length > kMaxEncodedLength && cut.length > 20) {
    cut = '${cut.substring(0, cut.length ~/ 2)}…';
    short = build(0, cut);
  }
  return ShareMessage(full, short);
}

Uri? telegramLink(String text) {
  final h = kCreatorTelegram.replaceAll('@', '').trim();
  if (h.isEmpty) return null;
  return Uri.parse('https://t.me/$h?text=${Uri.encodeComponent(text)}');
}

Uri? mailLink(String text) {
  final e = kCreatorEmail.trim();
  if (e.isEmpty) return null;
  return Uri.parse(
      'mailto:$e?subject=${Uri.encodeComponent('Разбор партии для видео')}&body=${Uri.encodeComponent(text)}');
}
