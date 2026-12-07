# Как да се свържеш с услугите

> The owner's connection sheet, in Bulgarian: every service, its overlay address and where
> its password lives. No secret is written here. Owned together with the service catalog in
> [architecture/overview.md](architecture/overview.md); update both when a service moves.

Обновено: **2026-12-07**.

Всичко е само през **WireGuard**: включи тунела на устройството си. Без него нищо от
това не отговаря, а от интернет и от локалната мрежа не отговаря никога. Между самите
машини всичко работи по същите адреси. Единственото изключение ще е таблото на Pulse:
то става публично, след като рутерът препраща портове 443 и 80 към node1.

`<домейна>` по-долу е домейнът на фирмата: в публичното repo не го пишем. Уеб услугите
имат имена с истински HTTPS сертификат, затова браузърът не предупреждава. Ако някое име
не се отваря, а IP адресът се отваря, DNS-ът на мрежата ти още помни стария запис:
минава до 9.12.2026. Дотогава ползвай IP адреса.

## Паролите

Тук няма пароли: repo-то е публично. Пазят се криптирани в ansible-vault на node4 и в
recovery bundle-а. Запиши ги в Bitwarden. Ако ти трябват пак, кажи на Claude „покажи
паролите“: той ти отваря прозорец, в който ги виждаш, и прозорецът се затваря с Enter.
Сам ги виждаш в терминал на node4 така:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-vault view ../inventory/group_vars/homelab/db_secrets.yml | grep ИМЕ
~~~

`ИМЕ` е името от колоната „Парола“ по-долу, например `vault_pg_password`.

## Работят сега

| Услуга | Адрес | Потребител | Парола |
|---|---|---|---|
| PostgreSQL 16, основна (запис) | `10.44.0.2:5432`, база `homelab` | `postgres` | `vault_pg_password` |
| PostgreSQL, резервна (само четене) | `10.44.0.3:5432` | `postgres` | `vault_pg_password` |
| Redis 7 (през Sentinel) | Sentinel: `10.44.0.1`, `10.44.0.2`, `10.44.0.3`, порт `26379`; име `homelab-redis` | — | `vault_redis_password` (и за Sentinel) |
| RabbitMQ | `10.44.0.1:5672`, vhost `/homelab` | `homelab` (администратор) | `vault_rabbitmq_password` |
| RabbitMQ, уеб | `https://rabbitmq.homelab.<домейна>` (или `http://10.44.0.1:15672`) | `homelab` | `vault_rabbitmq_password` |
| SFTP | `10.44.0.1`, порт `2022`, папка `upload` | `homelab` | без парола: с ключа на лаптопа ти (`vpetu@Legion`) |
| Vault | `https://vault.homelab.<домейна>/ui` (или `https://10.44.0.1:8200/ui`), метод „Username“ | `vpetukhov` | твоята, от инициализацията на 2026-12-06 (не е записана на node4) |
| Gitea | `https://git.homelab.<домейна>`, SSH `10.44.0.3:2223` | още няма акаунт (етап 10) | — |
| Хостинг за приложения | `http://10.44.0.3:8080` | — | — |
| LocalStack (AWS за разработка) | `http://10.44.0.4:4566` | ключове `test` / `test` (приема всякакви) | — |
| Pulse (табло за наблюдение) | `http://10.44.0.4:8088`; публично `https://pulse.homelab.<домейна>`, когато рутерът препраща 443 и 80 | — (само за четене) | — |

**Redis:** свързвай се през Sentinel, не директно. Основният Redis се мести при авария
(сега е на node2), а Sentinel винаги казва кой е.

**PostgreSQL:** след авария резервната база става основна ръчно
([runbook](runbooks/postgres-promotion.md)). Записвай в основната.

**Vault:** по име браузърът не предупреждава. По IP адреса предупреждава веднъж, защото
там сертификатът е самоподписан: Advanced, после Continue. Ако си забравил паролата,
Claude я сменя с ключа от хартията.

**LocalStack:** версия 4.14.0, последната безплатна, замразена. Регион по избор, например
`eu-central-1`. За S3 включи path-style (`forcePathStyle` / `s3ForcePathStyle`), защото
адресът е IP. Работят S3, SQS, Lambda и EventBridge, проверени на 2026-12-06; има и
останалите безплатни услуги (DynamoDB, SNS, Kinesis и др.). Lambda тръгва в отделен
контейнер: първото пускане на нов runtime (например `python3.12`) тегли образа му и отнема
минута-две, после е около секунда. Вътре в Lambda `boto3` намира LocalStack сам.
**Рестарт на LocalStack или на node4 го изпразва:** не дръж там нищо, което не можеш да
създадеш пак (например със скрипт или Terraform).

**Pulse:** от 2026-12-07 показва и четирите машини (с имена `gateway`, `data-1`,
`data-2`, `controller`) и 19 услуги. Не праща аларми: те идват както досега, от ntfy.
Публичното име вече работи на node1, но отвън не се отваря, докато рутерът не препраща
портовете (точка 11 в [owner-checklist.md](owner-checklist.md)).

**SFTP:** при първото свързване програмата пита дали вярваш на сървъра. Отпечатъкът
трябва да е `SHA256:tLoIX665jE3r1rfZTeInmn82IzpJk3lD1fbNI1Y3AM4` (ED25519). Ако някога е
друг, не продължавай и пиши на Claude.

## Предстоят

Адресите са планът. Тук се отбелязват като работещи, когато са пуснати и проверени.

| Услуга | Етап | Адрес | Вход |
|---|---|---|---|
| Vaultwarden | 7 | `https://vaultwarden.homelab.<домейна>`, само през WireGuard | правиш си акаунт |
| MongoDB | 8 | `10.44.0.4:27017` | нова парола в ansible-vault |
| Gitea, твоят акаунт | 10 | както горе | правиш си акаунт |

MongoDB чака рестарта на node4 (етап 2): с сегашното ядро не тръгва.

## Примери

~~~text
PostgreSQL:  postgresql://postgres:ПАРОЛА@10.44.0.2:5432/homelab
RabbitMQ:    amqp://homelab:ПАРОЛА@10.44.0.1:5672/%2Fhomelab
Redis:       Sentinel 10.44.0.1:26379,10.44.0.2:26379,10.44.0.3:26379, master homelab-redis
SFTP:        sftp -P 2022 homelab@10.44.0.1
~~~

## Проверка

Не е нужно ти да пускаш нищо. Claude проверява всяка услуга по нейния протокол от адрес
в диапазона на твоите устройства (`scripts/probe-as-device.sh`), по същия WireGuard път
като лаптопа ти, а имената и с проверка на сертификата. Последно: **2026-12-07, 19 от 19**.
Pulse още не е в тази проба. LocalStack има и проба за S3 и SQS:
`scripts/localstack-smoke.py` (S3, SQS, Lambda и EventBridge).
