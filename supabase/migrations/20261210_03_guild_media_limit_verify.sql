-- Тексеру: guild-media = ашық, 10 МБ, тек PNG/JPEG/WebP
select 'guild-media: ашық, 10 МБ, PNG/JPEG/WebP' as тексеріс,
  coalesce((select b.public::text || '|' || b.file_size_limit::text || '|' || (select string_agg(m, ',' order by m) from unnest(b.allowed_mime_types) m)
            from storage.buckets b where b.id = 'guild-media'), 'bucket жоқ') = 'true|10485760|image/jpeg,image/png,image/webp' as нәтиже;
