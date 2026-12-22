-- Apply once in Supabase SQL Editor. No existing services or permissions are changed.
-- Opening a station visit remains available from "Control de estaciones por visita".
begin;
set local lock_timeout = '5s';

-- Do not copy the map and station inventory while inserting a service.
drop trigger if exists rokelux_begin_rodent_visit on public.services;

-- Preserve the requirement to close the visit before signing a rodent report.
create or replace function public.rokelux_guard_visit_signature()
returns trigger language plpgsql security definer set search_path='' as $$
declare v public.rokelux_service_visits;
begin
 select * into v from public.rokelux_service_visits where service_id=new.id;
 if found then
  if new.client_id is distinct from old.client_id or new.dispatch_order_id is distinct from old.dispatch_order_id then
   raise exception 'La visita conserva su cliente y orden originales';
  end if;
  if v.closed_at is null and new.supervisor_signed_at is not null then
   raise exception 'Completa y cierra el control de estaciones antes de guardar la firma del supervisor';
  end if;
 elsif old.supervisor_signed_at is null and new.supervisor_signed_at is not null
  and (coalesce(to_jsonb(new.pests) ? 'Roedores',false) or coalesce(new.service_type,'') ilike '%desrat%')
  and exists(select 1 from public.stations st where st.client_id=new.client_id) then
  raise exception 'Inicia y cierra el control de estaciones de esta visita antes de firmar el informe';
 end if;
 return new;
end $$;
revoke all on function public.rokelux_guard_visit_signature() from public,anon,authenticated;
drop trigger if exists rokelux_guard_visit_signature on public.services;
create trigger rokelux_guard_visit_signature before update on public.services
 for each row execute function public.rokelux_guard_visit_signature();
commit;
