# Kerberized Samba — Docker Compose Lab

A self-contained, three-container lab that demonstrates **SMB authentication
backed by MIT Kerberos**. There is no domain join, no Active Directory — just a
standalone Samba file server that refuses connections unless the client
presents a valid Kerberos ticket.

```
┌──────────────┐    Kerberos     ┌────────────────┐
│   client     │ ──────TGT────►  │      kdc       │
│ (smbclient)  │ ◄──ST(cifs/..)  │ (MIT krb5kdc)  │
└──────┬───────┘                 └────────────────┘
       │ SMB3 + GSSAPI (Kerberos)
       ▼
┌──────────────┐
│    samba     │  share: //samba.example.local/secure
│   (smbd)     │
└──────────────┘
```

## What you get

| Container | Hostname               | Role                                          |
|-----------|------------------------|-----------------------------------------------|
| `kdc`     | `kdc.example.local`    | MIT Kerberos KDC, bootstraps realm + keytabs  |
| `samba`   | `samba.example.local`  | Samba file server with `cifs/` service keytab |
| `client`  | `client.example.local` | `kinit` + `smbclient` test harness            |

| Realm           | `EXAMPLE.LOCAL` |
|-----------------|-----------------|
| Demo user       | `alice@EXAMPLE.LOCAL` |
| Share           | `//samba.example.local/secure` |
| SPN             | `cifs/samba.example.local@EXAMPLE.LOCAL` |
| User keytab     | `/keytabs/alice.keytab` (inside containers) |
| Service keytab  | `/keytabs/cifs.keytab` (auto-installed in `samba` as `/etc/krb5.keytab`) |

### Ports published on host

| Service | Host address | Container port |
|---------|--------------|----------------|
| KDC     | `0.0.0.0:88` (TCP + UDP) | `88` |
| SMB     | `0.0.0.0:445` | `445` |

These are bound to all interfaces so that other Docker networks or local
Kubernetes pods (via `host.docker.internal` or the node IP) can reach them.
Tighten to `127.0.0.1:` in `docker-compose.yml` if you only need host-local
access.

## Prerequisites

- Docker + Docker Compose v2 (tested with Docker 29.x via OrbStack on macOS)

That's it. Everything else lives inside the containers.

## Quick start

```bash
cd smb-kerberos
docker compose build
docker compose up -d

# tail logs until you see "[kdc] Bootstrap complete." and smbd "waiting for connections"
docker compose logs -f
```

On first boot the KDC:

1. Creates the `EXAMPLE.LOCAL` realm
2. Adds principals `cifs/samba.example.local@EXAMPLE.LOCAL` and `alice@EXAMPLE.LOCAL`
3. Writes `cifs.keytab` and `alice.keytab` into the shared `keytabs` volume

The `samba` container then picks up `cifs.keytab` and installs it as
`/etc/krb5.keytab`. The `client` container just waits and prints a usage hint.

## Play with it — sample commands

Open a shell in the client container:

```bash
docker exec -it client bash
```

### 1. Confirm access is denied without a ticket

```bash
kdestroy 2>/dev/null
smbclient -k -L //samba.example.local
# → session setup failed: NT_STATUS_INVALID_PARAMETER  ✓ expected
```

### 2. Get a Kerberos ticket from the keytab

```bash
kinit -kt /keytabs/alice.keytab alice@EXAMPLE.LOCAL
klist
# Default principal: alice@EXAMPLE.LOCAL
# krbtgt/EXAMPLE.LOCAL@EXAMPLE.LOCAL  (valid for 10h, renewable 7d)
```

### 3. List shares using Kerberos

```bash
smbclient -k -L //samba.example.local
#   Sharename       Type      Comment
#   secure          Disk      Kerberos-protected share
#   IPC$            IPC       IPC Service
```

### 4. Interactive browse

```bash
smbclient -k //samba.example.local/secure
# smb: \> ls
# smb: \> get welcome.txt
# smb: \> put /etc/hostname uploaded.txt
# smb: \> mkdir demo
# smb: \> cd demo
# smb: \> exit
```

### 5. One-shot commands (great for scripts)

```bash
# Upload
smbclient -k //samba.example.local/secure \
    -c 'put /etc/os-release os-release.txt'

# Download
smbclient -k //samba.example.local/secure \
    -c 'get welcome.txt /tmp/welcome.txt' && cat /tmp/welcome.txt

# Recursive listing
smbclient -k //samba.example.local/secure -c 'recurse ON; ls'
```

### 6. Mount the share (requires `cifs-utils`, already installed in `client`)

```bash
mkdir -p /mnt/secure
mount -t cifs //samba.example.local/secure /mnt/secure \
    -o sec=krb5,cruid=$(id -u),vers=3.0
ls -la /mnt/secure
umount /mnt/secure
```

> Note: `mount` inside an unprivileged container may require
> `--cap-add SYS_ADMIN` on the `client` service. `smbclient` does **not**
> require any extra capability.

### 7. Inspect the service keytab on the server

```bash
docker exec samba klist -kt /etc/krb5.keytab
# KVNO Principal
# ---- -----------------------------------------
#    2 cifs/samba.example.local@EXAMPLE.LOCAL
```

### 8. Destroy the ticket and watch access disappear

```bash
kdestroy
smbclient -k -L //samba.example.local   # fails again
```

## Connecting from the host (macOS / Linux)

The KDC is published on `0.0.0.0:88` and SMB on `0.0.0.0:445`. To use them
from the host (e.g. from a Go program, Finder, native `smbclient`), you need
three things:

### 1. Map the hostnames to loopback in `/etc/hosts`

```bash
echo "127.0.0.1  kdc.example.local samba.example.local" | sudo tee -a /etc/hosts
```

### 2. Drop the Kerberos config + user keytab onto the host

```bash
mkdir -p ~/.smb-kerberos
cp client/krb5.conf                ~/.smb-kerberos/krb5.conf
docker cp client:/keytabs/alice.keytab  ~/.smb-kerberos/alice.keytab
chmod 600 ~/.smb-kerberos/alice.keytab
```

### 3. Install the Kerberos + SMB clients (macOS via brew)

```bash
brew install krb5 samba
echo 'export PATH="/opt/homebrew/opt/krb5/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

### 4. Use it

```bash
export KRB5_CONFIG=~/.smb-kerberos/krb5.conf
kinit -kt ~/.smb-kerberos/alice.keytab alice@EXAMPLE.LOCAL
klist
smbclient -k -L //samba.example.local
smbclient -k //samba.example.local/secure -c 'ls'
```

### Using it from Go

For pure-Go code (`gokrb5` + `go-smb2`), point the libraries at the same
files:

```go
cfg, _ := config.Load(os.ExpandEnv("$HOME/.smb-kerberos/krb5.conf"))
kt,  _ := keytab.Load(os.ExpandEnv("$HOME/.smb-kerberos/alice.keytab"))
cl := client.NewWithKeytab("alice", "EXAMPLE.LOCAL", kt, cfg,
        client.DisablePAFXFAST(true))
_ = cl.Login()

conn, _ := net.Dial("tcp", "samba.example.local:445")
d := &smb2.Dialer{ Initiator: spnego.NewKRB5Initiator(cl, "cifs/samba.example.local") }
s, _ := d.Dial(conn); defer s.Logoff()
fs, _ := s.Mount(`\\samba.example.local\secure`); defer fs.Umount()
```

> **Always connect using the hostname `samba.example.local`, not the IP.**
> The service principal in the KDC is `cifs/samba.example.local` — if the
> client connects via raw IP, the SPN won't match and you'll get
> `Could not find a suitable mechtype`. See troubleshooting below.

## Connecting from a Kubernetes cluster

If your workload runs as a Pod (or Job) in a local Kubernetes cluster on the
same machine, the lab is reachable via the host. Three things are needed:

### 1. CoreDNS rewrite so `*.example.local` resolves to the host

Create a `coredns-custom` ConfigMap with a single `.override` file. This works
with the k3s flavour of CoreDNS that ships with OrbStack and Rancher Desktop:

```bash
kubectl -n kube-system create configmap coredns-custom \
  --from-literal=smb.override='rewrite stop {
  name regex (kdc|samba)\.example\.local host.docker.internal
  answer auto
}'

kubectl -n kube-system rollout restart deployment/coredns
```

`answer auto` preserves the queried name in the answer, so SPN matching stays
correct even though the underlying IP comes from `host.docker.internal`.

For other Kubernetes distros, edit the `coredns` ConfigMap directly and add
the `rewrite` block inside the `.:53 { ... }` Server block.

Verify:

```bash
kubectl run -it --rm dnstest --image=busybox --restart=Never \
  -- nslookup kdc.example.local
```

### 2. Mount `krb5.conf` + the user keytab into the Pod

```bash
kubectl create configmap krb5-config \
  --from-file=krb5.conf=$HOME/.smb-kerberos/krb5.conf

kubectl create secret generic alice-keytab \
  --from-file=alice.keytab=$HOME/.smb-kerberos/alice.keytab
```

```yaml
spec:
  template:
    spec:
      containers:
      - name: app
        image: your-app-image
        env:
        - name: KRB5_CONFIG
          value: /etc/krb5.conf
        volumeMounts:
        - { name: krb5,   mountPath: /etc/krb5.conf, subPath: krb5.conf }
        - { name: keytab, mountPath: /etc/keytabs,   readOnly: true }
      volumes:
      - { name: krb5,   configMap: { name: krb5-config } }
      - { name: keytab, secret:    { secretName: alice-keytab } }
      restartPolicy: Never
```

### 3. Smoke test from a throwaway Pod

```bash
kubectl run -it --rm krbtest --restart=Never --image=ubuntu:22.04 \
  --overrides='{"spec":{"containers":[{"name":"krbtest","image":"ubuntu:22.04","stdin":true,"tty":true,"env":[{"name":"KRB5_CONFIG","value":"/etc/krb5.conf"}],"volumeMounts":[{"name":"krb5","mountPath":"/etc/krb5.conf","subPath":"krb5.conf"},{"name":"kt","mountPath":"/etc/keytabs"}]}],"volumes":[{"name":"krb5","configMap":{"name":"krb5-config"}},{"name":"kt","secret":{"secretName":"alice-keytab"}}]}}' \
  -- bash

# inside:
apt-get update && apt-get install -y krb5-user smbclient
kinit -kt /etc/keytabs/alice.keytab alice@EXAMPLE.LOCAL
klist
smbclient -k -L //samba.example.local
```

## Customisation

Everything tunable lives in `docker-compose.yml` as environment variables:

```yaml
environment:
  REALM: EXAMPLE.LOCAL
  KRB_USER: alice
  SAMBA_FQDN: samba.example.local
  MASTER_PASSWORD: masterpass    # kdc only
```

After changing any of these:

```bash
docker compose down -v     # drops volumes so KDC re-bootstraps
docker compose up -d --build
```

To add another user, edit `kdc/entrypoint.sh` and add another
`addprinc -randkey` + `ktadd` block before `touch .ready`, then rebuild with
fresh volumes.

To add another share, edit `samba/smb.conf` and append another `[sharename]`
section, then `docker compose restart samba`.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `kinit: Cannot find KDC for realm "EXAMPLE.LOCAL"` | `krb5.conf` not loaded or `[realms]` block missing | Check `KRB5_CONFIG`; `cat $KRB5_CONFIG` from inside the pod/container |
| `kinit: Cannot contact any KDC` | Port 88 not reachable from caller | From host: `nc -zv 127.0.0.1 88`. From pod: `nc -zv kdc.example.local 88`. Check compose port binding is `0.0.0.0:88` not `127.0.0.1:88` |
| `session setup failed: NT_STATUS_INVALID_PARAMETER` + `Could not find a suitable mechtype` | No TGT in ccache when smbclient ran, **or** caller connected via raw IP not hostname | (a) `kinit` before smbclient and verify with `klist`. (b) If connector hands an IP to smbclient, either fix the caller to pass hostname or set `rdns = true` in `krb5.conf` plus add a CoreDNS PTR record |
| `gss_acquire_cred ... No key table entry` (in `samba` logs) | Service keytab missing | `docker exec samba klist -kt /etc/krb5.keytab` — should list `cifs/...` |
| `gensec_gse_client_prepare_ccache: No password for user principal[…]` | smbclient was run without an existing TGT and `-N` (no password) | Run `kinit` first; do not combine `-N` with `--use-kerberos=required` |
| Clock skew error | Container clocks drift > 5 min | Restart Docker / OrbStack; Kerberos requires tight clock sync |
| `kadmind: Can not fetch master key` after KDC recreate | Stash file lived outside the persistent volume (legacy bug) | Already fixed — `kdc.conf` now uses `key_stash_file = /var/lib/krb5kdc/.k5.EXAMPLE.LOCAL` and the entrypoint re-runs `kdb5_util stash` if missing |
| Want to start over | Stale realm DB | `docker compose down -v && docker compose up -d --build` |

Watch what's happening live:

```bash
docker compose logs -f samba kdc
```

## Security note for non-demo use

`MASTER_PASSWORD` and the `admin/admin` principal password are hard-coded for
convenience in this lab. If you adapt the template for anything beyond local
experimentation:

- Override `MASTER_PASSWORD` via `.env` or a real secrets manager.
- Rotate the `admin/admin` principal password (`kadmin.local -q "cpw admin/admin"`).
- Restrict the published ports — change `88:88` / `445:445` to
  `127.0.0.1:88:88` / `127.0.0.1:445:445` if you don't need pod/external
  access, or remove them entirely for in-cluster-only use.
- Tighten `kadm5.acl` from `*/admin@REALM *` to specific principals.

## Layout

```
smb-kerberos/
├── docker-compose.yml
├── README.md
├── kdc/
│   ├── Dockerfile
│   ├── krb5.conf       # client-side krb5 config baked into the image
│   ├── kdc.conf        # KDC server config
│   ├── kadm5.acl       # admin ACL
│   └── entrypoint.sh   # bootstraps realm + keytabs on first boot
├── samba/
│   ├── Dockerfile
│   ├── krb5.conf
│   ├── smb.conf        # security=user + dedicated keytab
│   └── entrypoint.sh   # installs keytab, creates unix user, runs smbd
└── client/
    ├── Dockerfile
    ├── krb5.conf
    └── entrypoint.sh   # prints usage hint and waits
```
