begin;
set local lock_timeout='5s';
create table if not exists public.rokelux_certificate_edits (
 id uuid primary key default gen_random_uuid(),
 service_id uuid not null references public.services(id),
 edited_by uuid not null references auth.users(id),
 edited_at timestamptz not null default now(),
 reason text not null,
 before_data jsonb not null,
 after_data jsonb not null
);
alter table public.rokelux_certificate_edits enable row level security;
revoke all on public.rokelux_certificate_edits from public,anon,authenticated;

create or replace function public.rokelux_master_certificate_edit(
 p_service uuid, p_expected jsonb default null, p_changes jsonb default null, p_reason text default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.services; candidate public.services; old_data jsonb; new_data jsonb; allowed text[]:=array['service_date','service_type','areas','pests','products','other_product','notes','activity'];
begin
 if not exists(select 1 from public.profiles p join auth.users u on u.id=p.user_id
   where p.user_id=auth.uid() and p.active and p.role='admin'
   and lower(u.email)='administracion@rokeluxec.com') then
  raise exception 'Solo el administrador master puede modificar certificados';
 end if;
 if p_changes is null then
  select * into s from public.services where id=p_service;
 else
  select * into s from public.services where id=p_service for update;
 end if;
 if not found then raise exception 'Servicio no encontrado'; end if;
 old_data:=jsonb_build_object('service_date',s.service_date,'service_type',s.service_type,'areas',s.areas,'pests',s.pests,'products',s.products,'other_product',s.other_product,'notes',s.notes,'activity',s.activity);
 if p_changes is null then return old_data; end if;
 if jsonb_typeof(p_changes)<>'object' or exists(select 1 from jsonb_object_keys(p_changes) k where not(k=any(allowed))) then
  raise exception 'Campos no permitidos';
 end if;
 if p_expected is distinct from old_data then raise exception 'El servicio cambió. Vuelve a abrirlo antes de guardar'; end if;
 if length(trim(coalesce(p_reason,'')))<3 or length(p_reason)>1000 then raise exception 'Indica el motivo de la corrección'; end if;
 candidate:=jsonb_populate_record(s,p_changes);
 if candidate.service_date is null or length(trim(coalesce(candidate.service_type,'')))=0 then raise exception 'Completa fecha y tipo de servicio'; end if;
 if jsonb_typeof(to_jsonb(candidate.pests)) is distinct from 'array' or jsonb_typeof(to_jsonb(candidate.products)) is distinct from 'array' or jsonb_typeof(to_jsonb(candidate.activity)) is distinct from 'array' then raise exception 'Revisa las listas del servicio'; end if;
 update public.services set service_date=candidate.service_date,service_type=candidate.service_type,areas=candidate.areas,
  pests=candidate.pests,products=candidate.products,other_product=candidate.other_product,notes=candidate.notes,activity=candidate.activity
  where id=p_service;
 new_data:=jsonb_build_object('service_date',candidate.service_date,'service_type',candidate.service_type,'areas',candidate.areas,'pests',candidate.pests,'products',candidate.products,'other_product',candidate.other_product,'notes',candidate.notes,'activity',candidate.activity);
 insert into public.rokelux_certificate_edits(service_id,edited_by,reason,before_data,after_data)
 values(p_service,auth.uid(),trim(p_reason),old_data,new_data);
 return new_data;
end $$;
revoke all on function public.rokelux_master_certificate_edit(uuid,jsonb,jsonb,text) from public,anon;
grant execute on function public.rokelux_master_certificate_edit(uuid,jsonb,jsonb,text) to authenticated;
commit;
