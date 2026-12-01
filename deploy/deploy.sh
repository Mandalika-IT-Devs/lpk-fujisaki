#!/usr/bin/env bash
# Memasang satu commit di server produksi (docs/DEPLOY.md). Dijalankan workflow Deploy
# (.github/workflows/deploy.yml) lewat SSH setelah CI hijau di main, atau oleh pengelola server:
#
#   bash /opt/lpk-fujisaki/repo/deploy/deploy.sh <commit>
#
# Urutannya:
#   1. ambil commit itu dari GitHub;
#   2. build image aplikasi;
#   3. jalankan migrasi database;
#   4. nyalakan ulang aplikasi tanpa menghapus data (volume tidak pernah dihapus), lalu nyalakan Caddy bersama
#      bila belum berjalan dan muat ulang pengaturannya;
#   5. cek kesehatan: https://lpkfujisaki.my.id/ terbuka, serta http:// dan www. dialihkan ke sana (PRD §1.2).
#
# Berkas env produksi dibaca dari BERKAS_ENV, bawaannya /opt/lpk-fujisaki/produksi.env. Docker Compose memakai
# compose.prod.yml di repo ini, kecuali COMPOSE_FILE sudah diisi.
#
# Proxy HTTPS adalah Caddy bersama di CADDY_BERSAMA, bawaannya /opt/caddy-bersama (docs/DEPLOY.md). Caddy itu
# memegang port 80 dan 443 untuk semua proyek di server dan membaca deploy/situs.caddy dari repo ini.
#
# Keluaran skrip ini masuk log GitHub Actions, yang terbuka untuk umum. Karena itu skrip ini tidak pernah mencetak
# log container atau galat database, yang bisa memuat data calon peserta atau IP pengunjung. Bila ada yang gagal,
# skrip menyebut perintah untuk melihatnya langsung di server.
#
# Semua langkah ada di dalam fungsi, dan baris terakhir berkas ini memanggilnya, sehingga bash sudah membaca
# seluruh berkas sebelum `git checkout` menggantinya. Setelah commit diambil, langkah 2–5 dijalankan oleh
# deploy.sh dari commit itu sendiri, yang dipanggil ulang dengan DEPLOY_COMMIT_DIAMBIL berisi commit tersebut.
set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BERKAS_ENV="${BERKAS_ENV:-/opt/lpk-fujisaki/produksi.env}"
export COMPOSE_FILE="${COMPOSE_FILE:-$REPO/compose.prod.yml}"
export COMPOSE_ENV_FILES="$BERKAS_ENV"
CADDY_BERSAMA="${CADDY_BERSAMA:-/opt/caddy-bersama}"

# Alamat utama situs (PRD §1.2), sama dengan deploy/situs.caddy.
DOMAIN=lpkfujisaki.my.id

# Percobaan cek HTTPS, berjeda 5 detik. Pada deploy pertama, Caddy butuh waktu untuk mengambil sertifikat.
PERCOBAAN_CEK_HTTPS=36

langkah() {
	printf '\n▶ %s\n' "$*"
}

gagal() {
	printf '\n✗ %s\n' "$*" >&2
	exit 1
}

ambil_commit() {
	local commit=$1 sebelumnya
	langkah "1/5 Mengambil commit $commit"
	cd "$REPO"
	sebelumnya="$(git rev-parse HEAD)"
	git fetch --quiet --prune origin ||
		gagal "Repo GitHub tidak bisa diambil. Periksa koneksi internet server, lalu jalankan ulang deploy."
	git cat-file -e "$commit^{commit}" 2>/dev/null ||
		gagal "Commit $commit tidak ada di GitHub. Periksa commit-nya, lalu jalankan ulang deploy."
	git merge-base --is-ancestor "$commit" origin/main ||
		gagal "Commit $commit bukan bagian dari branch main, jadi tidak dipasang. Pilih commit dari main, lalu jalankan ulang deploy."
	git checkout --quiet --detach "$commit" ||
		gagal "Commit $commit tidak bisa diambil karena ada berkas yang diubah langsung di $REPO. Lihat \`git -C $REPO status\`, kembalikan berkas itu, lalu jalankan ulang deploy."
	commit="$(git rev-parse HEAD)"
	DEPLOY_COMMIT_DIAMBIL="$commit" DEPLOY_COMMIT_SEBELUMNYA="$sebelumnya" \
		exec bash "$REPO/deploy/deploy.sh" "$commit"
}

# Awalan perintah docker compose yang bisa disalin pengelola server, dengan berkas compose dan env yang sama
# seperti deploy ini.
perintah_compose() {
	printf 'cd %s && COMPOSE_FILE=%s COMPOSE_ENV_FILES=%s docker compose' "$REPO" "$COMPOSE_FILE" "$BERKAS_ENV"
}

# Dipanggil lewat trap EXIT bila deploy gagal setelah commit diambil: menampilkan keadaan layanan, termasuk
# status health, tanpa isi log-nya.
# shellcheck disable=SC2317
tampilkan_keadaan() {
	printf '\n--- Keadaan layanan ---\n' >&2
	docker compose ps --all >&2 || true
	printf '\nLog aplikasi dan Caddy tidak ditampilkan di sini, karena log GitHub Actions terbuka untuk umum. Lihat log itu di server dengan:\n  %s logs --tail 100 app\n  docker logs --tail 100 caddy-bersama\n' \
		"$(perintah_compose)" >&2
	printf '\n✗ Deploy %s gagal. Data tidak dihapus. Untuk kembali ke versi sebelumnya, jalankan:\n  bash %s/deploy/deploy.sh %s\n' \
		"${DEPLOY_COMMIT_DIAMBIL:-}" "$REPO" "${DEPLOY_COMMIT_SEBELUMNYA:-<commit sebelumnya>}" >&2
}

# Kode jawaban dan alamat tujuan pengalihan untuk satu alamat, lewat Caddy bersama di server ini sendiri.
jawaban_pengalihan() {
	local host=$1 port=$2 alamat=$3
	curl --silent --show-error --output /dev/null --max-time 10 \
		--write-out '%{http_code} %{redirect_url}' \
		--resolve "$host:$port:127.0.0.1" "$alamat"
}

# Memastikan alamat dialihkan permanen ke tujuan. Dicoba berulang, karena pada deploy pertama Caddy butuh waktu
# untuk mengambil sertifikat www.
cek_pengalihan() {
	local host=$1 port=$2 alamat=$3 tujuan=$4 i hasil=""
	for ((i = 1; ; i++)); do
		hasil="$(jawaban_pengalihan "$host" "$port" "$alamat" 2>/dev/null)" || hasil="tidak terbuka"
		case "$hasil" in
		"301 $tujuan" | "308 $tujuan") break ;;
		esac
		((i < PERCOBAAN_CEK_HTTPS)) ||
			gagal "$alamat tidak dialihkan permanen ke $tujuan (jawaban: $hasil). Periksa deploy/situs.caddy dan log Caddy di server dengan perintah di bawah. Bila ini deploy pertama, pastikan juga www.$DOMAIN menunjuk ke server ini."
		sleep 5
	done
	echo "  $alamat dialihkan ke $tujuan."
}

cek_kesehatan() {
	local alamat i
	alamat="$(docker compose exec -T app printenv BETTER_AUTH_URL)" ||
		gagal "BETTER_AUTH_URL tidak bisa dibaca dari layanan app, karena layanan itu tidak berjalan atau variabelnya belum diisi. Lihat keadaan layanan dan perintah melihat log di bawah, perbaiki penyebabnya, lalu jalankan ulang deploy."
	[[ "$alamat" == "https://$DOMAIN" ]] ||
		gagal "BETTER_AUTH_URL di $BERKAS_ENV bernilai \"$alamat\", padahal harus https://$DOMAIN, tanpa garis miring di akhir. Perbaiki BETTER_AUTH_URL, lalu jalankan ulang deploy."

	for ((i = 1; ; i++)); do
		if curl --fail --silent --show-error --output /dev/null --max-time 10 \
			--resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/"; then
			break
		fi
		((i < PERCOBAAN_CEK_HTTPS)) ||
			gagal "https://$DOMAIN/ belum terbuka setelah $PERCOBAAN_CEK_HTTPS percobaan. Bila ini deploy pertama, pastikan domain menunjuk ke server ini dan port 80 serta 443 terbuka. Lihat log Caddy di server dengan perintah di bawah."
		sleep 5
	done
	echo "  https://$DOMAIN/ terbuka."

	cek_pengalihan "$DOMAIN" 80 "http://$DOMAIN/program" "https://$DOMAIN/program"
	cek_pengalihan "www.$DOMAIN" 443 "https://www.$DOMAIN/program" "https://$DOMAIN/program"
}

# Menyalakan Caddy bersama bila belum berjalan, lalu memuat ulang pengaturannya supaya deploy/situs.caddy dari
# commit baru terpakai. Variabel COMPOSE_* milik proyek ini tidak diteruskan, karena Caddy bersama punya berkas
# compose sendiri. Bila situs.caddy salah, reload ditolak dan Caddy tetap memakai pengaturan lama, jadi situs
# proyek lain tetap terbuka.
nyalakan_caddy_bersama() {
	env -u COMPOSE_FILE -u COMPOSE_ENV_FILES \
		docker compose --project-directory "$CADDY_BERSAMA" --file "$CADDY_BERSAMA/compose.yml" up --detach --wait ||
		gagal "Caddy bersama di $CADDY_BERSAMA tidak bisa dinyalakan. Lihat log-nya di server dengan perintah di bawah, perbaiki penyebabnya, lalu jalankan ulang deploy."
	docker exec caddy-bersama test -r /proyek/lpk-fujisaki/situs.caddy ||
		gagal "Caddy bersama belum membaca folder deploy/ repo ini. Tambahkan baris volume $REPO/deploy:/proyek/lpk-fujisaki:ro di $CADDY_BERSAMA/compose.yml, buat ulang Caddy bersama (docs/DEPLOY.md), lalu jalankan ulang deploy."
	docker exec caddy-bersama caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile ||
		gagal "Pengaturan Caddy bersama tidak bisa dimuat ulang, jadi Caddy tetap memakai pengaturan lama. Periksa deploy/situs.caddy, lalu jalankan ulang deploy."
}

pasang() {
	local commit=$1
	cd "$REPO"
	[[ -r "$BERKAS_ENV" ]] ||
		gagal "Berkas env produksi $BERKAS_ENV tidak ada atau tidak terbaca. Buat berkas itu mengikuti docs/DEPLOY.md, lalu jalankan ulang deploy."
	command -v curl >/dev/null ||
		gagal "Perintah curl tidak ada di server, padahal dipakai untuk cek kesehatan. Minta pemilik server memasang curl, lalu jalankan ulang deploy."
	docker network inspect proxy >/dev/null 2>&1 ||
		gagal "Jaringan Docker proxy belum ada di server. Siapkan Caddy bersama mengikuti docs/DEPLOY.md, lalu jalankan ulang deploy."
	[[ -r "$CADDY_BERSAMA/compose.yml" ]] ||
		gagal "Caddy bersama belum disiapkan: $CADDY_BERSAMA/compose.yml tidak ada. Siapkan mengikuti docs/DEPLOY.md, lalu jalankan ulang deploy."
	trap '(($? == 0)) || tampilkan_keadaan' EXIT

	langkah "2/5 Build image aplikasi"
	docker compose pull --quiet --ignore-buildable
	docker compose build --pull app

	langkah "3/5 Migrasi database"
	docker compose up --detach --wait postgres
	# Galat migrasi bisa memuat isi baris database, jadi keluarannya tidak dicetak ke log Actions.
	docker compose run --rm --no-deps app node_modules/.bin/drizzle-kit migrate >/dev/null 2>&1 ||
		gagal "Migrasi database gagal. Galatnya tidak ditampilkan di sini, karena log GitHub Actions terbuka untuk umum dan galat database bisa memuat data calon peserta. Lihat galatnya dengan menjalankan migrasi di server: $(perintah_compose) run --rm --no-deps app node_modules/.bin/drizzle-kit migrate"
	echo "  Migrasi selesai."

	langkah "4/5 Menyalakan ulang aplikasi"
	docker compose up --detach --wait --wait-timeout 300 --remove-orphans
	# Skrip cadangan dari commit baru dipakai tanpa membuat ulang container-nya.
	docker compose restart cadangan
	# deploy/situs.caddy dari commit baru terbaca saat Caddy bersama dimuat ulang.
	nyalakan_caddy_bersama

	langkah "5/5 Cek kesehatan"
	cek_kesehatan

	# Image aplikasi lama yang sudah tidak dipakai.
	docker image prune --force >/dev/null
	printf '\n✓ Deploy %s selesai.\n' "$commit"
}

utama() {
	local commit="${1:-}"
	[[ "$commit" =~ ^[0-9a-f]{7,40}$ ]] ||
		gagal "Commit belum diisi atau tidak sah. Jalankan \`bash $REPO/deploy/deploy.sh <commit>\`, dengan <commit> berupa hash commit di main, misalnya hasil \`git -C $REPO rev-parse origin/main\` setelah \`git -C $REPO fetch origin\`."
	if [[ "${DEPLOY_COMMIT_DIAMBIL:-}" == "$commit" ]]; then
		pasang "$commit"
	else
		ambil_commit "$commit"
	fi
}

utama "$@"; exit
