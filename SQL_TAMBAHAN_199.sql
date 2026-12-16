-- ═══════════════════════════════════════════════════════════
-- SQL TAMBAHAN 199: Pekerja MINTA stok daripada pekerja lain (arah terbalik SQL 190).
-- STATUS: DRAF — BELUM DIJALANKAN. Jalankan hanya selepas Amirul lulus.
-- Bergantung pada SQL 176 + 190 (SUDAH dijalankan).
--
-- Kes guna: pekerja B sepatutnya pindah stok kepada pekerja A tetapi terlupa.
-- Aliran:
--  1. A (peminta) hantar minta_tarik_stok(B, produk, qty). Stok B BELUM disentuh.
--  2. B tekan Lulus (putuskan_tarik_stok) -> stok B ditolak, stok A bertambah serta-merta,
--     dua log pindah_keluar (B) + pindah_masuk (A) 'disahkan' direkod seperti pindahan biasa
--     (sebab='minta_tarik') — pengiraan baki/sejarah sedia ada kekal betul.
--     B tekan Tolak -> tiada pergerakan stok.
--  3. A boleh batal selagi menunggu. Auto-batal 3 hari. Pemilik boleh batal.
--  4. Setiap permintaan & keputusan dimaklumkan ke kumpulan WhatsApp Team Sales
--     (private.pemakluman_kelulusan, sama seperti SQL 190).
-- Tiada perubahan pada serahan_produk/jenis sedia ada. 1 jadual baharu.
-- ═══════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.permintaan_pindah (
  id text PRIMARY KEY,
  peminta_id uuid NOT NULL REFERENCES auth.users(id),   -- A: yang mahu terima stok
  pemegang_id uuid NOT NULL REFERENCES auth.users(id),  -- B: pemegang stok, yang perlu lulus
  stok_id text NOT NULL REFERENCES public.stok(id),
  stok_nama text NOT NULL,
  kuantiti integer NOT NULL CHECK (kuantiti > 0),
  status text NOT NULL DEFAULT 'menunggu' CHECK (status IN ('menunggu','diluluskan','ditolak','dibatal')),
  sebab text,
  created_at timestamptz NOT NULL DEFAULT now(),
  diputuskan_pada timestamptz
);
CREATE INDEX IF NOT EXISTS idx_permintaan_pindah_peminta ON public.permintaan_pindah(peminta_id);
CREATE INDEX IF NOT EXISTS idx_permintaan_pindah_pemegang ON public.permintaan_pindah(pemegang_id);
ALTER TABLE public.permintaan_pindah ENABLE ROW LEVEL SECURITY;
-- Baca sahaja untuk pihak terlibat + pemilik; semua tulis melalui fungsi SECURITY DEFINER.
DROP POLICY IF EXISTS "pihak terlibat lihat permintaan pindah" ON public.permintaan_pindah;
CREATE POLICY "pihak terlibat lihat permintaan pindah" ON public.permintaan_pindah FOR SELECT
  USING (peminta_id = (select auth.uid()) OR pemegang_id = (select auth.uid()) OR (select is_pemilik()));

-- ── A. Peminta hantar permintaan ──
CREATE OR REPLACE FUNCTION public.minta_tarik_stok(p_id text, p_dari uuid, p_stok_id text, p_qty int)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_nama text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Log masuk diperlukan'; END IF;
  IF is_pemilik() THEN RAISE EXCEPTION 'Pemilik guna butang Pindah Stok terus'; END IF;
  IF p_qty IS NULL OR p_qty <= 0 THEN RAISE EXCEPTION 'Kuantiti mesti lebih 0'; END IF;
  IF p_dari = auth.uid() THEN RAISE EXCEPTION 'Tidak boleh minta daripada diri sendiri'; END IF;
  IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = p_dari AND role = 'pekerja' AND status = 'aktif') THEN
    RAISE EXCEPTION 'Pekerja mesti aktif';
  END IF;
  SELECT nama INTO v_nama FROM stok WHERE id = p_stok_id;
  IF v_nama IS NULL THEN RAISE EXCEPTION 'Produk tidak dijumpai'; END IF;
  IF NOT EXISTS (SELECT 1 FROM stok_pekerja WHERE pekerja_id = p_dari AND stok_id = p_stok_id AND kuantiti >= p_qty) THEN
    RAISE EXCEPTION 'Stok bawaan pekerja itu tidak mencukupi';
  END IF;
  IF EXISTS (SELECT 1 FROM permintaan_pindah WHERE peminta_id = auth.uid() AND pemegang_id = p_dari
             AND stok_id = p_stok_id AND status = 'menunggu') THEN
    RAISE EXCEPTION 'Permintaan sama masih menunggu keputusan';
  END IF;
  INSERT INTO permintaan_pindah (id, peminta_id, pemegang_id, stok_id, stok_nama, kuantiti)
  VALUES (p_id, auth.uid(), p_dari, p_stok_id, v_nama, p_qty);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.minta_tarik_stok(text, uuid, text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.minta_tarik_stok(text, uuid, text, int) TO authenticated;

-- ── B. Pemegang stok lulus / tolak ──
CREATE OR REPLACE FUNCTION public.putuskan_tarik_stok(p_id text, p_lulus boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r permintaan_pindah%ROWTYPE; v_keluar text; v_masuk text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Log masuk diperlukan'; END IF;
  SELECT * INTO r FROM permintaan_pindah WHERE id = p_id AND status = 'menunggu' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Permintaan tidak dijumpai atau sudah diputuskan'; END IF;
  IF r.pemegang_id <> auth.uid() THEN RAISE EXCEPTION 'Hanya pemegang stok boleh memutuskan permintaan ini'; END IF;

  IF NOT p_lulus THEN
    UPDATE permintaan_pindah SET status = 'ditolak', sebab = 'ditolak_pemegang', diputuskan_pada = now() WHERE id = p_id;
    RETURN;
  END IF;

  UPDATE stok_pekerja SET kuantiti = kuantiti - r.kuantiti
    WHERE pekerja_id = r.pemegang_id AND stok_id = r.stok_id AND kuantiti >= r.kuantiti;
  IF NOT FOUND THEN RAISE EXCEPTION 'Stok bawaan anda tidak mencukupi'; END IF;
  INSERT INTO stok_pekerja (pekerja_id, stok_id, kuantiti) VALUES (r.peminta_id, r.stok_id, r.kuantiti)
    ON CONFLICT (pekerja_id, stok_id) DO UPDATE SET kuantiti = stok_pekerja.kuantiti + r.kuantiti;

  v_keluar := gen_random_uuid()::text; v_masuk := gen_random_uuid()::text;
  INSERT INTO serahan_produk (id, pekerja_id, rujuk_pekerja_id, stok_id, stok_nama, kuantiti, jenis, status, sebab, dilakukan_oleh, disahkan_oleh, disahkan_pada)
  VALUES (v_keluar, r.pemegang_id, r.peminta_id, r.stok_id, r.stok_nama, r.kuantiti, 'pindah_keluar', 'disahkan', 'minta_tarik', r.peminta_id, auth.uid(), now());
  INSERT INTO serahan_produk (id, pekerja_id, rujuk_pekerja_id, stok_id, stok_nama, kuantiti, jenis, status, sebab, pasangan_id, dilakukan_oleh, disahkan_oleh, disahkan_pada)
  VALUES (v_masuk, r.peminta_id, r.pemegang_id, r.stok_id, r.stok_nama, r.kuantiti, 'pindah_masuk', 'disahkan', 'minta_tarik', v_keluar, r.peminta_id, auth.uid(), now());

  UPDATE permintaan_pindah SET status = 'diluluskan', diputuskan_pada = now() WHERE id = p_id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.putuskan_tarik_stok(text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.putuskan_tarik_stok(text, boolean) TO authenticated;

-- ── C. Batal (peminta atau pemilik) ──
CREATE OR REPLACE FUNCTION public.batal_tarik_stok(p_id text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r permintaan_pindah%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Log masuk diperlukan'; END IF;
  SELECT * INTO r FROM permintaan_pindah WHERE id = p_id AND status = 'menunggu' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Permintaan tidak dijumpai atau sudah diputuskan'; END IF;
  IF r.peminta_id <> auth.uid() AND NOT is_pemilik() THEN RAISE EXCEPTION 'Hanya peminta atau pemilik boleh membatalkan'; END IF;
  UPDATE permintaan_pindah SET status = 'dibatal',
    sebab = CASE WHEN r.peminta_id = auth.uid() THEN 'dibatal_peminta' ELSE 'dibatal_pemilik' END,
    diputuskan_pada = now() WHERE id = p_id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.batal_tarik_stok(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.batal_tarik_stok(text) TO authenticated;

-- ── D. Auto-batal 3 hari (4:05 pagi MYT = 20:05 UTC) ──
CREATE OR REPLACE FUNCTION private.batal_auto_tarik_stok() RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n int;
BEGIN
  UPDATE permintaan_pindah SET status = 'dibatal', sebab = 'dibatal_auto', diputuskan_pada = now()
    WHERE status = 'menunggu' AND created_at < now() - interval '3 days';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;
REVOKE EXECUTE ON FUNCTION private.batal_auto_tarik_stok() FROM PUBLIC, anon, authenticated;
DO $$
BEGIN
  PERFORM cron.unschedule('batal-auto-tarik-stok')
    WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'batal-auto-tarik-stok');
  PERFORM cron.schedule('batal-auto-tarik-stok', '5 20 * * *', $cron$SELECT private.batal_auto_tarik_stok()$cron$);
END $$;

-- ── E. Pemakluman WhatsApp Team Sales ──
CREATE OR REPLACE FUNCTION private.pemakluman_tarik_stok() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'private', 'pg_temp' AS $$
DECLARE v_peminta text; v_pemegang text; v_masa text; v_hasil text;
BEGIN
  SELECT nama INTO v_peminta FROM profiles WHERE id = NEW.peminta_id;
  SELECT nama INTO v_pemegang FROM profiles WHERE id = NEW.pemegang_id;
  v_masa := to_char(now() AT TIME ZONE 'Asia/Kuala_Lumpur', 'DD/MM/YY, FMHH12:MI')
    || CASE WHEN extract(hour FROM (now() AT TIME ZONE 'Asia/Kuala_Lumpur')) < 12 THEN ' PG' ELSE ' PTG' END;
  IF TG_OP = 'INSERT' THEN
    v_hasil := '⏳ Menunggu ' || COALESCE(v_pemegang,'?') || ' luluskan';
  ELSIF NEW.status = 'diluluskan' THEN
    v_hasil := 'Diluluskan ' || COALESCE(v_pemegang,'?') || ' ✅ (stok sudah dipindah)';
  ELSIF NEW.sebab = 'ditolak_pemegang' THEN
    v_hasil := 'Ditolak ' || COALESCE(v_pemegang,'?') || ' ✕';
  ELSE
    v_hasil := 'Dibatalkan ✕' || CASE NEW.sebab WHEN 'dibatal_auto' THEN ' (3 hari tiada jawapan)'
      WHEN 'dibatal_pemilik' THEN ' (oleh pemilik)' ELSE ' (oleh peminta)' END;
  END IF;
  INSERT INTO private.pemakluman_kelulusan (jadual, rekod_id, status, teks)
  VALUES ('permintaan_pindah', NEW.id || ':' || NEW.status, CASE WHEN NEW.status IN ('ditolak','dibatal') THEN 'ditolak' ELSE 'disahkan' END,
    '📢 *MINTA PINDAH STOK — WAFI TIJARAH TRADING*' || E'\n\n'
    || '🔀 ' || COALESCE(v_pemegang,'?') || ' → ' || COALESCE(v_peminta,'?') || ' (diminta oleh ' || COALESCE(v_peminta,'?') || ')' || E'\n'
    || NEW.stok_nama || ' ×' || NEW.kuantiti || E'\n\n➡️ ' || v_hasil || ' · ' || v_masa);
  RETURN NEW;
EXCEPTION WHEN others THEN
  RAISE WARNING '[pemakluman_tarik_stok] gagal utk %: %', NEW.id, SQLERRM;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION private.pemakluman_tarik_stok() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_pemakluman_tarik_baru ON public.permintaan_pindah;
CREATE TRIGGER trg_pemakluman_tarik_baru AFTER INSERT ON public.permintaan_pindah
  FOR EACH ROW EXECUTE FUNCTION private.pemakluman_tarik_stok();
DROP TRIGGER IF EXISTS trg_pemakluman_tarik_putus ON public.permintaan_pindah;
CREATE TRIGGER trg_pemakluman_tarik_putus AFTER UPDATE OF status ON public.permintaan_pindah
  FOR EACH ROW WHEN (OLD.status = 'menunggu' AND NEW.status <> 'menunggu')
  EXECUTE FUNCTION private.pemakluman_tarik_stok();

-- ── Semak selepas laksana (SELECT sahaja) ──
-- SELECT proname FROM pg_proc WHERE proname IN ('minta_tarik_stok','putuskan_tarik_stok','batal_tarik_stok');
-- SELECT jobname, schedule FROM cron.job WHERE jobname = 'batal-auto-tarik-stok';
