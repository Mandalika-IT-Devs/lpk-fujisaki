# Bahan: deploy ke VPS bersama (2026-11-30)

Bahan untuk `/tiket:rencanakan-tahap`, bukan aturan. Hasil pemeriksaan VPS (hanya baca) dan pilihan pemilik: **Caddy bersama yang terpisah**.

## Keadaan VPS

- Alamat 43.134.53.155, Ubuntu 26.04, 2 vCPU, RAM 3,6 GB (sekitar 2,7 GB bebas), swap 2 GB, sisa disk sekitar 21 GB. Build image di server masih aman.
- Zona waktu server CST (China). Jadwal cadangan wajib memakai `TZ: Asia/Jakarta`.
- Domain `lpkfujisaki.my.id` dan `www.lpkfujisaki.my.id` sudah menunjuk ke server.
- Pengguna `deploy` (grup `docker`) sudah ada dan dipakai proyek **akun-digital** di `/opt/akun-digital`.
- Caddy milik compose akun-digital memegang port 80/443. Caddyfile-nya hanya berisi satu situs dan ikut repo akun-digital.
- Auto-deploy akun-digital berjalan begini: workflow `deploy.yml` (`workflow_run` setelah CI hijau di `main`) masuk lewat SSH, lalu menjalankan `bash /opt/akun-digital/repo/deploy/deploy.sh <sha>`. Urutannya: ambil commit, build, migrasi, nyalakan ulang, cek HTTPS. lpk-fujisaki meniru pola ini.

## Rancangan: Caddy bersama

Satu Caddy berdiri sendiri, bukan milik salah satu proyek. Caddy ini satu-satunya yang membuka port 80/443.

**Sudah berjalan sejak 2026-11-30** (akun-digital PR #269). Isi lengkap dan cara menyiapkannya ada di `docs/DEPLOY.md` repo akun-digital, bagian "Caddy bersama".

```
/opt/caddy-bersama/            (milik deploy, dikelola manual di server)
  compose.yml                  container caddy-bersama, port 80/443/443udp, volume data+config, jaringan `proxy`
  etc/Caddyfile                import /proyek/*/situs.caddy
```

- Jaringan Docker eksternal bernama `proxy`, dibuat sekali dengan `docker network create proxy`.
- Setiap proyek menyimpan blok situsnya sendiri di repo, di `deploy/situs.caddy`. Caddy bersama memasang **folder** `deploy/` read-only per proyek, misalnya `/opt/lpk-fujisaki/repo/deploy:/proyek/lpk-fujisaki:ro`. Yang dipasang folder, bukan berkasnya saja, karena bind mount satu berkas tertahan di versi lama setelah `git checkout`. Jadi rute situs ikut versi kode, dan `deploy.sh` setiap proyek menyalakan Caddy bersama bila belum berjalan, lalu menjalankan `docker exec caddy-bersama caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile`.
- Menambahkan lpk-fujisaki berarti menambah satu baris volume di `/opt/caddy-bersama/compose.yml`, lalu membuat ulang container-nya. Semua situs mati beberapa detik saat itu.
- App setiap proyek bergabung ke jaringan `proxy` dengan alias unik (`lpk-fujisaki-app`, `akun-digital-app`). PostgreSQL dan layanan cadangan **tetap hanya di jaringan default proyeknya**.
- Tidak ada proyek yang membuka port ke host selain Caddy bersama.

## Yang berubah di T19 dan T20 lpk-fujisaki

- **Domain:** `lpkfujisaki.my.id` menggantikan `www.lpkfujisaki.com` (PRD §1.2). Usul: alamat utama `lpkfujisaki.my.id`, dan `www.` dialihkan permanen ke sana.
- **Alamat pengirim email:** `no-reply@lpkfujisaki.my.id`, dengan SPF/DKIM dari penyedia SMTP.
- **`compose.prod.yml`:** app, postgres, dan cadangan **tanpa Caddy** dan tanpa port host. App ikut jaringan eksternal `proxy` dengan alias `lpk-fujisaki-app`. Ada volume untuk data PostgreSQL, foto galeri, dan cadangan. Nama proyek compose `lpk-fujisaki`.
- **`deploy/situs.caddy`:** blok `lpkfujisaki.my.id` → `reverse_proxy lpk-fujisaki-app:3000`, ditambah pengalihan `www.`.
- **`deploy/deploy.sh <commit>`** di `/opt/lpk-fujisaki/repo`, dengan berkas env `/opt/lpk-fujisaki/produksi.env`. Setelah app menyala, skrip memuat ulang Caddy bersama. Cek kesehatan memakai `curl --resolve lpkfujisaki.my.id:443:127.0.0.1`. Log Actions publik, jadi skrip tidak mencetak log container atau galat database.
- **Cadangan:** `pg_dump` harian pukul 02.00 WIB (`TZ: Asia/Jakarta`), disimpan 14 hari, lengkap dengan skrip pemulihan.
- **`.github/workflows/deploy.yml`:** blok di issue #14 rusak, jadi diganti dengan pola workflow akun-digital, dengan path `/opt/lpk-fujisaki/repo/deploy/deploy.sh`.
- **T19 yang tersisa:** kunci SSH deploy baru khusus lpk-fujisaki (dipasang di `~deploy/.ssh/authorized_keys`), secret `VPS_HOST`, `VPS_USER=deploy`, dan `VPS_SSH_KEY`, akun SMTP, serta data Admin pertama. Docker dan pengguna `deploy` sudah ada.

## Urutan

1. ~~akun-digital pindah ke Caddy bersama~~ selesai 2026-11-30 lewat PR #269 di repo akun-digital. Sertifikat lama tetap dipakai.
2. PRD dan T20 lpk-fujisaki diperbarui lewat `/tiket:rencanakan-tahap`, lalu T19 diselesaikan.
3. `/tiket:jalankan` T20, lalu deploy pertama dan `pnpm admin:pertama`.
