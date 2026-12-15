#!/usr/bin/env bash
# Run manually as root from a reviewed checkout/archive. Does not deploy the app.
set -euo pipefail
umask 077
[[ "$EUID" == 0 ]] || { echo 'Run with sudo' >&2; exit 1; }
[[ $# == 1 && -r "$1" ]] || { echo 'Usage: bootstrap.sh <deploy-key.pub>' >&2; exit 1; }
key="$(cat "$1")"
[[ "$key" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ .*)?$ ]] || { echo 'Expected one Ed25519 public key' >&2; exit 1; }
[[ "$key" != *$'\n'* ]] || exit 1
source_dir="$(cd "$(dirname "$0")" && pwd)"
test -r /var/www/safety/backend/.env
docker network inspect traefik-public >/dev/null
docker network inspect dhost-database >/dev/null
docker inspect safety-api safety-frontend >/dev/null
command -v flock >/dev/null
command -v visudo >/dev/null
command -v curl >/dev/null
command -v python3 >/dev/null

id safety-deploy >/dev/null 2>&1 || useradd --create-home --shell /bin/sh safety-deploy
usermod --password '*' safety-deploy
install -d -o root -g root -m 755 /opt/safety-deploy
install -d -o root -g root -m 700 /var/lib/safety-deploy
install -o root -g root -m 644 "$source_dir/compose.actions.yml" /opt/safety-deploy/compose.yml
install -o root -g root -m 755 "$source_dir/deploy.sh" /usr/local/sbin/safety-deploy

temp="$(mktemp)"
trap 'rm -f "$temp"' EXIT
printf '%s\n' 'safety-deploy ALL=(root) NOPASSWD: /usr/local/sbin/safety-deploy' > "$temp"
visudo -cf "$temp"
install -o root -g root -m 440 "$temp" /etc/sudoers.d/safety-deploy
home_dir="$(getent passwd safety-deploy | cut -d: -f6)"
# Root owns the SSH policy so the deployment key cannot replace its own restriction.
chown root:root "$home_dir"
chmod 755 "$home_dir"
install -d -o root -g root -m 755 "$home_dir/.ssh"
printf 'restrict,command="sudo -n /usr/local/sbin/safety-deploy \"$SSH_ORIGINAL_COMMAND\"" %s\n' "$key" > "$home_dir/.ssh/authorized_keys"
chown root:root "$home_dir/.ssh/authorized_keys"
chmod 644 "$home_dir/.ssh/authorized_keys"
echo 'Installed. Verify the following host key via the existing trusted server session:'
cat /etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
