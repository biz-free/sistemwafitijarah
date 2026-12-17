-- 201: sekat kelulusan baucar upah_harian jika koordinat Thumb In/Out tak lengkap
create or replace function public.sekat_lulus_baucar_koordinat() returns trigger language plpgsql as $$
declare kurang int;
begin
  if new.kategori = 'upah_harian' and new.tarikh is not null
     and new.status in ('diluluskan','dibayar')
     and old.status is distinct from new.status
     and old.status not in ('diluluskan','dibayar') then
    select count(*) into kurang from public.kehadiran k
    where k.pekerja_id = new.pekerja_id
      and (k.thumb_in_masa at time zone 'Asia/Kuala_Lumpur')::date = new.tarikh
      and (k.thumb_in_lat is null or k.thumb_in_lng is null
           or k.thumb_out_masa is null or k.thumb_out_lat is null or k.thumb_out_lng is null);
    if kurang > 0 then
      raise exception 'Baucar tak boleh diluluskan: % sesi pada % koordinat Thumb In/Out tak lengkap', kurang, new.tarikh;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_sekat_lulus_baucar_koordinat on public.baucar_bayaran;
create trigger trg_sekat_lulus_baucar_koordinat before update on public.baucar_bayaran
for each row execute function public.sekat_lulus_baucar_koordinat();
