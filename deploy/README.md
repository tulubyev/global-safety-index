# GitHub Actions → Dhost

## Что делает workflow

На PR проверяются backend, отказоустойчивость deploy.sh и сборки обоих Docker-образов.
На main и при ручном запуске публикуются:

- `ghcr.io/tulubyev/global-safety-index-api:<полный SHA>`
- `ghcr.io/tulubyev/global-safety-index-frontend:<полный SHA>`

Публикация использует GITHUB_TOKEN с packages:write. Серверный деплой включается
только repository variable `DEPLOY_ENABLED=true`. До подключения сервера оставьте
её `false`: проверки и публикация работают, production не переключается.

Образы скачиваются оба до переключения; сервер фиксирует полученные digest.
Скрипт сохраняет предыдущие локальные образы, в том числе при первом переходе
с ручной сборки. Compose ждёт healthy, затем проверяются данные через `/api/meta`
и HTML frontend, затем реальные HTTPS-маршруты Traefik на самом Dhost с проверкой
сертификата и содержимого метаданных. При неуспехе возвращаются предыдущие образы и job падает.
После SSH workflow дополнительно проверяет публичный HTTPS. Сбой этой внешней
проверки помечает job как неуспешный, но не запускает откат автоматически:
причиной могут быть DNS/TLS или сеть runner, а не приложение.

Миграции БД, восстановление дампов и обновление показателей в деплой не входят.
Конкурирующие деплои блокируются в Actions и на сервере. Ручной rerun старого
коммита не может заменить более новый main; для явного отката используется
серверная команда ниже.

## Первое подключение

1. Объединить PR с workflow, дождаться успешной публикации. Перевести оба пакета
   GHCR в Public в настройках пакета GitHub либо настроить отдельный read:packages
   доступ root Docker на Dhost. Перед деплоем проверить доступность обоих образов.
2. Использовать отдельную пару Ed25519 для Safety. Приватный ключ хранится только
   в Actions secret `DEPLOY_SSH_KEY`; публичный передаётся bootstrap.sh.
3. Из проверенного checkout/архива конкретного SHA установить серверные файлы:

   ```bash
   sudo bash deploy/bootstrap.sh /path/to/safety-deploy.pub
   ```

   Скрипт создаёт отдельного пользователя `safety-deploy`, ограниченный SSH-ключ,
   sudo-доступ только к `/usr/local/sbin/safety-deploy` и root-owned конфигурацию
   в `/opt/safety-deploy/compose.yml`. Приложение при установке не перезапускается.
   У пользователя не должно быть других ключей: bootstrap управляет его authorized_keys.
   Для обновления deploy.sh/Compose повторите установку из проверенного коммита.
   Workflow не может заменить эти административные файлы сам.

4. Сохранить secrets:
   - `DEPLOY_HOST`: адрес Dhost;
   - `DEPLOY_USER`: `safety-deploy`;
   - `DEPLOY_SSH_KEY`: выделенный приватный ключ;
   - `DEPLOY_KNOWN_HOSTS`: `<DEPLOY_HOST> ssh-ed25519 <ключ сервера>`.

   Публичный ключ сервера сверяется через уже открытую доверенную сессию Dhost
   (его выводит bootstrap). Не доверяйте одному ssh-keyscan без сверки.
5. Проверить на Dhost `docker pull` обоих образов полного SHA. Проверить Compose:

   ```bash
   sudo env SAFETY_API_IMAGE=ghcr.io/tulubyev/global-safety-index-api:SHA \
     SAFETY_FRONTEND_IMAGE=ghcr.io/tulubyev/global-safety-index-frontend:SHA \
     docker compose -p safety --env-file /dev/null \
       -f /opt/safety-deploy/compose.yml config --quiet
   ```

6. Включить `DEPLOY_ENABLED=true`, запустить workflow вручную для main и дождаться
   всех проверок. Сохранить результат первой выкладки и проверить карту браузером.

Приложение продолжает читать `/var/www/safety/backend/.env`; пароль БД в GitHub
не передаётся. Проверки перед первым переключением требуют существующие
контейнеры safety-api/safety-frontend, сети traefik-public и dhost-database.

## Откат и диагностика

Явная выкладка ранее опубликованной пары (полный SHA, не latest):

```bash
sudo /usr/local/sbin/safety-deploy "deploy <40-character SHA>"
```

Состояние последнего успешного переключения/отката: `/var/lib/safety-deploy/current.env`.
Локальные теги `safety-rollback-api:previous` и `safety-rollback-frontend:previous`
хранят пару до последнего переключения. Не удаляйте их при очистке Docker.
Файл состояния можно использовать для ручного запуска Compose с `--env-file`.
Если откат тоже не прошёл, job сообщает `ROLLBACK FAILED`; проверяйте контейнеры,
подключение к БД и доступность предыдущих образов. Деплой не откатывает БД.

Серверный код вызывается фиксированной SSH-командой и принимает только `deploy SHA`.
Ключ не может открывать shell или перенаправлять порты. Доступ к публикации
production-образов и main всё равно остаётся привилегированным: образы содержат
исполняемый код приложения с доступом к его базе.

Секреты и настройки сохраняются серверными бэкапами отдельно от образов.
Не используйте обычный `git pull` на сервере как шаг Actions: root-owned deploy
не исполняет обновляемые файлы из рабочего клона.
