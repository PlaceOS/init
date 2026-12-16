# PlaceOS Init Container

[![Build](https://github.com/PlaceOS/init/actions/workflows/build.yml/badge.svg)](https://github.com/PlaceOS/init/actions/workflows/build.yml)
[![CI](https://github.com/PlaceOS/init/actions/workflows/ci.yml/badge.svg)](https://github.com/PlaceOS/init/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/Changelog-available-github.svg)](/CHANGELOG.md)

A set of scripts for initialization of PlaceOS.

## Database Compatibility

PostgreSQL 17 is recommended (and required by `placeos/init` image)

PostgreSQL 15 & 16 compatible images are also available: `placeos/init_pg15`, `placeos/init_pg16`

The PostgreSQL client version must match the PostgreSQL server's major version for backup tasks to function.

## Usage

The scripts are methods wrapped by a [sam.cr](https://github.com/imdrasil/sam.cr) interface. Most use named arguments which are used as [described here](https://github.com/imdrasil/sam.cr#tasks-with-arguments).

Execute scripts as one-off container jobs.

## Upgrading encrypted settings and credentials

Both `start` and `task db:init` encrypt legacy settings, settings versions and credentials after SQL migrations. Configure init with the same `PLACE_SERVER_SECRET` as the services that read settings. Stop existing writers and upgrade all readers before running init or allowing new writes. Older readers expect plaintext for `None` settings and credentials. The migration preserves visibility and can be rerun. Rolling back SQL migrations does not decrypt these values.

## Example

```bash
# Initialize PostgreSQL database
docker-compose run --no-deps -it init task db:init host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Roll back the last migration
docker-compose run --no-deps -it init task db:down host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Roll back to a specific migration version (rolls down until current <= target)
docker-compose run --no-deps -it init task db:down target=20240101000000 host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Inspect migration status / current version
docker-compose run --no-deps -it init task db:status host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
docker-compose run --no-deps -it init task db:version host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Dump PostgreSQL database to local filesystem
docker-compose run --no-deps -it init task db:dump host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Restore PostgreSQL database from local filesystem dump
docker-compose run --no-deps -it init task db:restore path=DUMP_FILE_LOCATION host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD
```

```bash
# Migrate RethinkDB dump to PostgreSQL database
docker-compose run --no-deps -it init task migrate:rethink_dump path=DUMP_FILE_LOCATION host=$PG_HOST port=$PG_PORT db=$PG_DB user=$PG_USER password=$PG_PASSWORD clean_before=true
```

```bash
# Migrate desks from level zone `desks` metadata to assets, remap desk bookings and short urls (QR codes), backfill asset zones and enable `desks.use_assets`
# runs in a single transaction and is safe to re-run, `dry_run=true` prints the summary and rolls back
docker-compose run --no-deps -it init task migrate:desk_assets dry_run=true
```

```bash
# Create a set of placeholder records
docker-compose run --no-deps -it init task create:placeholder
```

```bash
# Create an Authority
docker-compose run --no-deps -it init task create:authority domain="localhost:8080"
```

```bash
# Create a backoffice application hosted on `http://localhost:4200`
docker-compose run --no-deps -it init task create:application \
    authority_id=<authority_id> \
    name="development" \
    base="http://localhost:4200" \
    redirect_uri="http://localhost:4200/backoffice/oauth-resp.html"
```

```bash
# Create a User
docker-compose run --no-deps -it init task create:user \
    authority_id="s0mek1nd4UUID" \
    email="support@place.tech" \
    username="burger" \
    password="burgerR00lz" \
    sys_admin=true \
    support=true
```
 
```bash
# Restore to a database backup from S3
docker-compose run --no-deps -it init task restore:pg \
    pg_host=$PG_HOST \
    pg_port=$PG_PORT \
    pg_db=$PG_DB \
    pg_user=$PG_USER \
    pg_password=$PG_PASS \
    force_restore=$PG_FORCE_RESTORE \
    aws_region=$AWS_REGION \
    aws_s3_bucket=$AWS_S3_BUCKET \
    aws_s3_object=$AWS_S3_BUCKET \
    aws_key=$AWS_KEY \
    aws_secret=$AWS_SECRET
```

```bash
# Restore to a database backup from filesystem
docker-compose run --no-deps \
    -v /etc/placeos/pg_dump_2020-07-14T14_26_19.gz:/pg-dump.gz:Z \
    init task db:restore user=$PG_USER  password=$PG_PASS db=$PG_DB path=/pg-dump.gz
```

## Initialization

The default entrypoint to the init container generates a User, Authority, and Application dependent on the environment variables below.

- `email`: `PLACE_EMAIL`, required.
- `username`: `PLACE_USERNAME`, required.
- `password`: `PLACE_PASSWORD`, required.
- `application_name`: `PLACE_APPLICATION` || `"backoffice"`
- `domain`: `PLACE_DOMAIN` || `"localhost:8080"`
- `tls`: `PLACE_TLS == "true"`
- `auth_host`: `PLACE_AUTH_HOST` || `"auth"`
- `development`: `ENV == "development"`
- `backoffice_branch`: `PLACE_BACKOFFICE_BRANCH`, `build/prod` or `build/dev` dependent on environment.
- `backoffice_commmit`: `PLACE_BACKOFFICE_COMMIT` ||`"HEAD"`

### Management access on an existing cluster

Set `PLACE_DOMAIN` to the platform administrator's hostname and run normal
init startup with the cluster's existing database connection and secrets.
On an upgrade, init marks that domain's organisation as staff of the management
partner in place. The domain, existing users and credentials, organisation ID,
estate, configuration and organisation grants are preserved. An unowned or new
configured domain is attached to a management staff organisation.

Duplicate records for the configured hostname require resolution first. If its
organisation also owns another domain, init refuses to promote the shared
organisation because that would give the other domain's administrators cluster
reach. Use a domain with an exclusive organisation or review the shared
ownership before promoting it.

Sign in as a system administrator on `PLACE_DOMAIN` and verify that
`/api/engine/v2/organisations/current` reports `reach: cluster`. Use the REST
reconciliation inventory to review unresolved ownership before enabling
`PLACE_TENANCY_ENFORCE` for customer traffic.

## Backup Container

`Dockerfile.pg-backup` generates a container that will backup the state of PG to `S3` or `Azure Storage` depending on the environment variables.
By default, the backup will take place at midnight every day.

#### Common

- `cron`: `BACKUP_CRON` || `0 0 * * *`
- `pg_host`: `PG_HOST` || `"localhost"`
- `pg_port`: `PG_PORT` || `5432`
- `pg_db`: `PG_DB`, required.
- `pg_user`: `PG_USER`, required.
- `pg_password`: `PG_PASS`, required.
- `postfix`: `PG_DUMP_POSTFIX`

#### S3

- `aws_region`: `AWS_REGION`, required.
- `aws_key`: `AWS_KEY`, required,
- `aws_secret`: `AWS_SECRET`, required.
- `aws_s3_bucket`: `AWS_S3_BUCKET`, required.
- `aws_kms_key_id`: `AWS_KMS_KEY_ID`

#### Azure Storage

- `az_account`: `AZURE_STORAGE_ACCOUNT_NAME`. Use either combination of `az_account/az_key` **OR** `az_connstr`
- `az_key`: `AZURE_STORAGE_ACCOUNT_KEY`
- `az_connstr`: `AZURE_STORAGE_CONNECTION_STRING`
- `az_container`: `AZURE_STORAGE_CONTAINER`, required.

## Scripts

- `help`: List all defined tasks

- `check:user`: Check for existence of a user
    * `domain`: The PlaceOS domain the user is associated with (e.g. `example.com`). Required.
    * `email`: Email of the user (e.g. `alice@example.com`). Required.

- `create:placeholders`: Creates a representative set of documents in RethinkDB

- `create:authority`: Creates an Authority
    * `domain`: Defaults to `PLACE_DOMAIN` || `"localhost:8080"`
    * `tls`: Defaults to `PLACE_TLS` || `false`

- `create:application`: Creates an Application
    * `authority`: Authority ID. Required.
    * `base`: Defaults to `"http://localhost:8080"`
    * `name`: Defaults to `"backoffice"`
    * `redirect_uri`: Defaults to `"#{base}/#{name}/oauth-resp.html"`
    * `scope`: Defaults to `"public"`

- `create:user`: Creates a User
    * `authority_id`: Id of Authority. Required.
    * `email`: Email of user. Required.
    * `username`: Username of user. Required.
    * `password`: Password of user. Required.
    * `sys_admin`: Defaults to `false`
    * `support`: Defaults to `false`

- `backup:pg`: Backup PostgreSQL DB to S3.
    * `pg_host`: Defaults to `PG_HOST` || `"localhost"`
    * `pg_port`: Defaults to `PG_PORT` || `5432`
    * `pg_db`: Defaults to `PG_DB`, or the postgres database
    * `pg_user`: Defaulto `PG_USER`, or postgres
    * `pg_password`: Defaults to `PG_PASS`
    * `postfix`: Defaults to `PG_DUMP_POSTFIX`
    * `aws_s3_bucket`: Defaults to `AWS_S3_BUCKET`, required.
    * `aws_region`: Defaults to `AWS_REGION`, required.
    * `aws_key`: Defaults to `AWS_KEY`, required,
    * `aws_secret`: Defaults to `AWS_SECRET`, required.
    * `aws_kms_key_id`: Defaults to `AWS_KMS_KEY_ID`

- `backup:az`: Backup PostgreSQL DB to Azure Storage.
    * `pg_host`: Defaults to `PG_HOST` || `"localhost"`
    * `pg_port`: Defaults to `PG_PORT` || `5432`
    * `pg_db`: Defaults to `PG_DB`, or the postgres database
    * `pg_user`: Defaulto `PG_USER`, or postgres
    * `pg_password`: Defaults to `PG_PASS`
    * `postfix`: Defaults to `PG_DUMP_POSTFIX`
    * `az_account`: Defaults to `AZURE_STORAGE_ACCOUNT_NAME`. Use either combination of `az_account/az_key` OR `az_connstr`
    * `az_key`: Defaults to `AZURE_STORAGE_ACCOUNT_KEY`.
    * `az_connstr`: Defaults to `AZURE_STORAGE_CONNECTION_STRING`,
    * `az_container`: Defaults to `AZURE_STORAGE_CONTAINER`, required.

- `secret:rotate_server_secret`: Rotate from old server secret to current value in `PLACE_SERVER_SECRET`
    * `old_secret`: The previous value of `PLACE_SERVER_SECRET`, required.

- `restore:pg`: Restore PostgreSQL DB from S3.
    * `pg_host`: Defaults to `PG_HOST` || `"localhost"`
    * `pg_port`: Defaults to `PG_PORT` || `5432`
    * `pg_db`: Defaults to `PG_DB`, or the postgres database
    * `pg_user`: Defaulto `PG_USER`, or postgres
    * `pg_password`: Defaults to `PG_PASS`
    * `force_restore`: Defaults to `PG_FORCE_RESTORE` || `false`
    * `aws_s3_object`: Object to restore DB from. Defaults to `AWS_S3_BUCKET`, required.
    * `aws_s3_bucket`: Defaults to `AWS_S3_BUCKET`, required.
    * `aws_region`: Defaults to `AWS_REGION`, required.
    * `aws_key`: Defaults to `AWS_KEY`, required,
    * `aws_secret`: Defaults to `AWS_SECRET`, required.
    * `aws_kms_key_id`: Defaults to `AWS_KMS_KEY_ID`

- `restore:az`: Restore PostgreSQL DB from Azure Storage Blob.
    * `pg_host`: Defaults to `PG_HOST` || `"localhost"`
    * `pg_port`: Defaults to `PG_PORT` || `5432`
    * `pg_db`: Defaults to `PG_DB`, or the postgres database
    * `pg_user`: Defaulto `PG_USER`, or postgres
    * `pg_password`: Defaults to `PG_PASS`
    * `force_restore`: Defaults to `PG_FORCE_RESTORE` || `false`
    * `az_account`: Defaults to `AZURE_STORAGE_ACCOUNT_NAME`. Use either combination of `az_account/az_key` OR `az_connstr`
    * `az_key`: Defaults to `AZURE_STORAGE_ACCOUNT_KEY`.
    * `az_connstr`: Defaults to `AZURE_STORAGE_CONNECTION_STRING`,
    * `az_container`: Defaults to `AZURE_STORAGE_CONTAINER`, required.
    * `az_blob_object`: Object to restore DB from. Defaults to `AZURE_STORAGE_BLOB_OBJECT`, required.

- `drop`: Drops the PostgreSQL DB
    * Runs `drop:db` via environmental configuration

- `drop:db`: Drops all PostgreSQL DB tables
    * `db`: Defaults `PG_DB` || `"postgres"`
    * `host`: Defaults to `PG_HOST` || `"localhost"`
    * `port`: Defaults to `PG_PORT` || `5432`
    * `user`: Defaults to `PG_USER` || `"postgres"`
    * `password`: Defaults to `PG_PASS` || `""`

- `db:down`: Roll back the last migration, or down to a specific version.
    * `db`: Defaults `PG_DB` || `"postgres"`
    * `host`: Defaults to `PG_HOST` || `"localhost"`
    * `port`: Defaults to `PG_PORT` || `5432`
    * `user`: Defaults to `PG_USER` || `"postgres"`
    * `password`: Defaults to `PG_PASS` || `""`
    * `target`: Optional version (e.g. `20240101000000`). When supplied, rolls down repeatedly until the current version is `<= target`. Use `target=0` to revert all migrations.

- `db:redo`: Re-run the last migration (rolls back, then re-applies).

- `db:status`: Show migration status for each migration.

- `db:version`: Print the current database migration version.

- `db:clean`: Clean PostgreSQL Database by deleting old records.
    * `db`: Defaults `PG_DB` || `"postgres"`
    * `host`: Defaults to `PG_HOST` || `"localhost"`
    * `port`: Defaults to `PG_PORT` || `5432`
    * `user`: Defaults to `PG_USER` || `"postgres"`
    * `password`: Defaults to `PG_PASS` || `""`
    * `interval`: Data interval, required

> For `interval` syntax refer to [Postgresql Interval datatype](https://www.postgresql.org/docs/current/datatype-datetime.html#DATATYPE-INTERVAL-INPUT)
```

## Development

- Create a function in a relevant file under `src/tasks`
- Write the task binding in `src/sam.cr`
- Document it
