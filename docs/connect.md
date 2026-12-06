# Как да се свържеш с услугите

> The owner's connection sheet, in Bulgarian: every service, its overlay address and where
> its password lives. No secret is written here. Owned together with the service catalog in
> [architecture/overview.md](architecture/overview.md); update both when a service moves.

Обновено: **2026-12-06**.

Всичко е само през **WireGuard**: включи тунела на устройството си. Без него нищо от
това не отговаря, а от интернет и от локалната мрежа не отговаря никога. Между самите
машини всичко работи по същите адреси.

## Паролите

Тук няма пароли. Чети ги **в твой терминал на node4**, не в чата:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-vault view ../inventory/group_vars/homelab/db_secrets.yml | grep ИМЕ
~~~

`ИМЕ` е името от колоната „Парола“ по-долу, например `vault_pg_password`.

## Услугите

| Услуга | Адрес | Потребител | Парола |
|---|---|---|---|
| PostgreSQL 16, основна (запис) | `10.44.0.2:5432`, база `homelab` | `postgres` | `vault_pg_password` |
| PostgreSQL, резервна (само четене) | `10.44.0.3:5432` | `postgres` | `vault_pg_password` |
| Redis 7 (през Sentinel) | Sentinel: `10.44.0.1`, `10.44.0.2`, `10.44.0.3`, порт `26379`; име `homelab-redis` | — | `vault_redis_password` (и за Sentinel) |
| RabbitMQ | `10.44.0.1:5672`, vhost `/homelab` | `homelab` | `vault_rabbitmq_password` |
| RabbitMQ, уеб | `http://10.44.0.1:15672` | `homelab` | `vault_rabbitmq_password` |
| SFTP | `10.44.0.1`, порт `2022`, папка `upload` | `homelab` | без парола: с ключа на лаптопа ти (`vpetu@Legion`) |
| Vault | `https://10.44.0.1:8200/ui` | `vpetukhov` | твоята (не е на node4) |
| Gitea | `http://10.44.0.1/git/`, SSH `10.44.0.3:2223` | акаунтът идва (точка 4 в [чеклиста](owner-checklist.md)) | — |
| Хостинг за приложения | `http://10.44.0.1/` | — | — |

**Redis:** свързвай се през Sentinel, не директно. Основният Redis се мести при авария
(сега е на node2), а Sentinel винаги казва кой е.

**PostgreSQL:** след авария резервната база става основна ръчно
([runbook](runbooks/postgres-promotion.md)). Записвай в основната.

**Vault:** браузърът ще предупреди веднъж за сертификата (той е самоподписан):
Advanced, после Continue.

**SFTP:** при първото свързване програмата пита дали вярваш на сървъра. Отпечатъкът
трябва да е `SHA256:tLoIX665jE3r1rfZTeInmn82IzpJk3lD1fbNI1Y3AM4` (ED25519). Ако някога е
друг, не продължавай и пиши на Claude.

## Примери

~~~text
PostgreSQL:  postgresql://postgres:ПАРОЛА@10.44.0.2:5432/homelab
RabbitMQ:    amqp://homelab:ПАРОЛА@10.44.0.1:5672/%2Fhomelab
Redis:       Sentinel 10.44.0.1:26379,10.44.0.2:26379,10.44.0.3:26379, master homelab-redis
SFTP:        sftp -P 2022 homelab@10.44.0.1
~~~

## Проверка от лаптопа

Скриптът проверява всяка услуга по нейния протокол, без пароли, и пише `OK` или `НЕ`.
В PowerShell, с включен WireGuard:

~~~powershell
scp -P 2345 vpetukhov@10.44.0.4:probe-services.ps1 .
powershell -ExecutionPolicy Bypass -File .\probe-services.ps1
~~~

## Още не са пуснати

MongoDB, LocalStack, Vaultwarden и Pulse (на node4): ще се появят тук, когато работят.
