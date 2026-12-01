-- Contoh email kantor ikut domain lembaga lpkfujisaki.my.id (OD-05, PRD §5.3 ▶ Keputusan 2026-11-30, issue T21).
-- Email kantor isi awal dari 0007_isi_awal_kontak.sql diganti menjadi info@lpkfujisaki.my.id [CONTOH], hanya bila
-- nilainya masih contoh lama. Email kantor yang sudah diubah pegawai lewat panel Kontak tidak tersentuh.
UPDATE "kontak" SET "email" = 'info@lpkfujisaki.my.id' WHERE "id" = 1 AND "email" = 'info@lpkfujisaki.com';
