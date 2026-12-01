#!/usr/bin/env bash
# Cadangan harian database (PRD §12.7). Dijalankan layanan cadangan di compose.prod.yml, di dalam image postgres
# yang memuat pg_dump. Koneksi ke database dibaca pg_dump dari PGHOST, PGUSER, PGPASSWORD, dan PGDATABASE. Jam
# dan tanggal memakai WIB, karena compose.prod.yml mengisi TZ=Asia/Jakarta (keputusan 2026-11-30).
#
# Setiap menit skrip ini memeriksa dua hal:
#   1. Cadangan yang tanggalnya sudah 14 hari atau lebih sebelum hari ini dihapus. Cadangan bertanggal 01-11-2026
#      masih ada pada 14-11-2026, dan dihapus pada 15-11-2026 (contoh PRD §12.7).
#   2. Mulai pukul 02.00 WIB, bila cadangan bertanggal hari ini belum ada, pg_dump membuat satu cadangan. Jadi
#      cadangan dibuat setiap hari pukul 02.00 WIB. Bila server atau layanan ini mati pukul 02.00, cadangan hari
#      itu dibuat begitu layanan menyala lagi.
# Cara memulihkannya ada di deploy/pulihkan.sh dan docs/DEPLOY.md.
set -uo pipefail
shopt -s nullglob

FOLDER=/cadangan
JAM_CADANGAN=2
SIMPAN_HARI=14
JEDA_PERIKSA_DETIK=60

# Nama berkas cadangan, misalnya lpk-fujisaki-2026-11-16-020004.dump. Urutan nama sama dengan urutan waktu.
AWALAN=lpk-fujisaki-

# Menghapus cadangan yang tanggalnya lebih awal dari batas, yaitu hari ini dikurangi (SIMPAN_HARI - 1) hari.
hapus_cadangan_lama() {
	local hari_ini=$1 batas berkas nama tanggal
	batas="$(date -d "$hari_ini -$((SIMPAN_HARI - 1)) days" +%Y-%m-%d)"
	for berkas in "$FOLDER/$AWALAN"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-*.dump; do
		nama="${berkas##*/}"
		tanggal="${nama:${#AWALAN}:10}"
		if [[ "$tanggal" < "$batas" ]]; then
			rm -f -- "$berkas"
			echo "Cadangan lama dihapus: $nama (lebih dari $SIMPAN_HARI hari)."
		fi
	done
}

# Membuat satu cadangan database. Berkas ditulis dengan nama sementara dan baru diberi nama akhir setelah isinya
# terbaca utuh, jadi cadangan yang gagal di tengah jalan tidak pernah terhitung sebagai cadangan.
buat_cadangan() {
	local nama sementara
	nama="$AWALAN$1.dump"
	sementara="$FOLDER/.$nama.sementara"
	if pg_dump --format=custom --file="$sementara" &&
		pg_restore --list "$sementara" >/dev/null &&
		mv -- "$sementara" "$FOLDER/$nama"; then
		echo "Cadangan dibuat: $nama"
	else
		rm -f -- "$sementara"
		echo "Cadangan gagal dibuat; lihat galat di atas. Pemeriksaan berikutnya mencoba lagi dalam ${JEDA_PERIKSA_DETIK} detik." >&2
		return 1
	fi
}

periksa() {
	local waktu tanggal jam
	waktu="$(date +%Y-%m-%d-%H%M%S)"
	tanggal="${waktu:0:10}"
	jam=$((10#${waktu:11:2}))
	hapus_cadangan_lama "$tanggal"
	local hari_ini=("$FOLDER/$AWALAN$tanggal-"*.dump)
	if ((jam >= JAM_CADANGAN && ${#hari_ini[@]} == 0)); then
		buat_cadangan "$waktu" || return 0
	fi
}

# Saat berkas ini dimuat dengan `source`, misalnya untuk mencoba fungsinya, perulangan di bawah tidak dijalankan.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

mkdir -p "$FOLDER"
# Sisa cadangan yang terputus, misalnya karena layanan dihentikan saat pg_dump berjalan.
rm -f -- "$FOLDER"/.*.sementara
echo "Layanan cadangan berjalan: cadangan database setiap hari pukul 0${JAM_CADANGAN}.00 WIB di ${FOLDER}, masing-masing disimpan ${SIMPAN_HARI} hari."
while true; do
	periksa
	sleep "$JEDA_PERIKSA_DETIK"
done
