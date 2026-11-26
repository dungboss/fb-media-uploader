# Hướng Dẫn Deploy Lên VPS (Docker + Komodo)

App gồm **3 container** trong một file [`compose.yaml`](../compose.yaml):

| Service | Việc | Ghi chú |
|---|---|---|
| `web` | Next.js dashboard + API | Chỉ enqueue job. Publish `127.0.0.1:3000` |
| `worker` | Upload ảnh lên Meta | **Đúng 1 replica.** Cùng image với `web`, khác lệnh |
| `redis` | Token mã hoá + hàng đợi | `redis:7-alpine`, `noeviction`, `appendonly`. **Không publish port** |

Hai volume: `redis-data` (token + queue — thứ duy nhất không tạo lại được) và
`uploads` (ảnh tạm của chế độ "Chọn folder từ máy", `web` ghi, `worker` đọc).

Komodo deploy file này dưới dạng **Stack** lấy từ Git repo: push code → Komodo
pull → `docker compose up -d` (build lại image) → xong.

> Đã kiểm chứng local 2026-11-26: image build OK (~785MB), web healthy, không
> auth trả `401`, có auth trả `200`, worker nghe queue, Redis `noeviction`,
> worker dừng graceful khi nhận SIGTERM. **Chưa chạy thật trên Komodo** — nếu
> giao diện Komodo của bạn khác mô tả dưới đây, tên field có thể lệch.

---

## 1. Chuẩn bị

**Máy:** 2GB RAM là sàn. Worker đọc nguyên ảnh vào RAM để POST multipart, nên
RAM cao điểm ≈ `UPLOAD_MAX_FILE_BYTES` × `UPLOAD_WORKER_CONCURRENCY`, cộng
Next.js và Redis. Máy ~2GB → đặt `UPLOAD_WORKER_CONCURRENCY=2`.

**Đĩa:** image ~785MB, lúc build cần thêm ~1GB (node_modules đầy đủ + cache).
**Cần ít nhất 3GB trống.** VPS đang chạy bản systemd cũ đã từng ở mức 94% đầy
— dọn trước (xem mục 6), nếu không build sẽ chết giữa chừng vì hết đĩa.

**Sinh 2 khoá, lưu vào password manager:**

```bash
openssl rand -base64 32   # TOKEN_ENCRYPTION_KEY — sinh 1 lần, KHÔNG BAO GIỜ đổi
openssl rand -base64 24   # BASIC_AUTH_PASSWORD
```

> `TOKEN_ENCRYPTION_KEY` đổi là **mọi token đã lưu thành rác**, không có đường
> khôi phục. Đang chuyển từ bản systemd thì **dùng lại đúng giá trị cũ** trong
> `/opt/fbmedia/app/.env`.

**Komodo:** Komodo Core chạy ở đâu đó, và VPS đã cài **Periphery** + Docker,
đã được thêm vào Komodo dưới dạng Server. Repo private thì thêm GitHub account
(token có quyền đọc repo) trong Komodo → Settings → Git Accounts.

### Siết bảo mật VPS (nếu chưa làm)

```bash
sudo apt-get install -y ufw
sudo ufw allow 22/tcp && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw --force enable
```

Chỉ mở 22/80/443. Cổng Periphery (mặc định `8120`) chỉ mở cho IP của Komodo
Core: `sudo ufw allow from <ip-komodo-core> to any port 8120 proto tcp`.

> **Docker bỏ qua ufw** với port publish ra `0.0.0.0`. Đó là lý do
> `compose.yaml` bind `web` vào `127.0.0.1` và Redis không publish gì cả —
> đừng đổi `WEB_BIND=0.0.0.0` khi chưa hiểu hệ quả: cổng 3000 sẽ lộ ra Internet
> bằng HTTP thường dù ufw nói "đã chặn".

---

## 2. Tạo Stack trong Komodo

**Stacks → New Stack**, đặt tên `fb-media-uploader`, rồi cấu hình:

| Field | Giá trị |
|---|---|
| Server | VPS của bạn |
| Source / Mode | Git Repo |
| Git Provider / Account | `github.com` / account đã thêm (repo private) |
| Repo | `dungboss/fb-media-uploader` |
| Branch | `main` |
| File Paths | `compose.yaml` (mặc định đã đúng) |
| Env File Path | `.env` (mặc định) |

**Environment** — dán vào ô Environment. Komodo ghi nội dung này thành file
`.env` cạnh `compose.yaml`; compose nạp nó vào cả `web` và `worker`:

```env
TOKEN_ENCRYPTION_KEY=<giá trị đã sinh / giá trị cũ>
BASIC_AUTH_USER=admin
BASIC_AUTH_PASSWORD=<giá trị đã sinh>

WEBDAV_BASE_URL=https://nas-api.batmedia.info/
WEBDAV_USERNAME=<nas user>
WEBDAV_PASSWORD=<nas password>

UPLOAD_WORKER_CONCURRENCY=2
```

Có thể dùng Komodo **Variables/Secrets** (`[[TOKEN_ENCRYPTION_KEY]]`) thay vì
dán thẳng, để giá trị không hiện trong UI của Stack.

Không cần đặt:
- `REDIS_URL` — compose ép thành `redis://redis:6379`, ghi gì cũng bị đè.
- `NODE_ENV` — compose ép `production` (để `proxy.ts` fail-closed).
- Các biến `UPLOAD_*` khác — mặc định trong code đã đúng (xem `.env.example`).

> **Đừng đặt `UPLOAD_WORKER_RATE_LIMIT_MAX=1`.** Giá trị đó âm thầm bóp còn
> 1 ảnh/giây. Không đặt thì mặc định `10000` = không giới hạn (đúng ý).

Tuỳ chọn, cũng trong ô Environment:
- `WEB_PORT=3000` — cổng trên host (mặc định 3000).
- `WEB_BIND=127.0.0.1` — giữ nguyên trừ khi reverse proxy nằm ở máy khác.

**Deploy.** Lần đầu build mất vài phút. Xem log từng service trong tab của
Stack; worker phải in:

```
[media-upload-worker] listening queue=media-upload concurrency=2
```

### Tự deploy khi push

Trong Stack bật webhook (Komodo hiện URL webhook + secret), thêm vào GitHub →
repo Settings → Webhooks, content type `application/json`. Push lên `main` là
Komodo tự pull + deploy.

`compose.yaml` có `pull_policy: build`, nên **mỗi lần deploy đều build lại
image từ code mới**. Không có dòng đó thì `up` dùng lại image cũ và app vẫn
chạy code cũ mà không báo gì.

### Đừng scale worker

**Chạy đúng một container `worker`.** Usage store (header
`X-Business-Use-Case-Usage`) và cache batch nằm **in-memory trong tiến trình
worker**. Hai worker sẽ âm thầm nhân đôi tốc độ gọi Meta cho cùng một ad
account. Không dùng `--scale worker=2`, không thêm `deploy.replicas`.

---

## 3. HTTPS

**TLS là bắt buộc.** Bảo vệ duy nhất của app là HTTP Basic Auth; qua HTTP
thường mật khẩu đi dạng chữ thường.

`web` nghe `127.0.0.1:3000` trên host, nên Caddy cài trên host (như bản
systemd) vẫn dùng nguyên được. Không có tên miền thì `nip.io` vẫn cho chứng chỉ
Let's Encrypt thật.

```bash
sudo apt-get install -y debian-keyring debian-archive-keyring apt-transport-https
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | sudo gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | sudo tee /etc/apt/sources.list.d/caddy-stable.list
sudo apt-get update && sudo apt-get install -y caddy
```

`/etc/caddy/Caddyfile`:

```
180.93.232.154.nip.io {
    reverse_proxy localhost:3000
}
```

```bash
sudo systemctl restart caddy
journalctl -u caddy -n 20 --no-pager | grep -i certificate   # "certificate obtained successfully"
```

Đã có reverse proxy dạng container (Traefik, nginx-proxy…) thì cho `web` vào
network của proxy đó thay vì publish port — cần sửa `compose.yaml`.

---

## 4. Kiểm tra sau deploy — đừng bỏ bước này

```bash
curl -o /dev/null -w "%{http_code}\n" https://<host>/api/webdav/entries
```

**Phải ra `401`.** Ra `200` = **NAS công ty đang phơi ra Internet** — dừng
Stack ngay, kiểm tra `BASIC_AUTH_PASSWORD`.

Ra `503` (và container `web` báo unhealthy): thiếu `BASIC_AUTH_PASSWORD`.
`proxy.ts` cố ý từ chối phục vụ thay vì mở cửa.

Kiểm tra Redis và volume:

```bash
docker ps --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'   # redis KHÔNG có 0.0.0.0:6379
docker exec fb-media-uploader-redis-1 redis-cli CONFIG GET maxmemory-policy   # noeviction
```

(Tên container theo dạng `<tên-stack>-<service>-1`.)

Đăng nhập `admin` + `BASIC_AUTH_PASSWORD`, thêm token Facebook (hoặc chuyển
token cũ — mục 5).

---

## 5. Chuyển từ bản systemd cũ

VPS đang chạy `fbmedia-web` + `fbmedia-worker` (systemd) và Redis của host.
`web` mới cũng cần cổng 3000, nên phải dừng bản cũ trước khi deploy Stack.

```bash
# 1. Chờ hàng đợi rỗng (job đang chờ trong Redis cũ sẽ KHÔNG được chuyển sang)
redis-cli LLEN bull:media-upload:wait   # phải ra 0
redis-cli ZCARD bull:media-upload:delayed   # job đang chờ retry/429 — cũng phải 0

# 2. Dừng bản cũ
sudo systemctl disable --now fbmedia-web fbmedia-worker
```

**Token:** cách đơn giản nhất là **thêm lại token** trên dashboard mới (thường
chỉ vài cái). Muốn mang token cũ sang thì phải dùng **đúng
`TOKEN_ENCRYPTION_KEY` cũ**, rồi chép snapshot Redis vào volume mới *trước
lần start đầu tiên của container redis*:

```bash
redis-cli SAVE                                        # ghi /var/lib/redis/dump.rdb
# Deploy Stack 1 lần cho Komodo tạo volume, rồi dừng riêng redis:
docker stop fb-media-uploader-redis-1
VOL=$(docker volume ls -q | grep redis-data)          # vd fb-media-uploader_redis-data
docker run --rm -v "$VOL":/data -v /var/lib/redis:/old alpine \
  sh -c 'rm -rf /data/appendonlydir /data/dump.rdb && cp /old/dump.rdb /data/ && chown 999:1000 /data/dump.rdb'
docker start fb-media-uploader-redis-1
```

Xoá `appendonlydir` là bắt buộc: khi có AOF, Redis bỏ qua `dump.rdb`. Mở
dashboard xem token cũ đã hiện chưa. *(Quy trình này chưa chạy thật — nếu
token không hiện, cứ thêm lại.)*

**Dọn bản cũ** sau khi bản Docker chạy ổn (cũng là cách lấy lại đĩa):

```bash
sudo rm /etc/systemd/system/fbmedia-{web,worker}.service && sudo systemctl daemon-reload
sudo rm -rf /opt/fbmedia/app/node_modules /opt/fbmedia/app/.next
sudo systemctl disable --now redis-server   # chỉ khi không còn gì khác dùng Redis host
```

Giữ Caddy — nó vẫn proxy về `localhost:3000`.

---

## 6. Bảo trì

**Dọn đĩa** — mỗi lần deploy để lại image cũ và build cache:

```bash
docker image prune -f
docker builder prune -f --filter until=72h
df -h /
```

**Cập nhật code:** push lên `main` (có webhook) hoặc bấm **Deploy** trong Stack.
Không cần SSH.

**Đổi biến môi trường:** sửa ô Environment trong Komodo rồi Deploy lại.

---

## 7. Backup — thứ duy nhất không thể tạo lại

Mất volume `redis-data` là mất token; mất `TOKEN_ENCRYPTION_KEY` là token còn
cũng vô dụng. **Cần cả hai mới khôi phục được.**

```bash
docker exec fb-media-uploader-redis-1 redis-cli SAVE
VOL=$(docker volume ls -q | grep redis-data)
docker run --rm -v "$VOL":/data -v /root:/backup alpine \
  tar czf /backup/redis-$(date +%F).tgz -C /data .
```

`TOKEN_ENCRYPTION_KEY` cất ở password manager, **không** cất chung chỗ với
backup Redis.

> **`docker compose down -v` / "Destroy" kèm xoá volume trong Komodo = xoá
> token.** Chỉ dùng Stop/Restart/Deploy.

---

## 8. Bảo mật — app này có gì và không có gì

**Có:** Basic Auth chặn toàn bộ app (`proxy.ts`, fail-closed ở production);
token + app secret mã hoá AES-256-GCM; Redis không có port nào trên host;
`web` chỉ bind loopback; container chạy user `node` (không phải root); secrets
không nằm trong image (`.dockerignore` loại `.env*`).

**Không có:** chống brute-force, audit log, phân quyền, multi-user.

→ Đủ để "không phơi NAS ra Internet", **không đủ** cho "enterprise auth".

---

## Chạy stack Docker trên máy local

```bash
cp .env.example .env    # điền TOKEN_ENCRYPTION_KEY, BASIC_AUTH_PASSWORD, WEBDAV_*
docker compose up -d --build
open http://localhost:3000
```

Redis trong compose không publish port nên **không đụng** Redis của DBngin
trên `:6379`, nhưng nó là một kho token **riêng** — token đã thêm ở chế độ
`npm run dev:all` sẽ không hiện ở đây. Phát triển hằng ngày vẫn dùng
`npm run dev:all`.

---

## Vì sao VPS, không phải PaaS

3 tiến trình (web, worker, Redis): PaaS như Render tính tiền theo service → 3
hoá đơn (~$24,50/tháng); VPS tính theo máy (~$6). Băng thông là chi phí ẩn —
batch 10.000 ảnh ≈ 50GB egress. Khảo giá đầy đủ:
`plans/reports/researcher-260717-0012-cheapest-hosting.md`.

## Xem thêm

- [`compose.yaml`](../compose.yaml), [`Dockerfile`](../Dockerfile)
- `proxy.ts` — logic Basic Auth fail-closed
- `.env.example` — mô tả mọi biến môi trường
