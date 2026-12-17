# Развёртывание службы аккаунтов Dark Knight (darkknight-auth)

Сервер: Ubuntu 24.04. Служба слушает `127.0.0.1:8082`, снаружи доступна через nginx на `api.zackzack-hilfe.de`
(`/v1/auth/` и `/v1/sync/`). Сайт ZackZack и сервис анализа `chessapi` не затрагиваются.
Все команды выполняются на сервере; `sudo` там, где нужны права root. Секреты в чат не присылайте.

## 0. Что нужно до начала
- База `darkknight` и пользователь `dkauth` уже созданы (таблицы и миграция 001 применены). Повторно ничего не применяйте.
- DNS: `api.zackzack-hilfe.de` уже указывает на сервер (используется chessapi), отдельная запись не нужна.
- Web Client ID из Google Cloud (тот же `GOOGLE_WEB_CLIENT_ID`, что в приложении).

## 1. Системный пользователь и каталоги
```bash
sudo apt update && sudo apt install -y python3-venv
id dkauth || sudo useradd --system --home-dir /opt/darkknight-auth --shell /usr/sbin/nologin dkauth   # пользователь уже мог быть создан раньше
sudo install -d -m 755 -o root -g root /opt/darkknight-auth /opt/darkknight-auth/app
```

## 2. Код
С вашего компьютера (PowerShell, из корня проекта `D:\src\chess_analyzer`; пользователь и адрес сервера свои):
```powershell
ssh USER@SERVER "mkdir -p /tmp/dk"
scp -r server\auth server\auth_tests server\darkknight-auth.service server\nginx-auth.conf server\nginx-auth-limit.conf server\backup_db.sh server\darkknight-backup.cron USER@SERVER:/tmp/dk/
```
На сервере:
```bash
sudo cp -r /tmp/dk/auth /tmp/dk/auth_tests /opt/darkknight-auth/app/
sudo install -m 755 /tmp/dk/backup_db.sh /opt/darkknight-auth/backup_db.sh
sudo chown -R root:root /opt/darkknight-auth
sudo chmod -R go-w /opt/darkknight-auth
```
Код принадлежит root и службе не доступен на запись.

## 3. Виртуальное окружение и зависимости
```bash
sudo python3 -m venv /opt/darkknight-auth/venv
sudo /opt/darkknight-auth/venv/bin/pip install --upgrade pip
sudo /opt/darkknight-auth/venv/bin/pip install -r /opt/darkknight-auth/app/auth/requirements.txt
```

## 4. Ключи подписи токенов (Ed25519)
```bash
sudo install -d -m 750 -o root -g dkauth /etc/darkknight
sudo install -d -m 755 -o root -g root /etc/darkknight-pub

# приватный ключ: создаём сразу с правами 600, затем отдаём группе dkauth на чтение
sudo bash -c 'umask 077 && openssl genpkey -algorithm ED25519 -out /etc/darkknight/jwt_private.pem'
sudo chown root:dkauth /etc/darkknight/jwt_private.pem
sudo chmod 640 /etc/darkknight/jwt_private.pem

# публичный ключ: его позже будет читать сервис анализа (chessapi)
sudo openssl pkey -in /etc/darkknight/jwt_private.pem -pubout -out /etc/darkknight-pub/jwt_public.pem
sudo chmod 644 /etc/darkknight-pub/jwt_public.pem

ls -l /etc/darkknight /etc/darkknight-pub    # проверьте права
```
Приватный ключ никуда не копируйте и не отправляйте. Если он утёк, создайте новую пару, новый `JWT_KID`, перезапустите службу
(все пользователи войдут заново).

## 5. Настройки (`/etc/darkknight/auth.env`)
```bash
# ВАЖНО: файл /etc/darkknight/auth.env уже существует и содержит DB_USER, DB_PASSWORD, DB_NAME.
# Не перезаписывайте его (пароль нигде больше не хранится). Посмотреть только имена переменных, без значений:
sudo cut -d= -f1 /etc/darkknight/auth.env
# Если файла нет, создайте его: sudo cp /opt/darkknight-auth/app/auth/auth.env.example /etc/darkknight/auth.env
sudo chown root:dkauth /etc/darkknight/auth.env && sudo chmod 640 /etc/darkknight/auth.env
sudo nano /etc/darkknight/auth.env    # допишите недостающие строки
```
Недостающее допишите (DB_USER, DB_PASSWORD, DB_NAME не трогайте):
```
APP_ENV=prod
DB_HOST=127.0.0.1
DB_PORT=3306
DB_NAME=darkknight
DB_USER=dkauth
DB_PASSWORD=<пароль пользователя dkauth>
JWT_PRIVATE_KEY_PATH=/etc/darkknight/jwt_private.pem
JWT_KID=dk-2026-01
GOOGLE_CLIENT_IDS=<Web client ID>.apps.googleusercontent.com
SYNC_KINDS=analysis
```
Пароль задавайте без пробелов, кавычек и символов `$ # \`: файл читают и systemd, и оболочка (шаг 8), правила кавычек у них разные.
Если какой-то обязательной переменной нет, служба не запустится и в журнале будет список недостающих.

## 6. Служба systemd
```bash
sudo cp /tmp/dk/darkknight-auth.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now darkknight-auth
sudo systemctl status darkknight-auth --no-pager
sudo journalctl -u darkknight-auth -n 50 --no-pager
```
Проверка напрямую (без nginx):
```bash
curl -s http://127.0.0.1:8082/v1/auth/health          # {"status":"ok"}
```

## 7. nginx (существующие location не менять)
```bash
sudo cp /tmp/dk/nginx-auth-limit.conf /etc/nginx/conf.d/darkknight-auth-limit.conf
sudo install -d /etc/nginx/snippets
sudo cp /tmp/dk/nginx-auth.conf /etc/nginx/snippets/darkknight-auth.conf
```
Откройте файл сайта `api.zackzack-hilfe.de` (обычно в `/etc/nginx/sites-enabled/`; тот, где подключён
`nginx-chessapi.conf`) и добавьте ОДНУ строку внутрь блока `server { ... }` для HTTPS, рядом с остальными `location`/`include`:
```
    include /etc/nginx/snippets/darkknight-auth.conf;
```
```bash
sudo nginx -t && sudo systemctl reload nginx
```
Если `nginx -t` ругается, ничего не перезагружайте: уберите добавленную строку, снова `sudo nginx -t`.
Если лимит `limit_req_zone` у вас уже подключён из `conf.d/`, имена зон `dkauth_auth` и `dkauth_sync` не пересекаются с существующими.

## 8. Проверки curl (с любого компьютера)
```bash
H=https://api.zackzack-hilfe.de

curl -s $H/v1/auth/health                                   # 200 {"status":"ok"}
curl -s $H/v1/auth/.well-known/jwks.json                    # 200, ключ OKP/Ed25519 с kid
curl -si -X POST $H/v1/auth/google -H 'Content-Type: application/json' -d '{"id_token":"abcdefghijkl"}'   # 401 google_failed
curl -si $H/v1/auth/me                                      # 401 unauthorized
curl -si $H/v1/sync/status -H 'Authorization: Bearer junk'  # 401 unauthorized
curl -si $H/v1/nope                                         # 404 not_found
```
Заголовок `Cache-Control: no-store` должен быть в каждом ответе.

### Тестовый токен (только dev) и проверка остальных эндпоинтов
Настоящий вход через Google проверяется из приложения. Для остальных эндпоинтов есть dev-скрипт: он создаёт тестового
пользователя и выдаёт токены напрямую. Он работает только при `APP_ENV=dev`, в prod отказывается. Служба при этом остаётся в prod:
значение `dev` задаётся только в этой одной команде.
```bash
cd /opt/darkknight-auth/app
sudo -u dkauth bash -c 'set -a; . /etc/darkknight/auth.env; set +a; export APP_ENV=dev; /opt/darkknight-auth/venv/bin/python -m auth.dev_token' > /tmp/dk-tokens.json
chmod 600 /tmp/dk-tokens.json
ACCESS=$(python3 -c 'import json;print(json.load(open("/tmp/dk-tokens.json"))["access_token"])')
REFRESH=$(python3 -c 'import json;print(json.load(open("/tmp/dk-tokens.json"))["refresh_token"])')
```
(Файл создаёт ваш пользователь, не dkauth. Токены лежат в нём, закончив проверки, удалите его: `rm /tmp/dk-tokens.json`.)
```bash
curl -s $H/v1/auth/me -H "Authorization: Bearer $ACCESS"
curl -s -X PUT $H/v1/sync/items -H "Authorization: Bearer $ACCESS" -H 'Content-Type: application/json' \
  -d '{"kind":"analysis","items":[{"key":"chesscom:12345","payload":{"accuracy":91.5},"client_updated_at":"2026-05-01T10:00:00Z"}]}'
curl -s "$H/v1/sync/items?kind=analysis&after=0&limit=100" -H "Authorization: Bearer $ACCESS"
curl -s $H/v1/sync/status -H "Authorization: Bearer $ACCESS"
curl -s -X POST $H/v1/auth/refresh -H 'Content-Type: application/json' -d "{\"refresh_token\":\"$REFRESH\"}"
# повтор того же refresh-токена: 401 invalid_token, и вся цепочка погашена
curl -si -X POST $H/v1/auth/refresh -H 'Content-Type: application/json' -d "{\"refresh_token\":\"$REFRESH\"}"
curl -si -X POST $H/v1/auth/logout -H 'Content-Type: application/json' -d "{\"refresh_token\":\"$REFRESH\"}"   # 204
```
Изоляция данных: получите токены второго тестового пользователя (`python -m auth.dev_token --user 2`), его `GET /v1/sync/items`
должен быть пустым. Удаление аккаунта (`POST /v1/auth/account/delete`) требует свежий Google id_token, его проверяйте из приложения.
Лимит запросов: `for i in $(seq 1 60); do curl -s -o /dev/null -w "%{http_code} " $H/v1/auth/health; done`
(примерно после 15–30 запросов в минуту nginx начнёт отвечать `429`).

После проверок удалите тестовых пользователей из рабочей базы (на сервере, от root):
```bash
sudo mysql darkknight -e "DELETE FROM users WHERE email LIKE 'dev-test-%@darkknight.invalid';"
```

## 9. Резервные копии
```bash
sudo install -m 755 /tmp/dk/backup_db.sh /opt/darkknight-auth/backup_db.sh      # если ещё не сделано
sudo cp /tmp/dk/darkknight-backup.cron /etc/cron.d/darkknight-backup
sudo chmod 644 /etc/cron.d/darkknight-backup
sudo /opt/darkknight-auth/backup_db.sh        # первый запуск вручную
sudo ls -l /var/backups/darkknight            # файлы с правами -rw-------
```
Скрипт ходит в MySQL от root через сокет (так по умолчанию в Ubuntu). Если root входит только по паролю, создайте
пользователя только для копий и файл `/etc/darkknight/backup.cnf` (права 600):
```sql
CREATE USER 'dkbackup'@'localhost' IDENTIFIED BY '<пароль>';
GRANT SELECT, SHOW VIEW, TRIGGER, LOCK TABLES ON darkknight.* TO 'dkbackup'@'localhost';
```
```
[client]
user=dkbackup
password=<пароль>
```
**Копии должны лежать и вне сервера**, иначе при потере сервера пропадёт всё. Вариант: с вашего компьютера раз в день
(Планировщик заданий Windows), PowerShell:
```powershell
scp USER@SERVER:/var/backups/darkknight/darkknight-*.sql.gz D:\backups\darkknight\
```
(для этого пользователю USER нужно право чтения копий, либо копируйте их под root-доступом в отдельную папку). Другой вариант:
`rclone` в облако с шифрованием. Периодически проверяйте, что копия восстанавливается:
`zcat файл.sql.gz | mysql -u ... darkknight_restore_test`.

## 10. Тесты (на вашем компьютере, не на сервере)
```powershell
cd D:\src\chess_analyzer\server
python -m venv .venv
.\.venv\Scripts\pip install -r auth\requirements.txt
.\.venv\Scripts\python -m pytest auth_tests -q
```
Интеграционные тесты на MySQL включаются переменными `TEST_DB_HOST`, `TEST_DB_PORT`, `TEST_DB_NAME`, `TEST_DB_USER`, `TEST_DB_PASSWORD`.
**Только отдельная тестовая база** (имя должно содержать `test`, например `darkknight_test`) и пользователь с правами DDL:
тесты удаляют и пересоздают таблицы. Рабочую базу `darkknight` туда не подставляйте.

## 11. Обновление кода и откат
Обновление: повторить шаг 2 (копирование `auth/`), затем `sudo systemctl restart darkknight-auth`.

Откат службы (данные в БД не трогаются):
```bash
sudo systemctl disable --now darkknight-auth
sudo sed -i '/darkknight-auth.conf/d' /etc/nginx/sites-enabled/<файл сайта>    # убрать строку include
sudo rm /etc/nginx/snippets/darkknight-auth.conf /etc/nginx/conf.d/darkknight-auth-limit.conf
sudo nginx -t && sudo systemctl reload nginx
```
Откат версии кода: верните предыдущую копию каталога `/opt/darkknight-auth/app/auth` и перезапустите службу.
Откат данных: восстановление из копии `.sql.gz` в `darkknight` (сначала остановите службу).

## Если служба не подключается к базе
Ошибка «Access denied» в журнале при `DB_HOST=127.0.0.1`: MySQL не сопоставил соединение с учёткой `'dkauth'@'localhost'`.
Создайте такую же учётку для `127.0.0.1` (пароль возьмите из auth.env, в чат не присылайте) и выдайте те же права:
`CREATE USER 'dkauth'@'127.0.0.1' IDENTIFIED BY '...'; GRANT SELECT, INSERT, UPDATE, DELETE ON darkknight.* TO 'dkauth'@'127.0.0.1';`

## Полезное
- Журнал: `sudo journalctl -u darkknight-auth -f` (в нём нет токенов и тел запросов: только метод, путь, статус, время, короткий хэш пользователя).
- Ключи Google кэшируются; если Google недоступен, вход возвращает 500 `internal`, уже выданные сессии работают.
