-- ============================================================
-- SQL TAMBAHAN 198: Longgarkan sekatan Lulus bayaran hutang consignment (ganti syarat SQL 193)
-- Kes T1979339 (Agrobazaar Mama Q): Nadia hantar resit bayaran dahulu, KEMUDIAN kemaskini
-- jualan (items_terjual diisi, separa -> jualan_disahkan masih false). Butang Lulus tetap
-- disekat. Syarat baharu: sekat HANYA jika pekerja belum langsung kemaskini jualan
-- (items_terjual DAN items_pulang kosong). Jika sudah ada kemaskini (walau separa, walau
-- dibuat selepas resit dihantar) -> Lulus dibenarkan.
-- TIADA data diubah. Boleh dilaksana semula.
--  A. halang_lulus_consignment_belum_sah(): syarat baharu.
--  B. notify_pemilik_kelulusan(): amaran kad Telegram guna syarat sama.
-- ============================================================

-- ---------- A ----------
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
        AND kaedah_bayaran = 'consignment' AND jualan_disahkan IS NOT TRUE
        AND COALESCE(jsonb_array_length(items_terjual), 0) = 0
        AND COALESCE(jsonb_array_length(items_pulang), 0) = 0;
    IF v_senarai IS NOT NULL THEN
      RAISE EXCEPTION 'Tidak boleh lulus: pekerja belum langsung kemaskini jualan consignment (%). Minta pekerja kemaskini jualan dahulu, atau beri kebenaran kedua (benarkan_lulus_consignment).', v_senarai;
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

-- ---------- B ----------
DO $$
DECLARE v_def text; v_baru text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO v_def
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'notify_pemilik_kelulusan';
  v_baru := replace(v_def,
    E'AND kaedah_bayaran = ''consignment'' AND jualan_disahkan IS NOT TRUE;',
    E'AND kaedah_bayaran = ''consignment'' AND jualan_disahkan IS NOT TRUE\n            AND COALESCE(jsonb_array_length(items_terjual), 0) = 0 AND COALESCE(jsonb_array_length(items_pulang), 0) = 0;');
  IF v_baru = v_def THEN
    RAISE EXCEPTION 'notify_pemilik_kelulusan: corak amaran tidak dijumpai';
  END IF;
  EXECUTE v_baru;
END $$;

-- Pengesahan (SELECT sahaja):
--   select prosrc like '%jsonb_array_length%' from pg_proc where proname='halang_lulus_consignment_belum_sah';
