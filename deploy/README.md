# Self-hosting Umami

Everything here is optional. UmamiKit works against any Umami instance you can
reach over HTTPS; this folder is the deployment that has actually been run in
production for a small app portfolio.

## What is here

| File | Purpose |
| --- | --- |
| `compose.yml` | Umami 3.5.1, Postgres 17, Caddy, log rotation |
| `Caddyfile` | Automatic TLS for one hostname |
| `bootstrap.sh` | Docker, UFW, key-only SSH, unattended upgrades, nightly dump |
| `.env.example` | The three secrets you need to generate |

## Where to run it

| Option | Cost | Snapshots | Notes |
| --- | --- | --- | --- |
| **Hetzner CX23 / CAX11** | €5.49–5.99/mo | Paid per GB | **Default recommendation.** Reliable hardware, API, EU locations. |
| **RackNerd 2 GB** | ~$30/yr | No | Cheapest sensible box. Bring your own backups. |
| **Netcup VPS pico** | ~€2/mo | Included | Cheapest with snapshots. EU only. |
| **Contabo VPS 1** | ~€4.40/mo | Included | Lots of RAM, oversold I/O. |
| **Coolify on a VPS** | VPS + free | Provider | Several services, one UI. |
| **Railway / Fly.io** | ~$5/mo | Volume | Zero sysadmin. |
| **Umami Cloud** | Free tier, then paid | n/a | Not self-hosted, same API. |

Sizing: 1 GB is the floor for Umami plus Postgres plus Caddy, 2–4 GB is
comfortable at a few hundred thousand events per month. Umami v3 only needs
ClickHouse above that.

**Snapshots are not backups.** They live in the same account, on the same
provider, and restore the whole disk. They save you from a bad upgrade, not from
a dropped table or a lost provider. Keep the nightly dump, and keep provider
backups on if you care about the machine itself.

## Quick start

On a fresh Ubuntu 22.04, 24.04 or 26.04 box, as root:

```bash
scp -r deploy root@your-server:/root/
ssh root@your-server 'bash /root/deploy/bootstrap.sh'
```

That installs Docker, UFW (22/80/443 only), key-only SSH, unattended security
updates, and `/srv/umami/backup.sh` on a 03:15 cron with 14-day retention.

Create the DNS record **before** starting Caddy, so it can answer the ACME
challenge:

```
metrics.example.com.   A   <server-ipv4>   TTL 300
```

Then:

```bash
cd /srv/umami
sed -i 's/metrics.example.com/metrics.yourdomain.com/' Caddyfile
printf 'APP_SECRET=%s\nTWO_FACTOR_ENCRYPTION_KEY=%s\nPOSTGRES_PASSWORD=%s\n' \
  "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" "$(openssl rand -hex 24)" > .env
chmod 600 .env

docker compose up -d
docker compose logs -f caddy   # wait for "certificate obtained successfully"
curl -fsS https://metrics.yourdomain.com/api/heartbeat
```

Postgres is not published on the host; only Caddy is.

## After install

1. Log in at `/login` with `admin` / `umami` and change the password immediately.
2. Create one website for production and a second for development.
3. Copy each website UUID into the app's `Info.plist` as `UmamiWebsiteID` and
   `UmamiDebugWebsiteID`.

Debug builds only read the debug ID, so simulator traffic never touches
production charts.

## Operations

- **Backup:** `/srv/umami/backup.sh`, nightly, 14 rotated `pg_dump` files in
  `/srv/backups`. Restore one with:
  ```bash
  docker compose stop umami
  docker compose exec -T db psql -U umami -d postgres \
    -c 'DROP DATABASE umami WITH (FORCE);' -c 'CREATE DATABASE umami OWNER umami;'
  gunzip -c /srv/backups/umami-2026-01-01.sql.gz \
    | docker compose exec -T db psql -U umami -d umami
  docker compose start umami
  ```
- **Health:** `curl -fsS https://metrics.example.com/api/heartbeat`
- **Updates:** bump the image tag, take a dump, `docker compose pull && docker compose up -d`.
  The database migrates itself on boot.
- **Retention:** Umami keeps events forever. To cap it:
  `DELETE FROM website_event WHERE created_at < now() - interval '400 days';`
- **Logs** are capped at 10 MB x 3 per container. A public origin gets scanned
  constantly; without a cap those requests eventually fill the disk.

## Security notes

- Key-only SSH, no passwords. Confirm a second session works before closing the
  first one.
- Only 22, 80 and 443 are open. Postgres is on the compose network only.
- If you later put Cloudflare in front, keep it on **Full (strict)** and leave
  Bot Fight Mode off, or API posts get challenge pages instead of 200s. Caddy
  needs a DNS-only record to obtain its certificate.
- Backups and `.env` are chmod 600. Nothing else in `/srv/umami` is secret.

## Troubleshooting

| Symptom | Cause |
| --- | --- |
| Caddy loops on `tls-alpn` | DNS record is proxied. Set it to DNS only. |
| `502` from Caddy | Umami is still booting, or Postgres is unhealthy. Check `docker compose ps`. |
| Events accepted but missing in the dashboard | Wrong website ID, or the app is in Debug without `UmamiDebugWebsiteID`. |
| `Website not found` in `docker compose logs umami` | The `website` UUID sent by the app does not exist on that instance. |
