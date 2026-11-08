#!/usr/bin/env bash
# Installs Plate's food service beside Personal Health: the `food` binary, a SQLCipher database
# under the `health` system user keyed from a TPM-sealed credential, the tailnet route on :8445,
# and crabcake's Health-refresh timer. Run as root after `cargo build --release`:
#
#   sudo ./deploy/install.sh
#
# Safe to run again: the key is created once, and nothing of Personal Health is touched.
set -euo pipefail

READER=crabcake
READER_HOME=/home/$READER
SSD=/mnt/ssd
DATA=$SSD/personal-health/food
CRED=/etc/credstore.encrypted/personal-food-key.cred
UNIT=/etc/systemd/system/personal-food.service
USER_UNITS=$READER_HOME/.config/systemd/user

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
cd "$(dirname "$0")/.."
[ -x target/release/food ] || { echo "run cargo build --release first" >&2; exit 1; }
mountpoint -q "$SSD" || { echo "$SSD isn't mounted" >&2; exit 1; }
systemd-creds has-tpm2 >/dev/null || { echo "no usable TPM2" >&2; exit 1; }
reader_uid=$(id -u "$READER")
as_reader() { runuser -u "$READER" -- env XDG_RUNTIME_DIR=/run/user/$reader_uid "$@"; }

id health >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin health

# Root owns the binary, because $READER could otherwise replace it.
install -o root -g root -m 755 target/release/food /usr/local/bin/food
[ -d "$SSD/personal-health" ] || install -d -o root -g root -m 755 "$SSD/personal-health"
install -d -o health -g health -m 700 "$DATA"
install -d -o root -g root -m 700 /etc/credstore.encrypted

if [ ! -f "$CRED" ]; then
    [ ! -e "$DATA/food.db" ] || { echo "FAIL: $DATA/food.db exists but its key doesn't; move it away first" >&2; exit 1; }
    key=$(mktemp)
    trap 'shred -u "$key" 2>/dev/null || true' EXIT
    head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$key"
    # Both the host key and the TPM are needed to open it: a copied disk alone can't.
    systemd-creds encrypt --with-key=host+tpm2 --name=food-key "$key" "$CRED"
    shred -u "$key"
    trap - EXIT
    echo "created the database key $CRED"
fi

sed "s/@READER_UID@/$reader_uid/" deploy/personal-food.service > "$UNIT"
chmod 644 "$UNIT"
systemctl daemon-reload
systemctl enable personal-food.service
systemctl restart personal-food.service
for _ in $(seq 1 30); do [ -S /run/personal-food/food.sock ] && break; sleep 1; done

# Check it from $READER's side.
version=$(as_reader /usr/local/bin/food query "SELECT value FROM meta WHERE key = 'version'" | tr -dc '0-9')
echo "the service answers $READER at version ${version:-0}"
curl -sf http://127.0.0.1:18792/v1/ping | grep -q '"ok":true' || { echo "FAIL: no answer on 127.0.0.1:18792" >&2; exit 1; }
if head -c 16 "$DATA/food.db" | grep -q "SQLite format 3"; then echo "FAIL: database is not encrypted" >&2; exit 1; fi
if as_reader ls "$DATA" >/dev/null 2>&1; then echo "FAIL: $READER can read $DATA" >&2; exit 1; fi

# The tailnet route. Leaves every other serve entry alone.
if ! tailscale serve status 2>/dev/null | grep -q ':8445'; then
    tailscale serve --bg --https=8445 http://127.0.0.1:18792
fi

# Health context: crabcake reads Health and pushes it every 30 minutes.
install -d -o "$READER" -g "$READER" "$USER_UNITS"
install -o "$READER" -g "$READER" -m 644 deploy/personal-food-health.service deploy/personal-food-health.timer "$USER_UNITS/"
as_reader systemctl --user daemon-reload
as_reader systemctl --user enable --now personal-food-health.timer
echo "installed: https://crabcake.taildb44.ts.net:8445 -> 127.0.0.1:18792, database $DATA/food.db (encrypted)"
