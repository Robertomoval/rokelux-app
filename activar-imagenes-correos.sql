begin;
set local lock_timeout='5s';
create table if not exists public.rokelux_campaign_images (
 campaign_id uuid not null references public.rokelux_client_campaigns(id),
 position integer not null check(position between 1 and 3),
 filename text not null,
 content_type text not null check(content_type in ('image/jpeg','image/png','image/webp')),
 content text not null,
 primary key(campaign_id,position)
);
alter table public.rokelux_campaign_images enable row level security;
revoke all on public.rokelux_campaign_images from public,anon,authenticated;
grant all on public.rokelux_campaign_images to service_role;

create or replace function public.rokelux_campaign_create_with_images(
 p_id uuid,p_subject text,p_body text,p_expected jsonb,p_images jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare item jsonb; n integer:=0; total integer:=0; raw bytea; v_mime text; v_filename text; v_content text; existed boolean;
begin
 if not public.rokelux_campaign_master() then raise exception 'Solo el administrador master tiene acceso'; end if;
 if p_images is null or jsonb_typeof(p_images)<>'array' or jsonb_array_length(p_images)>3 then raise exception 'Se permiten hasta 3 imágenes'; end if;
 select exists(select 1 from public.rokelux_client_campaigns where id=p_id) into existed;
 for item in select value from jsonb_array_elements(p_images) loop
  n:=n+1; v_mime:=item->>'type'; v_filename:=item->>'name'; v_content:=item->>'content';
  if v_mime is null or v_mime not in ('image/jpeg','image/png','image/webp')
   or v_filename is null or length(v_filename) not between 1 and 120 or v_filename !~ '^[A-Za-z0-9._ -]+$'
   or v_content is null or length(v_content)>2796204 or v_content !~ '^[A-Za-z0-9+/]+={0,2}$' then raise exception 'Imagen no válida'; end if;
  raw:=decode(v_content,'base64'); total:=total+octet_length(raw);
  if total>2097152 or octet_length(raw)<12 then raise exception 'Las imágenes exceden el límite de 2 MB'; end if;
  if (v_mime='image/jpeg' and substring(raw from 1 for 3)<>decode('ffd8ff','hex'))
   or (v_mime='image/png' and substring(raw from 1 for 8)<>decode('89504e470d0a1a0a','hex'))
   or (v_mime='image/webp' and (substring(raw from 1 for 4)<>decode('52494646','hex') or substring(raw from 9 for 4)<>decode('57454250','hex'))) then
   raise exception 'El contenido no corresponde al formato de imagen';
  end if;
  if existed then
   if not exists(select 1 from public.rokelux_campaign_images i where i.campaign_id=p_id and i.position=n and i.filename=v_filename and i.content_type=v_mime and i.content=v_content) then raise exception 'El envío ya tiene otros adjuntos'; end if;
  end if;
 end loop;
 if existed and (select count(*) from public.rokelux_campaign_images where campaign_id=p_id)<>n then raise exception 'El envío ya tiene otros adjuntos'; end if;
 perform public.rokelux_campaign_create(p_id,p_subject,p_body,p_expected);
 if not existed then
  n:=0;
  for item in select value from jsonb_array_elements(p_images) loop
   n:=n+1;
   insert into public.rokelux_campaign_images(campaign_id,position,filename,content_type,content)
    values(p_id,n,item->>'name',item->>'type',item->>'content');
  end loop;
 end if;
 return p_id;
end $$;
revoke all on function public.rokelux_campaign_create_with_images(uuid,text,text,jsonb,jsonb) from public,anon;
grant execute on function public.rokelux_campaign_create_with_images(uuid,text,text,jsonb,jsonb) to authenticated;
commit;
