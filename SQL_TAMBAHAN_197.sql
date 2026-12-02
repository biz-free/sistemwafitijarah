-- SQL 197 — cipta_baucar_harian: pelarasan tertunggak masuk HANYA pada hari pekerja bekerja
-- STATUS: SUDAH DIJALANKAN (2 Dis 2026, atas arahan Amirul) pada DB Wafi.
-- Masalah: jana baucar manual (pemilik) untuk tarikh pekerja tak bekerja akan menelan pelarasan
-- belum_diselaraskan. Penyelesaian: ambil pelarasan baharu hanya jika v_upah > 0 atau v_cash > 0
-- (sebelum tolak pelarasan). Pelarasan yang sudah terikat pada baucar sedia ada tidak terjejas.
-- SQL 197 MERANGKUMI perubahan SQL 196 (<> 0 pada butiran.pelarasan) — jalankan 197 SAHAJA,
-- tak perlu 196 (jangan jalankan 196 selepas 197, ia akan menimpa fungsi ini).

CREATE OR REPLACE FUNCTION public.cipta_baucar_harian(p_pekerja_id uuid, p_tarikh date DEFAULT NULL::date, p_jumlah double precision DEFAULT NULL::double precision, p_butiran jsonb DEFAULT NULL::jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id text; v_no_siri text; v_sedia_id text; v_sedia_status text;
  v_upah double precision := 0; v_cash double precision := 0; v_baki double precision;
  v_bulan text; v_tarikh date; v_tolak_bonus double precision := 0;
  v_pelarasan_baharu double precision := 0; v_pelarasan_ids text[];
  v_pelarasan_sudah double precision := 0; v_pelarasan_total double precision := 0;
  v_butiran jsonb; v_ada_kerja boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Log masuk diperlukan';
  END IF;
  IF NOT is_pemilik() AND p_pekerja_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Pekerja hanya boleh jana baucar harian untuk diri sendiri';
  END IF;

  v_tarikh := COALESCE(p_tarikh, (now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date);
  v_bulan := to_char(v_tarikh, 'YYYY-MM');

  IF p_jumlah IS NOT NULL THEN
    v_upah := p_jumlah;
  ELSE
    SELECT COALESCE(SUM(
      (SELECT COALESCE(SUM((item->>'qty')::numeric * COALESCE(s.upah_pekerja, 0)), 0)
       FROM jsonb_array_elements(
         CASE WHEN t.kaedah_bayaran = 'consignment' AND NOT COALESCE(t.jualan_disahkan, false)
              THEN '[]'::jsonb
              ELSE COALESCE(t.items_terjual, t.items)
         END
       ) item
       LEFT JOIN stok s ON s.id = item->>'stokId')
    ), 0) INTO v_upah
    FROM transaksi t
    WHERE t.created_by = p_pekerja_id::text
      AND (t.tarikh_masa AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh;
  END IF;

  SELECT COALESCE(SUM(t.jumlah), 0) INTO v_cash
  FROM transaksi t
  WHERE t.created_by = p_pekerja_id::text
    AND (t.tarikh_masa AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh
    AND t.kaedah_bayaran = 'tunai' AND t.status = 'selesai';

  v_cash := v_cash + COALESCE((
    SELECT SUM(p.jumlah) FROM permohonan_bayaran_hutang p
    WHERE p.pekerja_id = p_pekerja_id AND p.kaedah_bayaran = 'tunai' AND p.status = 'disahkan'
      AND (p.created_at AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh
  ), 0);

  -- bonus kedai terkumpul yang ditolak automatik drpd cash hari ini
  SELECT COALESCE(SUM(jumlah), 0) INTO v_tolak_bonus FROM serahan_cash
    WHERE pekerja_id = p_pekerja_id AND status <> 'ditolak'
      AND nota LIKE 'Ditolak automatik drpd Bonus Kedai Terkumpul%'
      AND (created_at AT TIME ZONE 'Asia/Kuala_Lumpur')::date = v_tarikh;
  v_cash := v_cash - LEAST(v_cash, v_tolak_bonus);

  SELECT id, status INTO v_sedia_id, v_sedia_status FROM baucar_bayaran
    WHERE pekerja_id = p_pekerja_id AND kategori = 'upah_harian' AND tarikh = v_tarikh;

  -- SQL 197: pelarasan tertunggak HANYA diambil pada hari pekerja benar-benar bekerja
  -- (ada upah atau cash hari itu). Hari tak kerja -> pelarasan kekal belum_diselaraskan.
  v_ada_kerja := (v_upah > 0 OR v_cash > 0);

  SELECT COALESCE(SUM(jumlah_total), 0), COALESCE(array_agg(id), '{}')
    INTO v_pelarasan_baharu, v_pelarasan_ids
    FROM pelarasan_kos_pekerja WHERE pekerja_id = p_pekerja_id AND status = 'belum_diselaraskan'
      AND v_ada_kerja;

  IF v_sedia_id IS NOT NULL THEN
    SELECT COALESCE(SUM(jumlah_total), 0) INTO v_pelarasan_sudah
      FROM pelarasan_kos_pekerja WHERE baucar_id = v_sedia_id AND status = 'sudah_diselaraskan';
  END IF;

  v_pelarasan_total := v_pelarasan_baharu + v_pelarasan_sudah;
  v_upah := v_upah - v_pelarasan_total;

  v_baki := v_upah - v_cash;
  v_butiran := CASE WHEN v_pelarasan_total <> 0 THEN COALESCE(p_butiran,'{}'::jsonb) || jsonb_build_object('pelarasan', v_pelarasan_total) ELSE p_butiran END;
  IF v_tolak_bonus > 0 THEN
    v_butiran := COALESCE(v_butiran,'{}'::jsonb) || jsonb_build_object('bonusKedaiCashDitolak', v_tolak_bonus);
  END IF;

  IF v_sedia_id IS NOT NULL THEN
    IF v_sedia_status = 'draf' THEN
      UPDATE baucar_bayaran SET jumlah = v_upah, cash_ditangan = v_cash, baki = v_baki, butiran = COALESCE(v_butiran, butiran)
        WHERE id = v_sedia_id;
      IF array_length(v_pelarasan_ids,1) > 0 THEN
        UPDATE pelarasan_kos_pekerja SET status='sudah_diselaraskan', baucar_id = v_sedia_id WHERE id = ANY(v_pelarasan_ids);
      END IF;
    END IF;
    RETURN v_sedia_id;
  END IF;

  v_id := gen_random_uuid()::text;
  v_no_siri := 'PV-' || extract(year from now())::text || '-' || lpad(nextval('baucar_siri_seq')::text, 4, '0');
  INSERT INTO baucar_bayaran (id, no_siri, pekerja_id, kategori, bulan, tarikh, jumlah, cash_ditangan, baki, tujuan, butiran)
  VALUES (v_id, v_no_siri, p_pekerja_id, 'upah_harian', v_bulan, v_tarikh, v_upah, v_cash, v_baki,
    'Upah harian ' || to_char(v_tarikh, 'DD/MM/YYYY'), v_butiran);
  IF array_length(v_pelarasan_ids,1) > 0 THEN
    UPDATE pelarasan_kos_pekerja SET status='sudah_diselaraskan', baucar_id = v_id WHERE id = ANY(v_pelarasan_ids);
  END IF;
  RETURN v_id;
END;
$function$;
