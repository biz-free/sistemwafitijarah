-- SQL TAMBAHAN 200: Pemilik boleh kemas kini rekod kehadiran (betulkan koordinat Thumb In/Out kosong).
-- STATUS: SUDAH DIJALANKAN 17 Dis 2026 (migration sql_200_pemilik_kemaskini_kehadiran).
create policy "pemilik kemaskini kehadiran" on public.kehadiran for update
  using ((select is_pemilik())) with check ((select is_pemilik()));
