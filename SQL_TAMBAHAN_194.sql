-- ═══════════════════════════════════════════════════════════
-- SQL 194 — Pelarasan KREDIT RM9 untuk Nadia (upah consignment tertinggal)
-- STATUS: BELUM DIJALANKAN — tunggu kelulusan Amirul.
--
-- PUNCA: upah consignment disahkan SELEPAS baucar harian diluluskan, jadi tak
-- masuk baucar (cipta_baucar_harian hanya kemas kini baucar berstatus 'draf').
--   JMJ Pulai   T5192784 (26 Nov) 6 beg   x RM1 = RM6 -> tertinggal drpd PV-2026-0168
--   Sobri       T1224512 (29 Nov) 3 papan x RM1 = RM3 -> tertinggal drpd PV-2026-0170
--
-- KAEDAH: ikut duluan 22 Nov 2026 (5 baris "Tambah upah (kredit)"): jumlah_upah
-- NEGATIF. cipta_baucar_harian buat v_upah := v_upah - SUM(jumlah_total), jadi nilai
-- negatif = TAMBAH upah pada baucar harian Nadia SETERUSNYA. Baucar lama tak disentuh.
-- ═══════════════════════════════════════════════════════════

-- LANGKAH 1 (SELECT semak, selamat dijalankan sendiri):
-- SELECT t.id, k.nama, t.items_terjual FROM transaksi t JOIN kedai k ON k.id=t.kedai_id
--  WHERE t.id IN ('T5192784','T1224512');
-- SELECT * FROM pelarasan_kos_pekerja WHERE transaksi_id IN ('T5192784','T1224512'); -- mesti 0 baris

-- LANGKAH 2 (INSERT — jalankan SELEPAS Amirul lulus; hanya jika langkah 1 betul)
INSERT INTO pelarasan_kos_pekerja (id, pekerja_id, transaksi_id, kedai_nama, sebab, jumlah_upah, jumlah_minyak, tarikh_asal)
SELECT gen_random_uuid()::text,
       '35ded3aa-005a-438b-8da4-8d224913338c'::uuid,
       v.trx, v.kedai,
       'Tambah upah (kredit): upah consignment disahkan selepas baucar diluluskan — ' || v.trx || ' RM' || (-v.upah),
       v.upah, 0, v.tarikh::date
FROM (VALUES
  ('T5192784', 'JMJ MAJU Pulai',              -6, '2026-11-26'),
  ('T1224512', 'Kedai Runcit Sobri Semeling', -3, '2026-11-29')
) AS v(trx, kedai, upah, tarikh)
WHERE NOT EXISTS (SELECT 1 FROM pelarasan_kos_pekerja p WHERE p.transaksi_id = v.trx);

-- LANGKAH 3 (semak): jumlah_total mesti -6 dan -3, status belum_diselaraskan
-- SELECT transaksi_id, jumlah_upah, jumlah_total, status FROM pelarasan_kos_pekerja
--  WHERE transaksi_id IN ('T5192784','T1224512');
-- Baucar harian Nadia SETERUSNYA (bukan PV-0171 yg dah lulus) akan naik RM9.
