#!/usr/bin/env bash
# Memulihkan database dari cadangan harian (PRD §12.7, docs/DEPLOY.md bagian Pemulihan, UAT-L4). Dijalankan di
# server dengan nama berkas cadangan:
#
#   bash /opt/lpk-fujisaki/repo/deploy/pulihkan.sh <nama berkas cadangan>
#
# Isi database diganti seluruhnya:
#   1. aplikasi dan layanan cadangan dihentikan;
#   2. database dihapus, lalu dibuat ulang kosong;
#   3. isi cadangan dimuat dengan pg_restore;
#   4. migrasi dari commit yang terpasang dijalankan, karena cadangan bisa berasal dari versi yang lebih lama;
#   5. aplikasi dan layanan cadangan dinyalakan lagi.
# Foto galeri tidak ada di cadangan database dan tidak disentuh. Berkas env produksi dibaca dari BERKAS_ENV, sama
# seperti deploy/deploy.sh.
set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BERKAS_ENV="${BERKAS_ENV:-/opt/lpk-fujisaki/produksi.env}"
export COMPOSE_FILE="${COMPOSE_FILE:-$REPO/compose.prod.yml}"
export COMPOSE_ENV_FILES="$BERKAS_ENV"

# Nomor langkah yang sedang berjalan, dipakai pesan kegagalan.
tahap=0

langkah() {
	tahap="${1%%/*}"
	printf '\n▶ %s\n' "$*"
}

gagal() {
	printf '\n✗ %s\n' "$*" >&2
	exit 1
}

nama="${1:-}"
[[ "$nama" =~ ^lpk-fujisaki-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}\.dump$ ]] ||
	gagal "Nama berkas cadangan belum diisi atau tidak sah. Lihat daftar cadangan dengan \`docker compose exec cadangan ls -l /cadangan\` (docs/DEPLOY.md), lalu jalankan \`bash $REPO/deploy/pulihkan.sh <nama berkas>\`, misalnya lpk-fujisaki-2026-11-15-020004.dump."
[[ -r "$BERKAS_ENV" ]] ||
	gagal "Berkas env produksi $BERKAS_ENV tidak ada atau tidak terbaca. Buat berkas itu mengikuti docs/DEPLOY.md, lalu jalankan ulang perintah ini."
cd "$REPO"

# Masukan dari terminal disimpan untuk pertanyaan konfirmasi, jadi perintah sebelumnya tidak boleh membacanya.
docker compose up --detach --wait postgres cadangan </dev/null
docker compose exec -T cadangan test -f "/cadangan/$nama" </dev/null ||
	gagal "Cadangan $nama tidak ada di volume cadangan. Lihat daftar cadangan dengan \`docker compose exec cadangan ls -l /cadangan\`, lalu jalankan ulang dengan nama yang ada."
# Cadangan yang rusak, misalnya salinan yang terpotong saat dikirim ke server, ditolak sebelum apa pun diubah.
docker compose exec -T cadangan pg_restore --list "/cadangan/$nama" >/dev/null </dev/null ||
	gagal "Cadangan $nama rusak atau tidak terbaca (galat di atas). Database belum diubah. Pilih cadangan lain dengan \`docker compose exec cadangan ls -l /cadangan\`, lalu jalankan ulang."

printf 'Isi database akan DIGANTI seluruhnya dengan cadangan %s.\n' "$nama"
printf 'Akun, pendaftaran, dan perubahan yang dibuat setelah cadangan itu akan hilang. Foto galeri tidak disentuh.\n'
jawaban=""
read -r -p 'Ketik PULIHKAN untuk melanjutkan: ' jawaban || true
[[ "$jawaban" == "PULIHKAN" ]] || gagal "Dibatalkan, database tidak diubah. Untuk memulihkan, jalankan ulang perintah ini lalu ketik PULIHKAN."

perintah_compose="cd $REPO && COMPOSE_FILE=$COMPOSE_FILE COMPOSE_ENV_FILES=$BERKAS_ENV docker compose"

# Dipanggil lewat trap EXIT bila salah satu langkah di bawah gagal: menyebut keadaan situs dan langkah berikutnya.
# shellcheck disable=SC2317
pemulihan_gagal() {
	printf '\n✗ Pemulihan gagal di langkah %s/5; galatnya ada di atas.\n' "$tahap" >&2
	case "$tahap" in
	1)
		printf 'Database belum diubah. Nyalakan lagi aplikasi dan layanan cadangan dengan:\n  %s up --detach --wait app cadangan\nlalu ulangi pemulihan bila masih diperlukan.\n' \
			"$perintah_compose" >&2
		;;
	2 | 3 | 4)
		printf 'Aplikasi dan layanan cadangan masih berhenti, dan isi database mungkin kosong atau belum lengkap. Ulangi pemulihan dengan cadangan yang sama, atau dengan cadangan lain bila galatnya sama:\n  bash %s/deploy/pulihkan.sh <nama berkas cadangan>\n' \
			"$REPO" >&2
		;;
	5)
		printf 'Isi database sudah dipulihkan, tetapi aplikasi belum sehat. Lihat lognya dengan:\n  %s logs --tail 100 app\nperbaiki penyebabnya, lalu nyalakan lagi dengan:\n  %s up --detach --wait app cadangan\n' \
			"$perintah_compose" "$perintah_compose" >&2
		;;
	esac
}
trap '(($? == 0)) || pemulihan_gagal' EXIT

langkah "1/5 Menghentikan aplikasi dan layanan cadangan"
docker compose stop app cadangan

langkah "2/5 Membuat ulang database kosong"
docker compose run --rm --no-deps -T cadangan \
	bash -c 'dropdb --force --if-exists "$PGDATABASE" && createdb "$PGDATABASE"'

langkah "3/5 Memuat isi cadangan $nama"
docker compose run --rm --no-deps -T cadangan \
	bash -c 'pg_restore --dbname="$PGDATABASE" --no-owner --exit-on-error "/cadangan/$1"' _ "$nama"

langkah "4/5 Migrasi database"
docker compose run --rm --no-deps app node_modules/.bin/drizzle-kit migrate

langkah "5/5 Menyalakan aplikasi dan layanan cadangan"
docker compose up --detach --wait --wait-timeout 300 app cadangan

printf '\n✓ Database dipulihkan dari %s.\n' "$nama"
