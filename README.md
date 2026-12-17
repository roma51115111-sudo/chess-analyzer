# Dark Knight Chess Analyzer

Приложение для Android (Flutter) для разбора своих шахматных партий с chess.com и Lichess.
Партии анализирует движок Stockfish на сервере, а приложение показывает ошибки и слабые места и помогает их тренировать.

## Возможности
- разбор партий движком: ошибки, тактические мотивы, дебюты;
- анализ использования времени;
- тренировка на своих ошибках с интервальными повторениями;
- недельный отчёт и экспорт отчёта в PDF;
- вход через Google и подтверждённая привязка аккаунтов chess.com и Lichess;
- синхронизация разборов между устройствами.

## Скриншоты
<p>
  <img src="docs/screenshots/01-home.png" width="180" alt="Главный экран">
  <img src="docs/screenshots/02-analysis.png" width="180" alt="Разбор партии">
  <img src="docs/screenshots/03-training.png" width="180" alt="Тренировка">
  <img src="docs/screenshots/04-openings.png" width="180" alt="Дебюты">
  <img src="docs/screenshots/05-weaknesses.png" width="180" alt="Слабости">
  <img src="docs/screenshots/06-time.png" width="180" alt="Анализ времени">
  <img src="docs/screenshots/07-profile.png" width="180" alt="Профиль">
</p>

## Как устроено
- `lib/` — приложение на Flutter;
- `server/auth/` — сервер аккаунтов и синхронизации (Python, MySQL): вход через Google, проверка владения ником (Lichess через OAuth, chess.com через одноразовый код в профиле);
- `server/` — сервис анализа и конфигурация выкладки;
- `engine/` — исходники Stockfish (лицензия GPL, см. `engine/Copying.txt`).

## Запуск
Скопируйте `env.example.json` в `env.json`, заполните свои значения и запустите:

    flutter run -d <устройство> --dart-define-from-file=env.json

Файл `env.json` содержит ключи и не попадает в репозиторий.

## Статус
Проект в разработке (закрытое тестирование). Лицензия для собственного кода пока не выбрана.
## �������� ������������������
[English](docs/privacy/PRIVACY.md)  [�������](docs/privacy/PRIVACY.ru.md)

