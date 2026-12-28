# Deploy em Produção (Docker Hub + Proxy Reverso Externo + RTMPS DNS-01)

Arquitetura recomendada com proxy reverso (ex.: Nginx Proxy Manager) em outro host da LAN e ingestão RTMPS com certificado wildcard via DNS-01:
- **Imagem do site no Docker Hub**: `albiesek/spartan-live:latest`
- **Site (nuvem laranja Cloudflare)**: `live.exemplo.com` → Proxy Reverso (`IP-DO-PROXY:443`) → `http://IP-DO-DOCKER:8097`
- **Ingestão RTMPS (`:1936`, nuvem cinza DNS-only)**: subdomínio aleatório (ex.: `ing-<aleatorio>.exemplo.com`) → Roteador `1936` → `IP-DO-DOCKER:1936`
- **Certificado RTMPS no servidor Docker**: wildcard `*.exemplo.com` emitido direto no host Docker via `certbot/dns-cloudflare` (**DNS-01**, sem precisar da porta 80/443 e sem vazar o subdomínio aleatório no `crt.sh`)

---

## 1. Publicar a imagem no Docker Hub (PC de desenvolvimento)

Valide os testes antes de empacotar:

```powershell
cd site
node --test
cd ..
```

Construa e envie a imagem (`amd64`; use `buildx` se o servidor for ARM64):

```powershell
docker build -t albiesek/spartan-live:latest ./site
docker push albiesek/spartan-live:latest
```

---

## 2. Configurar Cloudflare + Proxy Reverso (NPM) + Roteador

1. **Cloudflare DNS**:
   - `live.exemplo.com` → seu IP público (**Proxied / nuvem laranja**).
   - `ing-<aleatorio>.exemplo.com` → seu IP público (**DNS-only / nuvem cinza**).
2. **NPM (Nginx Proxy Manager)**:
   - Crie o Proxy Host `live.exemplo.com` → `http://IP-DO-DOCKER:8097` usando seu certificado wildcard `*.exemplo.com`, com *Force SSL* e na aba **Advanced**:
     ```nginx
     proxy_buffering off;
     proxy_read_timeout 3600s;
     ```
3. **Roteador / Firewall**:
   - Porta `443` continua apontando para o NPM.
   - Encaminhe **TCP `1936`** → `IP-DO-DOCKER:1936` (RTMPS).
   - **Não** encaminhe `8097` nem `1935` para a internet (ficam só na LAN).

---

## 3. Preparar o servidor Docker

```sh
git clone https://github.com/adrianolerner/spartan-live.git
cd spartan-live
chmod +x *.sh scripts/*.sh
./preparar.sh
mkdir -p download
```

Edite o `.env` no servidor e preencha:

```env
SITE_IMAGE=albiesek/spartan-live:latest
SITE_URL=https://live.exemplo.com
RTMPS_HOST=ing-<aleatorio>.exemplo.com
RTMPS_PORT=1936
# Confia no IP do proxy reverso na LAN e nos ranges IPv4 da Cloudflare (se nuvem laranja):
TRUSTED_PROXIES=IP-DO-PROXY,173.245.48.0/20,103.21.244.0/22,103.22.200.0/22,103.31.4.0/22,141.101.64.0/18,108.162.192.0/18,190.93.240.0/20,188.114.96.0/20,197.234.240.0/22,198.41.128.0/17,162.158.0.0/15,104.16.0.0/13,104.24.0.0/14,172.64.0.0/13,131.0.72.0/22
```

---

## 4. Emitir o certificado wildcard no servidor Docker (DNS-01)

> **Por que wildcard (`*.exemplo.com`) e não o nome do subdomínio?**
> Todo certificado Let's Encrypt vai para logs públicos (Certificate Transparency / `crt.sh`). Emitir `*.exemplo.com` garante que o subdomínio aleatório nunca apareça em varreduras públicas.

1. Crie o arquivo de credencial da Cloudflare (API Token restrito apenas a **Zone → DNS → Edit** na zona):
   ```sh
   mkdir -p certs && chmod 700 certs
   printf 'dns_cloudflare_api_token = SEU_TOKEN_CLOUDFLARE\n' > certs/cloudflare.ini
   chmod 600 certs/cloudflare.ini
   ```
2. Emita o certificado wildcard:
   ```sh
   CERT_DOMAIN="*.exemplo.com" CERT_EMAIL="seu@email.com" ./scripts/certbot-dns01.sh issue
   ```
3. Em `motor/mediamtx.yml`, ative o RTMPS apontando para o wildcard:
   ```yaml
   rtmpEncryption: optional
   rtmpsAddress: :1936
   rtmpServerKey: /certs/letsencrypt/live/rtmps-wildcard/privkey.pem
   rtmpServerCert: /certs/letsencrypt/live/rtmps-wildcard/fullchain.pem
   ```
4. Agende a renovação automática no `cron` (ex.: `crontab -e`, todo dia às 04:00 — só reinicia o motor se o cert realmente renovar):
   ```cron
   0 4 * * * /caminho/spartan-live/scripts/certbot-dns01.sh renew >> /var/log/spartan-certbot.log 2>&1
   ```

---

## 5. Subir e validar em produção

```sh
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml pull
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml up -d
```

Ver a senha inicial do admin `spartan` (apenas na primeira subida):

```sh
docker compose exec -T spartan-live-site node /app/admin-cli.mjs list
```

Validar saúde e RTMPS:

```sh
curl -s http://127.0.0.1:8097/health
openssl s_client -connect ing-<aleatorio>.exemplo.com:1936 -servername ing-<aleatorio>.exemplo.com </dev/null
```
