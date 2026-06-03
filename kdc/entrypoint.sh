#!/bin/bash
set -euo pipefail

REALM="${REALM:-EXAMPLE.LOCAL}"
MASTER_PASSWORD="${MASTER_PASSWORD:-masterpass}"
SAMBA_FQDN="${SAMBA_FQDN:-samba.example.local}"
KRB_USER="${KRB_USER:-alice}"

KEYTAB_DIR="/keytabs"
mkdir -p "${KEYTAB_DIR}"

if [ ! -f /var/lib/krb5kdc/principal ]; then
    echo "[kdc] First boot — creating realm ${REALM}"
    kdb5_util create -s -P "${MASTER_PASSWORD}" -r "${REALM}"

    echo "[kdc] Creating admin principal"
    kadmin.local -q "addprinc -pw adminpass admin/admin@${REALM}"

    echo "[kdc] Creating service principal cifs/${SAMBA_FQDN}@${REALM}"
    kadmin.local -q "addprinc -randkey cifs/${SAMBA_FQDN}@${REALM}"
    rm -f "${KEYTAB_DIR}/cifs.keytab"
    kadmin.local -q "ktadd -k ${KEYTAB_DIR}/cifs.keytab cifs/${SAMBA_FQDN}@${REALM}"

    echo "[kdc] Creating user principal ${KRB_USER}@${REALM}"
    kadmin.local -q "addprinc -randkey ${KRB_USER}@${REALM}"
    rm -f "${KEYTAB_DIR}/${KRB_USER}.keytab"
    kadmin.local -q "ktadd -k ${KEYTAB_DIR}/${KRB_USER}.keytab ${KRB_USER}@${REALM}"

    chmod 644 "${KEYTAB_DIR}"/*.keytab
    touch "${KEYTAB_DIR}/.ready"
    echo "[kdc] Bootstrap complete. Keytabs available in ${KEYTAB_DIR}"
else
    echo "[kdc] Existing database found — skipping bootstrap"
    if [ ! -f /var/lib/krb5kdc/.k5."${REALM}" ]; then
        echo "[kdc] Stash file missing — recreating from master password"
        kdb5_util stash -P "${MASTER_PASSWORD}"
    fi
    # ensure ready flag is present so other containers don't hang
    touch "${KEYTAB_DIR}/.ready"
fi

echo "[kdc] Starting krb5kdc"
exec /usr/sbin/krb5kdc -n
