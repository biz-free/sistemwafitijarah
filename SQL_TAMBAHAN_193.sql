-- ============================================================
-- SQL TAMBAHAN 193: Bayaran hutang consignment — halang lulus jika jualan belum disahkan
--                   + kad Telegram papar "Baki hutang lepas bayar"
-- Kes T0985240 (AR Rayyan Freshmart): bayaran RM248 diluluskan ketika jualan consignment
-- belum disahkan; pekerja kemudian sahkan semua dipulangkan (invois RM0) -> RM248 tiada invois.
-- TIADA data sedia ada diubah. Boleh dilaksana semula.
--
--  A. Lajur permohonan_bayaran_hutang.benarkan_belum_sah (default false).
--  B. Pencetus BEFORE UPDATE: tukar status 'menunggu' -> 'disahkan' DITOLAK jika kedai ada
--     invois consignment berstatus hutang yg jualan_disahkan belum TRUE, kecuali
--     benarkan_belum_sah = true. Meliputi laluan web (putuskan_bayaran_hutang) DAN Telegram
--     (telegram_putuskan) — ralat dipapar kepada pemilik (Telegram: "❌ mesej").
--  C. RPC benarkan_lulus_consignment(p_id): pemilik beri kebenaran kedua utk 1 permohonan.
--  D. notify_pemilik_kelulusan(): tambah baris "💰 Baki hutang lepas bayar" pada kad
--     (ubah suai definisi LIVE; gagal & rollback jika corak tidak dijumpai).
-- ============================================================

-- ---------- A ----------
ALTER TABLE public.permohonan_bayaran_hutang
  ADD COLUMN IF NOT EXISTS benarkan_belum_sah boolean NOT NULL DEFAULT false;

-- ---------- B ----------
CREATE OR REPLACE FUNCTION public.halang_lulus_consignment_belum_sah()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_senarai text;
BEGIN
  IF OLD.status = 'menunggu' AND NEW.status = 'disahkan'
     AND NEW.kedai_id IS NOT NULL AND NOT COALESCE(NEW.benarkan_belum_sah, false) THEN
    SELECT string_agg(id, ', ' ORDER BY tarikh_masa) INTO v_senarai
      FROM transaksi
      WHERE kedai_id = NEW.kedai_id AND status = 'hutang'
        AND kaedah_bayaran = 'consignment' AND jualan_disahkan IS NOT TRUE;
    IF v_senarai IS NOT NULL THEN
      RAISE EXCEPTION 'Tidak boleh lulus: jualan consignment belum disahkan pekerja (%). Minta pekerja kemaskini jualan dahulu, atau beri kebenaran kedua (benarkan_lulus_consignment).', v_senarai;
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_halang_lulus_consignment ON public.permohonan_bayaran_hutang;
CREATE TRIGGER trg_halang_lulus_consignment
  BEFORE UPDATE OF status ON public.permohonan_bayaran_hutang
  FOR EACH ROW EXECUTE FUNCTION public.halang_lulus_consignment_belum_sah();

-- ---------- C ----------
CREATE OR REPLACE FUNCTION public.benarkan_lulus_consignment(p_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT is_pemilik() THEN RAISE EXCEPTION 'Hanya pemilik boleh beri kebenaran'; END IF;
  UPDATE permohonan_bayaran_hutang SET benarkan_belum_sah = true
   WHERE id = p_id AND status = 'menunggu';
  IF NOT FOUND THEN RAISE EXCEPTION 'Permohonan tidak dijumpai atau sudah diputuskan'; END IF;
END;
$function$;
REVOKE ALL ON FUNCTION public.benarkan_lulus_consignment(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benarkan_lulus_consignment(text) TO authenticated;

-- ---------- D ----------
DO $$
DECLARE v_def text; v_baru text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO v_def
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'notify_pemilik_kelulusan';
  v_baru := replace(v_def,
    E'    EXCEPTION WHEN others THEN\n      RAISE WARNING ''[notify_pemilik_kelulusan] butiran tambahan',
    E'      IF NEW.kedai_id IS NOT NULL THEN\n'
    || E'        v_butiran := v_butiran || E''\\n💰 Baki hutang lepas bayar: RM'' || to_char(GREATEST(COALESCE((SELECT sum(jumlah - jumlah_dibayar) FROM transaksi WHERE kedai_id = NEW.kedai_id AND status = ''hutang''), 0) - NEW.jumlah, 0), ''FM999990.00'') || '' (dikira ketika permohonan)'';\n'
    || E'      END IF;\n'
    || E'    EXCEPTION WHEN others THEN\n      RAISE WARNING ''[notify_pemilik_kelulusan] butiran tambahan');
  IF v_baru = v_def THEN
    RAISE EXCEPTION 'notify_pemilik_kelulusan: corak EXCEPTION tidak dijumpai';
  END IF;
  EXECUTE v_baru;
END $$;

-- Pengesahan (SELECT sahaja) selepas dilaksana:
--   select tgname from pg_trigger where tgname='trg_halang_lulus_consignment';
--   select position('Baki hutang lepas bayar' in pg_get_functiondef('public.notify_pemilik_kelulusan'::regproc));
