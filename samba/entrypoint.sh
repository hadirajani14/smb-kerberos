#!/bin/bash
set -euo pipefail

REALM="${REALM:-EXAMPLE.LOCAL}"
KRB_USER="${KRB_USER:-alice}"
KEYTAB_SRC="/keytabs/cifs.keytab"

echo "[samba] Waiting for KDC keytab at ${KEYTAB_SRC}"
for _ in $(seq 1 60); do
    if [ -f /keytabs/.ready ] && [ -f "${KEYTAB_SRC}" ]; then
        break
    fi
    sleep 2
done

if [ ! -f "${KEYTAB_SRC}" ]; then
    echo "[samba] ERROR: keytab never appeared — aborting"
    exit 1
fi

install -m 600 "${KEYTAB_SRC}" /etc/krb5.keytab
echo "[samba] Installed service keytab:"
klist -kt /etc/krb5.keytab || true

if ! id "${KRB_USER}" >/dev/null 2>&1; then
    echo "[samba] Creating local unix user ${KRB_USER}"
    useradd -m -s /bin/bash "${KRB_USER}"
fi

mkdir -p /srv/samba/secure
chown "${KRB_USER}:${KRB_USER}" /srv/samba/secure
chmod 770 /srv/samba/secure

if [ ! -f /srv/samba/secure/welcome.txt ]; then
    echo "Hello from kerberized SMB, $(date)" > /srv/samba/secure/welcome.txt
    chown "${KRB_USER}:${KRB_USER}" /srv/samba/secure/welcome.txt
fi

mkdir -p /var/log/samba /var/run/samba

echo "[samba] Starting smbd in foreground"
exec smbd --foreground --no-process-group --debug-stdout
