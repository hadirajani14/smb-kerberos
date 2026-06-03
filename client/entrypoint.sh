#!/bin/bash
set -e

REALM="${REALM:-EXAMPLE.LOCAL}"
KRB_USER="${KRB_USER:-alice}"
SAMBA_FQDN="${SAMBA_FQDN:-samba.example.local}"

echo "[client] Waiting for KDC keytab..."
for _ in $(seq 1 60); do
    if [ -f /keytabs/.ready ] && [ -f "/keytabs/${KRB_USER}.keytab" ]; then
        break
    fi
    sleep 2
done

cat <<EOF

====================================================================
 Kerberized SMB client container is ready.

 Realm   : ${REALM}
 User    : ${KRB_USER}@${REALM}
 Keytab  : /keytabs/${KRB_USER}.keytab
 Server  : //${SAMBA_FQDN}

 Try these commands (exec into this container):

   # 1) Without a ticket, listing shares should FAIL
   smbclient -k -L //${SAMBA_FQDN} -N

   # 2) Get a Kerberos ticket from the keytab
   kinit -kt /keytabs/${KRB_USER}.keytab ${KRB_USER}@${REALM}
   klist

   # 3) Now list shares (kerberos auth)
   smbclient -k -L //${SAMBA_FQDN}

   # 4) Browse and write to the share
   smbclient -k //${SAMBA_FQDN}/secure -c 'ls; put /etc/hostname uploaded.txt; ls'

   # 5) Destroy ticket
   kdestroy
====================================================================

EOF

exec "$@"
