# Аккаунты Dark Knight: вход через Google на нашем сервере

Схема: приложение получает от Google `id_token`, отправляет его на `AUTH_BASE_URL/v1/auth/google` и получает свои токены
сервера (access на 15 минут, refresh с ротацией). Refresh-токен и профиль лежат в `flutter_secure_storage`
(Android Keystore), access-токен только в памяти. Разборы синхронизируются с сервером (`lib/sync_service.dart`).
Supabase не используется.

Вход включён только на Android/iOS и только если при сборке задан `GOOGLE_WEB_CLIENT_ID`. На Windows и без ключей
приложение работает как раньше: без входа и без синхронизации.

## 1. Google Cloud

Один проект Google Cloud, раздел **APIs & Services → Credentials**.

1. **OAuth consent screen**: название, почта поддержки. Пока экран в статусе «Testing», войти могут только
   добавленные «Test users»; для всех нужно опубликовать («In production»).
2. **OAuth client ID → Web application** («Dark Knight Web»). Его Client ID это `GOOGLE_WEB_CLIENT_ID`.
   Этот же Client ID сервер должен считать допустимым `aud` при проверке `id_token` (важно: сервер проверяет
   подпись, `iss`, `exp` и именно этот `aud`). Secret приложению не нужен и в приложение не попадает.
3. **OAuth client ID → Android** («Dark Knight Android»): имя пакета (`applicationId`) и **SHA-1** ключа подписи.
   Нужны отдельные клиенты (или отдельные записи) для каждого ключа:
   * debug-ключ разработчика;
   * upload-ключ релиза;
   * если включена подпись Google Play App Signing, то SHA-1 из Play Console → Setup → App integrity.

   Узнать SHA-1 debug-ключа: `cd android && ./gradlew signingReport` (строка SHA1 у `debug`), либо
   `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android`.
   Файл `google-services.json` не нужен: Firebase не используется.
4. iOS (позже): клиент типа iOS с bundle id; его Client ID пойдёт в `GOOGLE_IOS_CLIENT_ID`, а `GOOGLE_WEB_CLIENT_ID`
   остаётся тем же.

Android-клиент сам по себе в код не вписывается: Google находит его по имени пакета и SHA-1. Если вход даёт ошибку
`clientConfigurationError` или `canceled` без окна выбора, почти всегда не совпадает SHA-1 или имя пакета.

## 2. Ключи запуска: env.json

Скопируйте `env.example.json` в `env.json` (он в `.gitignore`, в репозиторий не попадает) и заполните:

```json
{
  "AUTH_BASE_URL": "https://api.zackzack-hilfe.de",
  "GOOGLE_WEB_CLIENT_ID": "<Web client ID>.apps.googleusercontent.com",
  "GOOGLE_IOS_CLIENT_ID": "",
  "ENGINE_URL": "https://api.zackzack-hilfe.de",
  "ENGINE_KEY": "<ключ сервера анализа>"
}
```

`AUTH_BASE_URL` по умолчанию `https://api.zackzack-hilfe.de`. В релизной сборке адрес с `http://` не принимается:
приложение при запуске останавливается с ошибкой.

## 3. Запуск и сборка

```bash
flutter pub get
flutter run --dart-define-from-file=env.json                  # телефон или эмулятор Android
flutter build appbundle --release --dart-define-from-file=env.json   # для Google Play
flutter analyze && flutter test
```

На Windows `flutter run -d windows` работает без `env.json`: вход выключен.

## 4. Папка android/ (в присланном архиве её нет)

Папку молча не создавал. Если Android-проект лежит отдельно, внесите там; если нет, `flutter create --platforms=android .`
создаст её (проверьте, что `lib/` и `pubspec.yaml` не изменились).

* `android/app/build.gradle(.kts)`: `applicationId` совпадает с именем пакета в Android-клиенте Google Cloud;
  `minSdk` не ниже **23** (требует `flutter_secure_storage`); `compileSdk`/`targetSdk` по требованиям Google Play.
* `android/app/src/main/AndroidManifest.xml`: `<uses-permission android:name="android.permission.INTERNET"/>`
  (в шаблоне Flutter оно есть только в debug-манифесте, без него релиз не выйдет в сеть).
* Релизная подпись (`key.properties`, keystore) настраивается как обычно; её SHA-1 нужен в п. 1.3.
* Резервное копирование Android (`android:allowBackup`) лучше выключить или исключить хранилище токенов:
  `android:allowBackup="false"` в `<application>`.

## 5. Что требуется от сервера

Контракт в задании: `/v1/auth/google`, `/refresh`, `/logout`, `/me`, `/account/delete`, `/v1/sync/items`, `/v1/sync/status`.
Приложение использует: `google`, `refresh`, `logout`, `account/delete`, `sync/items` (GET и PUT). Для удаления
аккаунта приложение просит свежий вход через Google и отправляет новый `id_token`.

## 6. Проверка вручную

1. Первый вход: экран «Войти через Google», затем главный экран; в «Профиль → Аккаунт» видна почта и статус синхронизации.
2. Разберите партию, подождите около 5 секунд: статус «Синхронизировано», запись появилась на сервере.
3. Выйти: данные разборов и шахматный ник на устройстве очищаются; повторный вход возвращает разборы из облака.
4. Режим полёта: разбор не теряется, статус «Не удалось синхронизировать, повторим позже», после появления сети отправка
   завершается сама.
5. Удалить аккаунт: подтверждение, повторный вход через Google, затем экран входа.
