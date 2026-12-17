# Развёртывание сервера анализа

Перед началом: снимок сервера (Hetzner Console, Snapshots), DNS-запись A `api` -> <SERVER_IP>.
Stockfish уже стоит в /opt/stockfish/stockfish, пользователь chessapi создан.

## 1. С компьютера (PowerShell, в папке проекта)
    scp -r .\server root@<SERVER_IP>:/tmp/chessapi_src

## 2. На сервере: служба
    mkdir -p /opt/chessapi
    cp /tmp/chessapi_src/server.py /opt/chessapi/
    cp /tmp/chessapi_src/chessapi.service /etc/systemd/system/
    echo "CHESSAPI_KEYS=$(openssl rand -hex 24)" > /etc/chessapi.env
    chown root:chessapi /etc/chessapi.env && chmod 640 /etc/chessapi.env
    systemctl daemon-reload && systemctl enable --now chessapi
    sleep 2; systemctl status chessapi --no-pager | head -8

## 3. Проверка на самом сервере
    KEY=$(grep -o '[0-9a-f]\{48\}' /etc/chessapi.env)
    curl -s http://127.0.0.1:8081/v1/health
    curl -s -H "X-Api-Key: $KEY" -H 'content-type: application/json' \
      -d '{"fens":["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"],"nodes":45000,"wait":true}' \
      http://127.0.0.1:8081/v1/analyze

## 4. nginx и HTTPS (DNS уже должен указывать на сервер)
    cp /tmp/chessapi_src/nginx-chessapi-limit.conf /etc/nginx/conf.d/chessapi-limit.conf
    cp /tmp/chessapi_src/nginx-chessapi.conf /etc/nginx/sites-available/chessapi
    ln -s /etc/nginx/sites-available/chessapi /etc/nginx/sites-enabled/chessapi
    nginx -t && systemctl reload nginx
    certbot --nginx -d api.zackzack-hilfe.de
    curl -s https://api.zackzack-hilfe.de/v1/health

## 5. Приложение
Ключ: cat /etc/chessapi.env (часть после =). Не публикуйте его.
    flutter run -d windows --dart-define=ENGINE_URL=https://api.zackzack-hilfe.de --dart-define=ENGINE_KEY=КЛЮЧ
    flutter build apk --dart-define=ENGINE_URL=https://api.zackzack-hilfe.de --dart-define=ENGINE_KEY=КЛЮЧ
Без --dart-define приложение работает как раньше, с локальным stockfish.exe.

## Обслуживание
    journalctl -u chessapi -n 50 --no-pager     # журнал
    systemctl restart chessapi                   # после правки server.py
    Кэш: /var/lib/chessapi/cache.jsonl (можно удалить, пересоздастся)
    Ключи: CHESSAPI_KEYS в /etc/chessapi.env, несколько через запятую; после правки restart.

