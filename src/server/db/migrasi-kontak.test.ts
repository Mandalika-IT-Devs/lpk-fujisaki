import { readFile } from "node:fs/promises";
import { config } from "dotenv";
import { sql } from "drizzle-orm";
import { afterAll, describe, expect, it } from "vitest";

// Test integrasi migrasi data contoh email kantor (issue T21, OD-05, PRD §5.3 ▶ Keputusan 2026-11-30).
// Sama seperti test integrasi lain, test ini memakai database test dari .env.ci (app_test). Migrasi kontak dijalankan
// di skema sementara di dalam transaksi yang selalu dibatalkan, jadi tabel kontak asli dan test lain tidak tersentuh.
config({ path: ".env.ci", override: true, quiet: true });
const { db, tutupDatabase } = await import(".");

afterAll(async () => {
  await tutupDatabase();
});

class Batalkan extends Error {}

const bacaMigrasi = (nama: string) => readFile(`drizzle/${nama}`, "utf8");

/**
 * Menjalankan migrasi tabel kontak dan isi awalnya (0006, 0007) di skema sementara, lalu `sebelumMigrasiBaru`,
 * lalu migrasi contoh email kantor (0013). Mengembalikan email kantor sesudahnya. Semua perubahan dibatalkan.
 */
async function emailSesudahMigrasi(
  sebelumMigrasiBaru: string | undefined,
): Promise<string> {
  const migrasi = await Promise.all(
    [
      "0006_kontak.sql",
      "0007_isi_awal_kontak.sql",
      "0013_contoh_email_kontak.sql",
    ].map(bacaMigrasi),
  );
  let email = "";
  await db
    .transaction(async (tx) => {
      const [{ nama }] = await tx.execute<{ nama: string }>(
        sql`select current_database() as nama`,
      );
      if (!nama.endsWith("_test")) {
        throw new Error(
          `Test integrasi hanya boleh memakai database test, bukan "${nama}". Periksa DATABASE_URL di .env.ci.`,
        );
      }
      await tx.execute(sql`create schema uji_migrasi_kontak`);
      await tx.execute(sql`set local search_path to uji_migrasi_kontak`);
      await tx.execute(sql.raw(migrasi[0]));
      await tx.execute(sql.raw(migrasi[1]));
      if (sebelumMigrasiBaru) await tx.execute(sql.raw(sebelumMigrasiBaru));
      await tx.execute(sql.raw(migrasi[2]));
      const [baris] = await tx.execute<{ email: string }>(
        sql`select email from kontak where id = 1`,
      );
      email = baris.email;
      throw new Batalkan();
    })
    .catch((galat: unknown) => {
      if (!(galat instanceof Batalkan)) throw galat;
    });
  return email;
}

describe("migrasi 0013_contoh_email_kontak", () => {
  it("mengganti email kantor contoh lama dengan info@lpkfujisaki.my.id [CONTOH] OD-05", async () => {
    expect(await emailSesudahMigrasi(undefined)).toBe("info@lpkfujisaki.my.id");
  });

  it("tidak mengubah email kantor yang sudah diubah pegawai", async () => {
    expect(
      await emailSesudahMigrasi(
        "update kontak set email = 'kantor@contoh.test' where id = 1",
      ),
    ).toBe("kantor@contoh.test");
  });
});
