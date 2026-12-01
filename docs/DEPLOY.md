# Runbook deploy

Situs LPKS Fujisaki Gakuin Center berjalan di satu server (VPS) lewat Docker Compose (ADR-0001), dan terbuka di `https://lpkfujisaki.my.id` (PRD §1.2). Setiap kali CI hijau di `main`, workflow **Deploy** di GitHub Actions masuk ke server lewat SSH dan memasang versi baru. Runbook ini menjelaskan deploy pertama, pembaruan, cek kesehatan, cadangan, dan pemulihan.

## Gambaran server

| Hal | Isi |
|---|---|
| Server | Ubuntu, pengguna `deploy` (anggota grup `docker`, tanpa sudo, login hanya dengan kunci deploy). Server ini juga menjalankan proyek akun-digital di `/opt/akun-digital`. |
| Alamat SSH | `deploy@lpkfujisaki.my.id`, karena domain situs menunjuk ke server. Alamat IP server adalah nilai secret `VPS_HOST`, dan sengaja tidak ditulis di repo publik ini. |
| Alamat situs | `https://lpkfujisaki.my.id`. `http://` dan `www.lpkfujisaki.my.id` dialihkan permanen ke sana dengan path yang sama (PRD §1.2). |
| Repo di server | `/opt/lpk-fujisaki/repo`, salinan repo GitHub. Jangan ubah berkas di folder ini, karena deploy menggantinya. |
| Berkas env produksi | `/opt/lpk-fujisaki/produksi.env`, berisi pengaturan dan rahasia. Berkas ini tidak pernah masuk repo. |
| Skrip | `deploy/deploy.sh` (deploy), `deploy/pulihkan.sh` (pemulihan), `deploy/cadangan.sh` (cadangan harian, dijalankan layanan `cadangan`) |

Layanan di `compose.prod.yml` (nama proyek Compose `lpk-fujisaki`):

| Layanan | Isi | Jaringan |
|---|---|---|
| `app` | Situs dan panel pegawai (Next.js) | default dan `proxy`, dengan alias `lpk-fujisaki-app` |
| `postgres` | Database PostgreSQL 17 | hanya default |
| `cadangan` | Cadangan harian database (`pg_dump`) | hanya default |

Tidak ada layanan yang membuka port ke host. Port 80 dan 443 dipegang [Caddy bersama](#caddy-bersama).

Data yang bertahan antar-deploy disimpan di volume Docker:

| Volume | Isi |
|---|---|
| `lpk-fujisaki_postgres-data` | Database |
| `lpk-fujisaki_foto-galeri` | Foto galeri yang diunggah pegawai (`FOLDER_FOTO_GALERI`, PRD §3.4) |
| `lpk-fujisaki_cadangan` | Cadangan database 14 hari terakhir |

Deploy tidak pernah menghapus volume. **Jangan pernah menjalankan `docker compose down -v`**, karena `-v` menghapus semua volume beserta datanya.

### Menjalankan perintah `docker compose` di server

Setiap kali membuka sesi SSH baru, jalankan dua baris ini sekali. Setelah itu perintah `docker compose …` di runbook ini bisa dijalankan apa adanya.

```bash
cd /opt/lpk-fujisaki/repo
export COMPOSE_FILE=compose.prod.yml COMPOSE_ENV_FILES=/opt/lpk-fujisaki/produksi.env
```

## Caddy bersama

Satu Caddy di `/opt/caddy-bersama` melayani HTTPS untuk semua proyek di server. Caddy ini sudah berjalan sejak 2026-11-30, dan cara menyiapkannya dicatat di `docs/DEPLOY.md` repo akun-digital, bagian "Caddy bersama". Caddy ini bukan milik satu proyek, dan dikelola langsung di server, bukan lewat deploy.

| Hal | Isi |
|---|---|
| Container | `caddy-bersama`, satu-satunya yang membuka port 80 dan 443 |
| Jaringan Docker | `proxy` (eksternal). Layanan `app` bergabung dengan alias `lpk-fujisaki-app`. `postgres` dan `cadangan` tidak bergabung. |
| Pengaturan | `/opt/caddy-bersama/etc/Caddyfile`, berisi `import /proyek/*/situs.caddy` |
| Blok situs lpk-fujisaki | `deploy/situs.caddy` di repo ini. Caddy bersama membacanya dari `/opt/lpk-fujisaki/repo/deploy`, dan setiap deploy memuat ulang Caddy. |

Yang dipasang ke Caddy adalah folder `deploy/`, bukan berkas `situs.caddy` saja, supaya berkas dari commit baru terbaca saat Caddy dimuat ulang. Bila `situs.caddy` dari commit baru salah, Caddy menolak memuat ulang dan tetap memakai pengaturan lama, jadi situs akun-digital tetap terbuka.

Satu-satunya perubahan di `/opt/caddy-bersama` untuk proyek ini adalah satu baris volume, yang ditambahkan saat [deploy pertama](#deploy-pertama).

## Berkas env produksi

Aplikasi membaca pengaturannya dari `/opt/lpk-fujisaki/produksi.env`. Daftar di bawah memuat semua variabel di `.env.example`, ditambah satu variabel khusus server, beserta nilai produksinya.

| Variabel | Nilai produksi | Keterangan |
|---|---|---|
| `DATABASE_URL` | Jangan ditulis | Diisi `compose.prod.yml`: `postgres://app:<POSTGRES_PASSWORD>@postgres:5432/app` |
| `POSTGRES_PASSWORD` | Rahasia acak, khusus server | Password database. Buat dengan `openssl rand -hex 32`. Jangan diganti setelah deploy pertama, karena database yang sudah ada tetap memakai password lama. |
| `BETTER_AUTH_SECRET` | Rahasia acak | Buat dengan `openssl rand -base64 32` |
| `BETTER_AUTH_URL` | `https://lpkfujisaki.my.id` | Tanpa garis miring di akhir. Dipakai tautan di email, dan diperiksa cek kesehatan deploy. |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD` | Dari akun SMTP lembaga | Diisi di tiket T22 (#49). Sebelum itu baris ini boleh tidak ada; situs tetap berjalan, tetapi email (verifikasi, atur ulang kata sandi, pegawai baru) gagal dikirim. |
| `EMAIL_PENGIRIM` | `LPKS Fujisaki Gakuin Center <no-reply@lpkfujisaki.my.id>` | PRD §5.3, keputusan 2026-11-30 |
| `EMAIL_KOTAK_KELUAR` | Jangan ditulis | Khusus test. Bila diisi, email tidak dikirim. |
| `FOLDER_FOTO_GALERI` | Jangan ditulis | Diisi `compose.prod.yml`: `/data/foto-galeri`, di volume `lpk-fujisaki_foto-galeri` |
| `ADMIN_PERTAMA_NAMA`, `ADMIN_PERTAMA_EMAIL`, `ADMIN_PERTAMA_KATA_SANDI` | Jangan ditulis | Hanya dipakai sekali di [deploy pertama](#deploy-pertama) langkah 8, lewat terminal, supaya kata sandi Admin tidak tersimpan di server |

Isi berkasnya, dengan setiap `<…>` diganti nilai sungguhan:

```
POSTGRES_PASSWORD=<hasil openssl rand -hex 32>
BETTER_AUTH_SECRET=<hasil openssl rand -base64 32>
BETTER_AUTH_URL=https://lpkfujisaki.my.id
EMAIL_PENGIRIM=LPKS Fujisaki Gakuin Center <no-reply@lpkfujisaki.my.id>
SMTP_HOST=<server SMTP>
SMTP_PORT=<port SMTP>
SMTP_USER=<pengguna SMTP>
SMTP_PASSWORD=<password SMTP>
```

Sebelum T22 selesai, empat baris `SMTP_…` boleh dihapus dulu.

Setelah berkas ini diubah, jalankan deploy lagi (bagian [Pembaruan](#pembaruan)) supaya aplikasi memakai nilai barunya.

## Deploy pertama

Syaratnya, tiket T19 sudah selesai: pengguna `deploy` siap, kunci deploy lpk-fujisaki terpasang di `~deploy/.ssh/authorized_keys`, `lpkfujisaki.my.id` dan `www.lpkfujisaki.my.id` menunjuk ke server, Caddy bersama sudah berjalan, dan secret `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY` sudah terpasang di repo.

Workflow Deploy yang berjalan otomatis sebelum langkah 3–5 di bawah selesai akan gagal, karena repo, berkas env, atau baris volume Caddy belum ada di server. Itu wajar: setelah langkah 5, jalankan deploy lagi lewat langkah 6.

1. Masuk ke server dengan kunci deploy:

   ```bash
   ssh -i <berkas kunci deploy> deploy@lpkfujisaki.my.id
   ```

2. Pastikan empat perintah pertama di bawah ini menampilkan versi, dan perintah kelima menampilkan `proxy`:

   ```bash
   docker compose version
   docker buildx version
   git --version
   curl --version
   docker network ls --filter name=^proxy$ --format '{{.Name}}'
   ```

3. Salin repo ke server:

   ```bash
   git clone https://github.com/Mandalika-IT-Devs/lpk-fujisaki.git /opt/lpk-fujisaki/repo
   ```

4. Buat berkas env produksi yang hanya bisa dibaca pengguna `deploy`, lalu isi mengikuti bagian [Berkas env produksi](#berkas-env-produksi). Simpan dengan Ctrl+O lalu Enter, dan keluar dengan Ctrl+X.

   ```bash
   install -m 600 /dev/null /opt/lpk-fujisaki/produksi.env
   nano /opt/lpk-fujisaki/produksi.env
   ```

5. Daftarkan blok situs ke Caddy bersama. Buka `/opt/caddy-bersama/compose.yml` dengan `nano`, lalu tambahkan satu baris ini di bawah baris volume akun-digital (`- /opt/akun-digital/repo/deploy:/proyek/akun-digital:ro`), dengan indentasi yang sama:

   ```yaml
         - /opt/lpk-fujisaki/repo/deploy:/proyek/lpk-fujisaki:ro
   ```

   Lalu buat ulang Caddy bersama. Semua situs di server, termasuk `https://akun.miwedigital.store`, mati beberapa detik saat itu.

   ```bash
   docker compose --project-directory /opt/caddy-bersama up -d
   ```

   Jangan ubah baris lain di `/opt/caddy-bersama`.

6. Jalankan deploy pertama dengan salah satu cara ini:
   - **Dari GitHub:** buka tab **Actions**, pilih workflow **Deploy**, klik **Run workflow**, pilih branch `main`, lalu klik **Run workflow** lagi.
   - **Dari server:** ambil dulu commit terbaru dari GitHub, lalu pasang commit teratas `main`:

     ```bash
     git -C /opt/lpk-fujisaki/repo fetch origin
     bash /opt/lpk-fujisaki/repo/deploy/deploy.sh "$(git -C /opt/lpk-fujisaki/repo rev-parse origin/main)"
     ```

   Deploy pertama butuh beberapa menit, karena image harus dibangun dan Caddy mengambil sertifikat HTTPS untuk `lpkfujisaki.my.id` dan `www.lpkfujisaki.my.id`. Deploy berhasil bila baris terakhirnya `✓ Deploy <commit> selesai.`

7. Pastikan `https://akun.miwedigital.store/` tetap terbuka:

   ```bash
   curl -sS -o /dev/null -w '%{http_code}\n' https://akun.miwedigital.store/
   ```

   Hasil yang benar adalah `200`.

8. Buat Admin pertama dengan skrip `pnpm admin:pertama` (PRD §5.5). Perintah `read` menanyakan nama, email, dan kata sandi Admin satu per satu. Kata sandi minimal 8 karakter, dan tidak tampil saat diketik.

   ```bash
   cd /opt/lpk-fujisaki/repo
   export COMPOSE_FILE=compose.prod.yml COMPOSE_ENV_FILES=/opt/lpk-fujisaki/produksi.env
   read -r -p 'Nama Admin: ' ADMIN_PERTAMA_NAMA
   read -r -p 'Email Admin: ' ADMIN_PERTAMA_EMAIL
   read -r -s -p 'Kata sandi Admin: ' ADMIN_PERTAMA_KATA_SANDI; echo
   export ADMIN_PERTAMA_NAMA ADMIN_PERTAMA_EMAIL ADMIN_PERTAMA_KATA_SANDI
   docker compose run --rm -e ADMIN_PERTAMA_NAMA -e ADMIN_PERTAMA_EMAIL -e ADMIN_PERTAMA_KATA_SANDI app pnpm admin:pertama
   unset ADMIN_PERTAMA_KATA_SANDI
   ```

   Skrip berhasil bila tampil `Admin pertama dibuat dengan email <email>.` Skrip menolak berjalan bila sudah ada Admin; Admin berikutnya dibuat oleh Admin di panel pegawai.

9. Buka `https://lpkfujisaki.my.id` di browser, lalu masuk ke panel pegawai di `https://lpkfujisaki.my.id/panel/masuk` dengan akun Admin tadi. Coba juga `http://lpkfujisaki.my.id/program` dan `https://www.lpkfujisaki.my.id/program`: keduanya harus berpindah ke `https://lpkfujisaki.my.id/program`.

## Pembaruan

Setiap merge ke `main` yang membuat CI hijau otomatis memicu workflow **Deploy**. Hasilnya bisa dilihat di tab **Actions** GitHub, workflow **Deploy**. Deploy bisa juga dijalankan sendiri, misalnya setelah berkas env produksi diubah:
- **Dari GitHub:** tab **Actions** → **Deploy** → **Run workflow**, pada branch `main`.
- **Dari server:** `bash /opt/lpk-fujisaki/repo/deploy/deploy.sh <commit>`, dengan `<commit>` berupa hash commit di `main`. Jangan jalankan deploy dari server saat workflow Deploy sedang berjalan.

`deploy/deploy.sh` menjalankan lima langkah, dan berhenti di langkah pertama yang gagal:
1. Ambil commit itu dari GitHub. Commit di luar branch `main` ditolak.
2. Build image aplikasi. Image `postgres` diperbarui ke rilis terbaru di versi utamanya.
3. Jalankan migrasi database.
4. Nyalakan ulang aplikasi. Volume tidak dihapus, jadi database, foto galeri, dan cadangan tetap ada. Caddy bersama dinyalakan bila belum berjalan, lalu pengaturannya dimuat ulang.
5. Cek kesehatan: `https://lpkfujisaki.my.id/` terbuka, serta `http://lpkfujisaki.my.id/program` dan `https://www.lpkfujisaki.my.id/program` dialihkan permanen ke `https://lpkfujisaki.my.id/program`. Cek ini memakai `curl --resolve`, jadi permintaannya masuk ke Caddy bersama di server itu sendiri.

Deploy kedua dengan commit yang sama tidak mengubah data: migrasi yang sudah berjalan dilewati, dan volume tetap dipakai.

Bila deploy gagal, keluarannya menampilkan keadaan layanan, perintah untuk melihat log aplikasi dan Caddy di server, serta perintah untuk kembali ke commit sebelumnya. Log GitHub Actions terbuka untuk umum, jadi log aplikasi dan galat database hanya dibaca di server, tidak pernah di log Actions. Keduanya bisa memuat data calon peserta dan IP pengunjung. Perintah untuk kembali ke commit sebelumnya:

```bash
bash /opt/lpk-fujisaki/repo/deploy/deploy.sh <commit sebelumnya>
```

Kembali ke commit sebelumnya tidak membatalkan migrasi database yang sudah berjalan.

## Cek kesehatan

Deploy selalu diakhiri cek kesehatan. Untuk memeriksa sendiri, jalankan di server, setelah dua baris di [Menjalankan perintah `docker compose` di server](#menjalankan-perintah-docker-compose-di-server):

| Perintah | Hasil yang benar |
|---|---|
| `docker compose ps` | `app` dan `postgres` berstatus `Up … (healthy)`, `cadangan` berstatus `Up`. Kolom `PORTS` tidak berisi `0.0.0.0`. |
| `curl -sS -o /dev/null -w '%{http_code}\n' https://lpkfujisaki.my.id/` | `200` |
| `curl -sSI http://lpkfujisaki.my.id/program` | `HTTP/1.1 308 Permanent Redirect` dengan `Location: https://lpkfujisaki.my.id/program` |
| `curl -sSI https://www.lpkfujisaki.my.id/program` | `HTTP/2 301` dengan `location: https://lpkfujisaki.my.id/program` |
| `curl -sS -o /dev/null -w '%{http_code}\n' https://akun.miwedigital.store/` | `200` |
| `docker ps --format '{{.Names}} {{.Ports}}' \| grep -E ':(80\|443)->'` | Hanya baris `caddy-bersama` |
| `docker compose logs --tail 100 app` | Log aplikasi tanpa galat berulang |
| `docker logs --tail 100 caddy-bersama` | Log Caddy, termasuk pengambilan dan pembaruan sertifikat |

Bila aplikasi bermasalah tetapi kodenya tidak berubah, nyalakan ulang aplikasinya dengan `docker compose restart app`.

## Cadangan

- Layanan `cadangan` membuat satu cadangan database dengan `pg_dump` setiap hari pukul 02.00 WIB (PRD §12.7). Jam ini memakai WIB, bukan jam server, karena layanan itu berjalan dengan `TZ: Asia/Jakarta`. Bila server atau layanan mati pukul 02.00, cadangan hari itu dibuat begitu layanan menyala lagi.
- Nama berkasnya `lpk-fujisaki-<tahun>-<bulan>-<tanggal>-<jam><menit><detik>.dump`, dengan tanggal dan jam WIB, misalnya `lpk-fujisaki-2026-11-01-020004.dump`.
- Setiap cadangan disimpan 14 hari, lalu dihapus otomatis. Contoh: cadangan bertanggal 01-11-2026 masih ada pada 14-11-2026, dan dihapus pada 15-11-2026, tepat setelah pukul 00.00 WIB. Data yang dihapus dari sistem (§12.4, §12.5) masih ada di cadangan paling lama 14 hari.
- Cadangan hanya berisi database. Foto galeri ada di volume `lpk-fujisaki_foto-galeri` dan tidak ikut dicadangkan.

Perintah di server:

| Perintah | Kegunaan |
|---|---|
| `docker compose exec cadangan ls -l /cadangan` | Melihat daftar cadangan. Ada satu cadangan untuk setiap hari, dan yang tertua berumur paling lama 14 hari. |
| `docker compose logs --tail 50 cadangan` | Melihat kapan cadangan dibuat, gagal, atau dihapus |

Cadangan di volume ikut hilang bila servernya rusak. Karena itu, sesekali, misalnya seminggu sekali, salin cadangan terbaru ke komputer Anda. Salinan di komputer tidak dihapus otomatis, jadi hapus sendiri salinan yang lebih tua dari 14 hari.

1. Di server, salin berkas dari volume ke folder `/opt/lpk-fujisaki`:

   ```bash
   docker compose cp cadangan:/cadangan/<nama cadangan> /opt/lpk-fujisaki/<nama cadangan>
   ```

2. Di komputer Anda, ambil berkasnya, lalu hapus salinannya di server:

   ```bash
   scp -i <berkas kunci deploy> deploy@lpkfujisaki.my.id:/opt/lpk-fujisaki/<nama cadangan> .
   ssh -i <berkas kunci deploy> deploy@lpkfujisaki.my.id rm /opt/lpk-fujisaki/<nama cadangan>
   ```

## Pemulihan

Pemulihan mengganti seluruh isi database dengan isi satu cadangan. Akun, pendaftaran, dan perubahan yang dibuat setelah cadangan itu hilang. Foto galeri tidak disentuh.

### Pemulihan di server yang sama

1. Jalankan dua baris di [Menjalankan perintah `docker compose` di server](#menjalankan-perintah-docker-compose-di-server), lalu lihat daftar cadangan dengan `docker compose exec cadangan ls -l /cadangan`.
2. Jalankan pemulihan dengan nama cadangan yang dipilih:

   ```bash
   bash /opt/lpk-fujisaki/repo/deploy/pulihkan.sh <nama cadangan>
   ```

3. Ketik `PULIHKAN` saat diminta. Skrip ini menjalankan lima langkah:
   1. menghentikan aplikasi dan layanan cadangan;
   2. menghapus database, lalu membuatnya ulang kosong;
   3. memuat isi cadangan;
   4. menjalankan migrasi dari versi yang sedang terpasang;
   5. menyalakan aplikasi dan layanan cadangan lagi.

   Pemulihan berhasil bila baris terakhirnya `✓ Database dipulihkan dari <nama cadangan>.` Bila salah satu langkah gagal, skrip menyebut langkah yang gagal, keadaan situs saat itu, dan perintah berikutnya. Cadangan yang rusak ditolak sebelum database diubah.
4. Buka situs dan panel pegawai, lalu periksa datanya.

### Pemulihan ke database kosong, misalnya di server baru

1. Jalankan [Deploy pertama](#deploy-pertama) langkah 1–6. Setelah itu database berisi tabel kosong.
2. Dari komputer Anda, kirim cadangan ke server. Ganti `<IP server>` dengan alamat IP server baru, karena domain situs mungkin masih menunjuk ke server lama:

   ```bash
   scp -i <berkas kunci deploy> <nama cadangan> deploy@<IP server>:/opt/lpk-fujisaki/
   ```

3. Di server, masukkan berkas itu ke volume cadangan:

   ```bash
   cd /opt/lpk-fujisaki/repo
   export COMPOSE_FILE=compose.prod.yml COMPOSE_ENV_FILES=/opt/lpk-fujisaki/produksi.env
   docker compose cp /opt/lpk-fujisaki/<nama cadangan> cadangan:/cadangan/<nama cadangan>
   rm /opt/lpk-fujisaki/<nama cadangan>
   ```

   Layanan cadangan menghapus setiap cadangan yang tanggalnya 14 hari atau lebih sebelum hari ini, termasuk yang baru dimasukkan. Jadi pakai cadangan yang berumur kurang dari 14 hari.

4. Ikuti [Pemulihan di server yang sama](#pemulihan-di-server-yang-sama) langkah 2–4. Akun Admin ikut terpulihkan dari cadangan, jadi langkah 8 deploy pertama tidak perlu dijalankan.
