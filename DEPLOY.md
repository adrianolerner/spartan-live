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
   - Crie o Proxy Host `live.exemplo.com` → `http://IP-DO-DOCKER:8097` usando seu certificado wildcard `*.exemplo.com`, com *Force SSL*, **Cache Assets desligado** e na aba **Advanced**:
     ```nginx
     proxy_buffering off;
     proxy_request_buffering off;
     proxy_read_timeout 3600s;
     proxy_send_timeout 3600s;
     client_max_body_size 2m;
     ```
3. **Roteador / Firewall (ex.: MikroTik)**:
   - Porta `443` continua apontando para o NPM.
   - Encaminhe **TCP `1936`** → `IP-DO-DOCKER:1936` (RTMPS).
   - **Não** encaminhe `8097` nem `1935` para a internet (ficam só na LAN).
   - **Para transmitir de dentro da LAN com `rtmpEncryption: strict`**: crie uma entrada de **Split DNS** (DNS estático no roteador) apontando `ing-<aleatorio>.exemplo.com` → `IP-DO-DOCKER` (ou configure Hairpin NAT na porta `1936`).

---

## 3. Preparar o servidor Docker

Garanta que seu usuário tem permissão para rodar Docker sem `sudo` (necessário também para o cron):

```sh
sudo usermod -aG docker "$USER"
```

Saia e entre de novo na sessão SSH para o grupo `docker` valer. Depois:

```sh
git clone https://github.com/adrianolerner/spartan-live.git
cd spartan-live
chmod +x *.sh scripts/*.sh
./preparar.sh
mkdir -p download certs
chmod 700 certs
```

Edite o `.env` no servidor e acrescente:

```env
SITE_IMAGE=albiesek/spartan-live:latest
SITE_URL=https://live.exemplo.com
RTMPS_HOST=ing-<aleatorio>.exemplo.com
RTMPS_PORT=1936
# Confia no IP do proxy reverso na LAN e nos ranges IPv4 da Cloudflare (se nuvem laranja):
TRUSTED_PROXIES=IP-DO-PROXY,173.245.48.0/20,103.21.244.0/22,103.22.200.0/22,103.31.4.0/22,141.101.64.0/18,108.162.192.0/18,190.93.240.0/20,188.114.96.0/20,197.234.240.0/22,198.41.128.0/17,162.158.0.0/15,104.16.0.0/13,104.24.0.0/14,172.64.0.0/13,131.0.72.0/22
```

Confira as permissões:

```sh
chmod 600 .env motor/mediamtx.yml
```

---

## 4. Emitir o certificado wildcard no servidor Docker (DNS-01)

> **Por que wildcard (`*.exemplo.com`) e não o nome do subdomínio?**
> Todo certificado Let's Encrypt vai para logs públicos (Certificate Transparency / `crt.sh`). Emitir `*.exemplo.com` garante que o subdomínio aleatório nunca apareça em varreduras públicas.

1. Crie o arquivo de credencial da Cloudflare (API Token restrito apenas a **Zone → DNS → Edit** na zona):
   ```sh
   printf 'dns_cloudflare_api_token = SEU_TOKEN_CLOUDFLARE\n' > certs/cloudflare.ini
   chmod 600 certs/cloudflare.ini
   ```
2. Emita o certificado wildcard:
   ```sh
   CERT_DOMAIN="*.exemplo.com" CERT_EMAIL="seu@email.com" ./scripts/certbot-dns01.sh issue
   ```
3. Em `motor/mediamtx.yml`, ative o RTMPS apontando para o wildcard:
   - Use **`rtmpEncryption: strict`** para exigir TLS em 100% das conexões (só escuta na `:1936`; na LAN, use Split DNS/Hairpin no roteador para o host RTMPS).
   - Use **`rtmpEncryption: optional`** apenas se precisar manter RTMP puro na `:1935` para a LAN (nunca exponha `:1935` na internet).
   ```yaml
   rtmpEncryption: strict
   rtmpsAddress: :1936
   rtmpServerKey: /certs/letsencrypt/live/rtmps-wildcard/privkey.pem
   rtmpServerCert: /certs/letsencrypt/live/rtmps-wildcard/fullchain.pem
   ```
   *(Opcional para servidores com pouca RAM/CPU, ex.: 3–4 GB e 2 núcleos: ajuste `hlsPartDuration: 200ms`, `hlsSegmentCount: 45` em `motor/mediamtx.yml` e defina `MTX_GOMEMLIMIT=1400MiB` no `.env`.)*
4. Agende a renovação automática no `crontab -e` (todo dia às 04:00 — só reinicia o motor se o cert realmente renovar, salvando o log dentro de `certs/`):
   ```cron
   0 4 * * * /caminho/spartan-live/scripts/certbot-dns01.sh renew >> /caminho/spartan-live/certs/certbot.log 2>&1
   ```

---

## 5. Subir, validar e atualizar em produção

Subir usando a imagem pronta do Docker Hub + overlay RTMPS:

```sh
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml pull
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml up -d
```

Ver a senha inicial do admin `spartan` (apenas na primeira subida):

```sh
docker compose exec -T spartan-live-site node /app/admin-cli.mjs list
```

Checklist de validação:

```sh
# 1. Saúde local (esperado: {"ok":true,"motor":true})
curl -sS http://127.0.0.1:8097/health

# 2. Saúde externa HTTPS via Cloudflare + NPM (esperado: {"ok":true,"motor":true})
curl -sS https://live.exemplo.com/health

# 3. Webhook interno bloqueado de fora (esperado: HTTP 403)
curl -sS -o /dev/null -w "%{http_code}\n" -X POST https://live.exemplo.com/api/mtx-auth

# 4. Certificado TLS 1.3 no MediaMTX local (esperado: CN=*.exemplo.com, Verification: OK)
openssl s_client -connect 127.0.0.1:1936 -servername ing-<aleatorio>.exemplo.com -brief </dev/null

# 5. De uma rede externa (ex.: 4G), validar o port-forward da 1936:
openssl s_client -connect ing-<aleatorio>.exemplo.com:1936 -servername ing-<aleatorio>.exemplo.com -brief </dev/null
```

Para atualizar o site no futuro (após novo `docker push albiesek/spartan-live:latest`):

```sh
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml pull spartan-live-site
docker compose -f docker-compose.yml -f docker-compose.rtmps.yml up -d spartan-live-site
```

---

## 6. Disponibilizar o `SpartanLive.exe` para download

Depois de gerar `publisher\dist\SpartanLive.exe` no Windows (veja [Programa Windows](docs/tecnico.md#programa-windows)), copie o executável para `download/SpartanLive.exe` no servidor. Não é necessário reiniciar nenhum container — o site passa a entregá-lo automaticamente para usuários autenticados em `/download/SpartanLive.exe`.
