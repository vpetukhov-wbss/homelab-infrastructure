# Как да се свържеш с услугите

> The owner's connection sheet, in Bulgarian: every service, its overlay address and where
> its password lives. No secret is written here. Owned together with the service catalog in
> [architecture/overview.md](architecture/overview.md); update both when a service moves.

Обновено: **2026-12-22**.

Всичко е само през **WireGuard**: включи тунела на устройството си. Без него нищо от
това не отговаря, а от интернет и от локалната мрежа не отговаря никога. Между самите
машини всичко работи по същите адреси. Изключенията са таблото на Pulse и сайтът на
фирмата (без администрацията му): от 2026-12-07 рутерът препраща портове 443 и 80 към
node1 и те са публични. Проверено е отвътре, от вкъщи, през пренасочването на рутера;
отвън (например от мобилни данни) още не е проверено.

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

`ИМЕ` е името от колоната „Парола“ по-долу, например `vault_pg_password`. Паролата на
MongoDB е в друг файл: в командата горе напиши `mongodb.yml` вместо `db_secrets.yml`.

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
| MongoDB 8 | `10.44.0.4:27017`, replica set `homelab` | `root` | `vault_mongodb_root_password` (файл `mongodb.yml`) |
| TheBulgariaWeLost (твоят архив) | `https://bulgaria.homelab.<домейна>`, само през WireGuard | още няма акаунт: точка 13 в [owner-checklist.md](owner-checklist.md) | избираш я сам |
| The Cunning Bears (тестово копие) | публично `https://cunningbears.homelab.<домейна>` (от 2026-12-13); Seq `https://cunningbears-seq.homelab.<домейна>`, само през WireGuard | администратор: точка 15 в [owner-checklist.md](owner-checklist.md); Seq: `admin` | в `first-sign-in.txt` на node4 |
| LocalStack (AWS за разработка) | `http://10.44.0.4:4566` | ключове `test` / `test` (приема всякакви) | — |
| Seq (сървър за логове) | интерфейс и REST API: `https://seq.homelab.<домейна>` (от 2026-12-15; в браузър само с `https://`) или `http://10.44.0.4:8097`; за пращане на логове: `http://10.44.0.4:5341`; само през WireGuard (точка 16 в [owner-checklist.md](owner-checklist.md)) | `admin` | паролата и ключовете по източници: `scripts/show-passwords.sh`, в твой терминал на node4 |
| WBSS Content Studio (видео студио) | `https://studio.homelab.<домейна>/produce` (от 2026-12-22), само през WireGuard и само по името | един код за достъп, без име и регистрация | редът в `/srv/studio/login.env` на node4: в твой терминал, не през Claude (точка 18 в [owner-checklist.md](owner-checklist.md)) |
| Pulse (табло за наблюдение) | твоят изглед: `https://my.homelab.<домейна>` (от 2026-12-22) или `http://10.44.0.4:8088`, само през WireGuard; публично `https://pulse.homelab.<домейна>` (от 2026-12-07), където и ти си непознат | — (само за четене) | — |
| Сайтът на фирмата | публично `https://<домейна>` и порталът за получатели `https://portal.<домейна>` (от 2026-12-07); `https://www.<домейна>` пренасочва към `https://<домейна>` | — | — |
| Сайтът на фирмата, администрация | `https://admin.homelab.<домейна>`, само през WireGuard | още няма акаунт (правите го заедно с Claude) | — |

**Redis:** свързвай се през Sentinel, не директно. Основният Redis се мести при авария
(сега е на node2), а Sentinel винаги казва кой е.

**PostgreSQL:** след авария резервната база става основна ръчно
([runbook](runbooks/postgres-promotion.md)). Записвай в основната.

**Vault:** по име браузърът не предупреждава. По IP адреса предупреждава веднъж, защото
там сертификатът е самоподписан: Advanced, после Continue. Ако си забравил паролата,
Claude я сменя с ключа от хартията.

**MongoDB:** една машина, без резервна. Копира се всяка нощ с останалите бази. В Pulse
се вижда дали работи и колко памет взима.

**TheBulgariaWeLost:** пусната на 2026-12-07 на node4, в тестовия (staging) режим на самия
проект, и засега е само за теб. Има своя собствена MongoDB, различна от горната. Писмата
ѝ тръгват от пощата на фирмата (Zoho). Копие отива на node3 всяка нощ
([runbook](runbooks/bulgaria-archive.md)).

**The Cunning Bears:** тестово копие, пуснато на 2026-12-13 на node4. Stripe е в тестов
режим: плаща се с тестовата карта 4242 4242 4242 4242. Няма backup, данните може да
изчезнат ([runbook](runbooks/cunning-bears-test.md)).

**LocalStack:** версия 4.14.0, последната безплатна, замразена. Регион по избор, например
`eu-central-1`. За S3 включи path-style (`forcePathStyle` / `s3ForcePathStyle`), защото
адресът е IP. Работят S3, SQS, Lambda и EventBridge, проверени на 2026-12-06; има и
останалите безплатни услуги (DynamoDB, SNS, Kinesis и др.). Lambda тръгва в отделен
контейнер: първото пускане на нов runtime (например `python3.12`) тегли образа му и отнема
минута-две, после е около секунда. Вътре в Lambda `boto3` намира LocalStack сам.
**Рестарт на LocalStack или на node4 го изпразва:** не дръж там нищо, което не можеш да
създадеш пак (например със скрипт или Terraform).

**Seq:** пуснат на 2026-12-15 на node4. Приложението праща логове с ключа на своя източник
(`homelab`, `pulse`, `company` или `cunningbears`), например със Serilog Seq sink:
`serverUrl` е `http://10.44.0.4:5341`, а `apiKey` е ключът на източника. Събитие без ключ
получава 401. Ключът сам слага свойството `Application` на всяко събитие, каквото и да пише
в него. Събитията се пазят 14 дни (Debug и Verbose 2 дни) и не се копират, нарочно: копират
се само настройките. Още никое приложение не праща към него. Тестовото копие на The Cunning
Bears има свой собствен Seq (`https://cunningbears-seq.homelab.<домейна>`): той е отделен
от този и остава, докато копието не се премести на новия (решено на 2026-12-15, още не е
направено). Ключовете и новите източници: [runbook](runbooks/seq.md#sources-and-keys).

**WBSS Content Studio:** видео студиото на проекта ти, пуснато на 2026-12-22 на node4 (версия
`cc19596` на частното repo). Отваря се само през WireGuard и само по името. По адреса на node4
(`http://10.44.0.4:5187`) не се отваря, нарочно: този порт отговаря само на Caddy на node1.
Входът е един код за достъп; редът с него четеш сам в терминал на node4. Засега работи само в
режим на симулация: пробните видеа се правят с локалния глас на проекта, без поръчки в магазин и
без кредити в ElevenLabs. Реалният запис иска твоите стъпки
([runbook](runbooks/studio.md#real-recording)). Данните, видеата и ключовете на сесиите се
копират всяка нощ, криптирани, на node3 и на флашките, 14 дни ([runbook](runbooks/studio.md#backup)).

**Pulse:** от 2026-12-07 показва и четирите машини (с имена `gateway`, `data-1`,
`data-2`, `controller`) и 19 услуги. Не праща аларми: те идват както досега, от ntfy.
Публичното име работи от 2026-12-07: рутерът препраща портовете към node1. Отвън (например
от мобилни данни) още не е проверено.

**Сайтът на фирмата:** от 2026-12-07 работи на node4 зад node1 и е публичен: рутерът
препраща портовете. Отвън (например от мобилни данни) още не е проверено. Какво остава,
преди да го обявиш: точка 12 в [owner-checklist.md](owner-checklist.md).
Администрацията никога не е публична: отваря се само през WireGuard.

**SFTP:** при първото свързване програмата пита дали вярваш на сървъра. Отпечатъкът
трябва да е `SHA256:tLoIX665jE3r1rfZTeInmn82IzpJk3lD1fbNI1Y3AM4` (ED25519). Ако някога е
друг, не продължавай и пиши на Claude.

## Предстоят

Адресите са планът. Тук се отбелязват като работещи, когато са пуснати и проверени.

| Услуга | Етап | Адрес | Вход |
|---|---|---|---|
| Vaultwarden | 7 | `https://vaultwarden.homelab.<домейна>`, само през WireGuard | правиш си акаунт |
| Gitea, твоят акаунт | 10 | както горе | правиш си акаунт |

## Примери

~~~text
PostgreSQL:  postgresql://postgres:ПАРОЛА@10.44.0.2:5432/homelab
RabbitMQ:    amqp://homelab:ПАРОЛА@10.44.0.1:5672/%2Fhomelab
MongoDB:     mongodb://root:ПАРОЛА@10.44.0.4:27017/?authSource=admin&replicaSet=homelab
Redis:       Sentinel 10.44.0.1:26379,10.44.0.2:26379,10.44.0.3:26379, master homelab-redis
SFTP:        sftp -P 2022 homelab@10.44.0.1
~~~

## Проверка

Не е нужно ти да пускаш нищо. Claude проверява всяка услуга по нейния протокол от адрес
в диапазона на твоите устройства (`scripts/probe-as-device.sh`), по същия WireGuard път
като лаптопа ти, а имената и с проверка на сертификата. Последно: **2026-12-15, 24 от 24**, с MongoDB,
архива и Seq (двата му порта и името му). Pulse и сайтът на фирмата още не са в тази проба. LocalStack има и
проба за S3 и SQS: `scripts/localstack-smoke.py` (S3, SQS, Lambda и EventBridge).
