#!/usr/bin/env bash
#
# One-time setup for a fresh Hetzner Ubuntu box running Umami.
# Run as root: bash bootstrap.sh
#
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Run as root." >&2
    exit 1
fi

echo "==> Base packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get -y install ca-certificates curl gnupg ufw unattended-upgrades

echo "==> Docker"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

# shellcheck disable=SC1091
CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"

if ! curl -fsS "https://download.docker.com/linux/ubuntu/dists/${CODENAME}/Release" >/dev/null; then
    echo "Docker has no packages for '${CODENAME}' yet." >&2
    echo "Rebuild on Ubuntu 24.04 LTS, or install Docker from Ubuntu's own repo." >&2
    exit 1
fi

cat >/etc/apt/sources.list.d/docker.list <<EOF
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable
EOF

apt-get update
apt-get -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker

echo "==> Automatic security updates"
dpkg-reconfigure -f noninteractive unattended-upgrades

echo "==> Firewall"
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "==> SSH: keys only"
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sed -i 's/^#\?KbdInteractiveAuthentication.*/KbdInteractiveAuthentication no/' /etc/ssh/sshd_config
systemctl reload sshd 2>/dev/null || systemctl reload ssh

echo "==> Directories"
mkdir -p /srv/umami /srv/backups /var/log/umami
chmod 700 /srv/backups

echo "==> Nightly database dump (local, 14 days)"
if [[ ! -x /srv/umami/backup.sh ]]; then
    cat >/srv/umami/backup.sh <<'BACKUP'
#!/usr/bin/env bash
set -euo pipefail
cd /srv/umami

STAMP="$(date +%F)"
OUT="/srv/backups/umami-${STAMP}.sql.gz"

docker compose exec -T db pg_dump -U umami --clean --if-exists umami </dev/null | gzip >"${OUT}.tmp"
mv "${OUT}.tmp" "${OUT}"
find /srv/backups -name 'umami-*.sql.gz' -mtime +14 -delete

# Off-site coverage comes from the provider's server backups (for example
# Hetzner Cloud Backups). This dump exists for fast, granular restores: a
# single database in seconds instead of a whole-server image.
BACKUP
    chmod 700 /srv/umami/backup.sh
fi

cat >/etc/cron.d/umami-backup <<'CRON'
15 3 * * * root /srv/umami/backup.sh >> /var/log/umami/backup.log 2>&1
CRON
chmod 644 /etc/cron.d/umami-backup

echo
echo "Done."
echo "Next: create the DNS A record, then copy compose.yml, Caddyfile and .env into /srv/umami."
echo "Verify key-only SSH works in a second terminal before closing this one."
