-- ============================================================
-- SQL TAMBAHAN 172: Cash baucar harian ikut tarikh_diterima (bukan tarikh rekod dicipta)
-- Punca (28 Okt 2026, baucar PV-2026-0156 Nadia): 2 kutipan hutang tunai RM24 (tarikh_diterima = 28 Okt)
-- diluluskan lewat malam; created_at ialah 29 Okt 07:29 MYT, jadi formula lama (created_at MYT) memasukkannya
-- ke hari 29 Okt, bukan 28 Okt -> cash baucar 28 Okt kurang RM48.
-- Pembetulan: guna permohonan_bayaran_hutang.tarikh_diterima (NOT NULL, ditambah SQL 166, data lama = tarikh created_at MYT
-- jadi tiada perubahan pada rekod lama) dalam cipta_baucar_harian, segarkan_cash_baucar_draf, kira_cash_dipegang_pekerja.
-- Trigger kini juga aktif pada INSERT (lulus terus oleh pemilik) dan bila tarikh_diterima diubah.
-- ============================================================

-- 1) cipta_baucar_harian: hanya klausa tarikh bayaran hutang berubah
DO $do$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('public.cipta_baucar_harian(uuid,date,double precision,jsonb)'::regprocedure);
  IF position($$AND (p.created_at AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh$$ in d) = 0 THEN
    RAISE EXCEPTION 'Klausa cipta_baucar_harian tidak dijumpai (mungkin sudah dipatch)';
  END IF;
  d := replace(d, $$AND (p.created_at AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh$$, $$AND p.tarikh_diterima = v_tarikh$$);
  EXECUTE d;
END
$do$;

-- 2) segarkan_cash_baucar_draf
CREATE OR REPLACE FUNCTION public.segarkan_cash_baucar_draf(p_pekerja_id uuid, p_tarikh date)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_cash double precision;
BEGIN
  IF p_pekerja_id IS NULL OR p_tarikh IS NULL THEN RETURN; END IF;

  SELECT COALESCE((SELECT SUM(t.jumlah) FROM transaksi t
                    WHERE t.created_by = p_pekerja_id::text
                      AND (t.tarikh_masa AT TIME ZONE 'Asia/Kuala_Lumpur')::date = p_tarikh
                      AND t.kaedah_bayaran = 'tunai' AND t.status = 'selesai'), 0)
       + COALESCE((SELECT SUM(p.jumlah) FROM permohonan_bayaran_hutang p
                    WHERE p.pekerja_id = p_pekerja_id AND p.kaedah_bayaran = 'tunai' AND p.status = 'disahkan'
                      AND p.tarikh_diterima = p_tarikh), 0)
    INTO v_cash;

  UPDATE baucar_bayaran
     SET cash_ditangan = v_cash, baki = jumlah - v_cash
   WHERE pekerja_id = p_pekerja_id AND kategori = 'upah_harian' AND tarikh = p_tarikh
     AND status = 'draf'
     AND (cash_ditangan IS DISTINCT FROM v_cash);
END;
$function$;
REVOKE ALL ON FUNCTION public.segarkan_cash_baucar_draf(uuid, date) FROM PUBLIC, anon, authenticated;

-- 3) kira_cash_dipegang_pekerja
CREATE OR REPLACE FUNCTION public.kira_cash_dipegang_pekerja(p_pekerja_id uuid)
RETURNS double precision
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  WITH semua_cash AS (
    SELECT (tarikh_masa AT TIME ZONE 'Asia/Kuala_Lumpur')::date AS tarikh, jumlah
    FROM transaksi
    WHERE created_by = p_pekerja_id::text AND kaedah_bayaran = 'tunai' AND status = 'selesai'
    UNION ALL
    SELECT tarikh_diterima AS tarikh, jumlah
    FROM permohonan_bayaran_hutang
    WHERE pekerja_id = p_pekerja_id AND kaedah_bayaran = 'tunai' AND status = 'disahkan'
  ),
  cash_harian AS (
    SELECT tarikh, SUM(jumlah) AS cash_hari FROM semua_cash GROUP BY 1
  ),
  belum_diselesai AS (
    SELECT COALESCE(SUM(GREATEST(0, ch.cash_hari - COALESCE(bh.jumlah, 0))), 0) AS jumlah
    FROM cash_harian ch
    LEFT JOIN baucar_bayaran bh ON bh.pekerja_id = p_pekerja_id AND bh.kategori = 'upah_harian'
      AND bh.tarikh = ch.tarikh AND bh.status <> 'dibatalkan'
  ),
  diserahkan AS (
    SELECT COALESCE(SUM(jumlah), 0) AS jumlah FROM serahan_cash
    WHERE pekerja_id = p_pekerja_id AND status <> 'ditolak'
  )
  SELECT (SELECT jumlah FROM belum_diselesai) - (SELECT jumlah FROM diserahkan);
$function$;

-- 4) Trigger: INSERT + UPDATE (termasuk tarikh_diterima); segarkan tarikh baharu dan lama
CREATE OR REPLACE FUNCTION public.trg_segarkan_baucar_selepas_bayaran_hutang()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  BEGIN
    PERFORM segarkan_cash_baucar_draf(NEW.pekerja_id, NEW.tarikh_diterima);
    IF TG_OP = 'UPDATE' AND (OLD.pekerja_id IS DISTINCT FROM NEW.pekerja_id OR OLD.tarikh_diterima IS DISTINCT FROM NEW.tarikh_diterima) THEN
      PERFORM segarkan_cash_baucar_draf(OLD.pekerja_id, OLD.tarikh_diterima);
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING '[segarkan_baucar_draf] gagal utk %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_segarkan_baucar_bayaran_hutang ON public.permohonan_bayaran_hutang;
CREATE TRIGGER trg_segarkan_baucar_bayaran_hutang
  AFTER UPDATE OF status, kaedah_bayaran, pekerja_id, jumlah, tarikh_diterima ON public.permohonan_bayaran_hutang
  FOR EACH ROW
  WHEN (OLD.status = 'disahkan' OR NEW.status = 'disahkan')
  EXECUTE FUNCTION public.trg_segarkan_baucar_selepas_bayaran_hutang();

DROP TRIGGER IF EXISTS trg_segarkan_baucar_bayaran_hutang_ins ON public.permohonan_bayaran_hutang;
CREATE TRIGGER trg_segarkan_baucar_bayaran_hutang_ins
  AFTER INSERT ON public.permohonan_bayaran_hutang
  FOR EACH ROW
  WHEN (NEW.status = 'disahkan')
  EXECUTE FUNCTION public.trg_segarkan_baucar_selepas_bayaran_hutang();
