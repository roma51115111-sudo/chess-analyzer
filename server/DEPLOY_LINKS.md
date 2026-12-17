# Выкладка привязки шахматных аккаунтов (darkknight-auth)

Миграция 002 **уже применена** на боевой базе. `migrations/002_links.sql` лежит в репозитории для соответствия базе:
**повторно не выполнять**. Секретов в этом файле нет, значения из `auth.env` в чат не присылайте.

## 1. Снимок сервера
В Hetzner Cloud Console: сервер → Snapshots → Take snapshot. Дождитесь завершения.

## 2. Проверка таблиц
bash (сервер):
```bash
sudo mysql darkknight -e "SHOW TABLES;"
```
В списке должны быть `chess_links`, `link_challenges`, `chess_unlinks`. Если какой-то нет, остановитесь и разберитесь:
ничего не создавайте вслепую.

bash (сервер):
```bash
sudo mysql -e "SHOW GRANTS FOR 'dkauth'@'localhost';"
```
Нужны SELECT, INSERT, UPDATE, DELETE на `darkknight.*`. Если права выданы по отдельным таблицам, их нужно выдать
и на три новые.

## 3. LINKS_REQUIRED
`any` (по умолчанию): достаточно одного аккаунта. `all`: нужны chess.com и Lichess.

bash (сервер):
```bash
sudo cp -p /etc/darkknight/auth.env /etc/darkknight/auth.env.bak
sudo nano /etc/darkknight/auth.env      # добавьте строку LINKS_REQUIRED=any, остальное не трогайте
sudo grep '^LINKS_REQUIRED=' /etc/darkknight/auth.env
```

## 4. Установка кода
С вашего компьютера, PowerShell, из корня проекта (пользователь и адрес сервера свои):
```powershell
ssh USER@SERVER "rm -rf /tmp/dk && mkdir -p /tmp/dk"
scp -r server\auth server\auth_tests USER@SERVER:/tmp/dk/
```
bash (сервер), копия текущего кода для отката:
```bash
sudo cp -a /opt/darkknight-auth/app/auth /opt/darkknight-auth/auth.before-links
```
bash (сервер):
```bash
sudo cp -r /tmp/dk/auth /tmp/dk/auth_tests /opt/darkknight-auth/app/
sudo chown -R root:root /opt/darkknight-auth/app
sudo chmod -R go-w /opt/darkknight-auth/app
sudo /opt/darkknight-auth/venv/bin/pip install -r /opt/darkknight-auth/app/auth/requirements.txt
```

## 5. Перезапуск
bash (сервер):
```bash
sudo systemctl restart darkknight-auth
sudo systemctl status darkknight-auth --no-pager
sudo journalctl -u darkknight-auth -n 30 --no-pager
```

## 6. Проверка
bash (сервер):
```bash
curl https://api.zackzack-hilfe.de/v1/auth/health      # {"status":"ok"}
curl -si -X POST https://api.zackzack-hilfe.de/v1/auth/links/unlink   # 401 unauthorized: новые маршруты на месте
```
`health` новые таблицы не проверяет. После входа из приложения (или с тестовым токеном, DEPLOY_AUTH.md, шаг 8)
`GET /v1/auth/me` должен вернуть поля `links`, `required`, `ready`, `plan`.

## Откат
bash (сервер):
```bash
sudo rm -rf /opt/darkknight-auth/app/auth
sudo cp -a /opt/darkknight-auth/auth.before-links /opt/darkknight-auth/app/auth
sudo systemctl restart darkknight-auth
```
Таблицы не удаляйте: старый код их не использует.
