begin;
set local lock_timeout = '5s';

create table if not exists public.rokelux_client_campaigns (
 id uuid primary key,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 subject text not null,
 body text not null
);
create table if not exists public.rokelux_client_campaign_recipients (
 id uuid primary key default gen_random_uuid(),
 campaign_id uuid not null references public.rokelux_client_campaigns(id),
 client_id uuid not null,
 client_name text not null,
 email text not null,
 status text not null default 'pending' check (status in ('pending','processing','sent','failed','review')),
 attempts integer not null default 0,
 first_attempt_at timestamptz,
 locked_at timestamptz,
 next_attempt_at timestamptz not null default now(),
 provider_id text,
 last_error text,
 unique(campaign_id,email)
);
create index if not exists rokelux_campaign_queue_idx on public.rokelux_client_campaign_recipients(status,next_attempt_at);
alter table public.rokelux_client_campaigns enable row level security;
alter table public.rokelux_client_campaign_recipients enable row level security;
revoke all on public.rokelux_client_campaigns, public.rokelux_client_campaign_recipients from public,anon,authenticated;
grant all on public.rokelux_client_campaigns, public.rokelux_client_campaign_recipients to service_role;

create or replace function public.rokelux_campaign_master()
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles p join auth.users u on u.id=p.user_id
 where p.user_id=auth.uid() and p.active and p.role='admin'
 and lower(u.email)='administracion@rokeluxec.com');
$$;
revoke all on function public.rokelux_campaign_master() from public,anon;
grant execute on function public.rokelux_campaign_master() to authenticated;

create or replace function public.rokelux_campaign_targets()
returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'email',email) order by email),'[]'::jsonb)
 from (select distinct on (lower(trim(c.email))) c.id,c.name,lower(trim(c.email)) email
 from public.clients c where c.active is true
 and trim(coalesce(c.email,'')) ~* '^[A-Z0-9._%+-]+@[A-Z0-9]([A-Z0-9-]*[A-Z0-9])?([.][A-Z0-9]([A-Z0-9-]*[A-Z0-9])?)+$'
 order by lower(trim(c.email)),c.id) x;
$$;
revoke all on function public.rokelux_campaign_targets() from public,anon,authenticated;

create or replace function public.rokelux_campaign_preview()
returns jsonb language plpgsql security definer set search_path='' as $$
declare targets jsonb;
begin
 if not public.rokelux_campaign_master() then raise exception 'Solo el administrador master tiene acceso'; end if;
 targets:=public.rokelux_campaign_targets();
 return jsonb_build_object('targets',targets,'active_count',(select count(*) from public.clients where active is true));
end $$;
revoke all on function public.rokelux_campaign_preview() from public,anon;
grant execute on function public.rokelux_campaign_preview() to authenticated;

create or replace function public.rokelux_campaign_create(p_id uuid,p_subject text,p_body text,p_expected jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare targets jsonb; existing public.rokelux_client_campaigns;
begin
 if not public.rokelux_campaign_master() then raise exception 'Solo el administrador master tiene acceso'; end if;
 if p_id is null or length(trim(coalesce(p_subject,''))) not between 1 and 180
 or position(chr(10) in p_subject)>0 or position(chr(13) in p_subject)>0 or length(trim(coalesce(p_body,''))) not between 1 and 20000 then
  raise exception 'Completa el asunto y el mensaje';
 end if;
 select * into existing from public.rokelux_client_campaigns where id=p_id;
 if found then
  if existing.created_by<>auth.uid() or existing.subject<>trim(p_subject) or existing.body<>trim(p_body) then
   raise exception 'Identificador de envío ya utilizado';
  end if;
  return p_id;
 end if;
 targets:=public.rokelux_campaign_targets();
 if targets is distinct from p_expected then raise exception 'La lista cambió. Actualiza la vista previa antes de enviar'; end if;
 if jsonb_array_length(targets)=0 then raise exception 'No hay correos válidos'; end if;
 insert into public.rokelux_client_campaigns(id,created_by,subject,body) values(p_id,auth.uid(),trim(p_subject),trim(p_body));
 insert into public.rokelux_client_campaign_recipients(campaign_id,client_id,client_name,email)
 select p_id,(x->>'id')::uuid,coalesce(x->>'name','Cliente'),x->>'email' from jsonb_array_elements(targets) x;
 return p_id;
end $$;
revoke all on function public.rokelux_campaign_create(uuid,text,text,jsonb) from public,anon;
grant execute on function public.rokelux_campaign_create(uuid,text,text,jsonb) to authenticated;

create or replace function public.rokelux_campaign_history()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not public.rokelux_campaign_master() then raise exception 'Solo el administrador master tiene acceso'; end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) from (
 select c.id,c.subject,c.created_at,count(r.id) total,
 count(r.id) filter(where r.status='sent') sent,
 count(r.id) filter(where r.status in ('pending','processing')) pending,
 count(r.id) filter(where r.status in ('failed','review')) attention
 from public.rokelux_client_campaigns c left join public.rokelux_client_campaign_recipients r on r.campaign_id=c.id
 group by c.id order by c.created_at desc limit 50) x);
end $$;
revoke all on function public.rokelux_campaign_history() from public,anon;
grant execute on function public.rokelux_campaign_history() to authenticated;

create or replace function public.rokelux_campaign_claim()
returns setof public.rokelux_client_campaign_recipients language plpgsql security definer set search_path='' as $$
begin
 update public.rokelux_client_campaign_recipients set status='review',last_error='Revisar entrega antes de repetir',locked_at=null
 where status='processing' and locked_at < now()-interval '5 minutes' and first_attempt_at < now()-interval '20 hours';
 return query with picked as (
 select id from public.rokelux_client_campaign_recipients
 where (status='pending' and next_attempt_at<=now() or status='processing' and locked_at<now()-interval '5 minutes')
 and (first_attempt_at is null or first_attempt_at>=now()-interval '20 hours')
 order by next_attempt_at for update skip locked limit 10
 ) update public.rokelux_client_campaign_recipients r set status='processing',locked_at=now(),
 first_attempt_at=coalesce(r.first_attempt_at,now()),attempts=r.attempts+1
 from picked where r.id=picked.id returning r.*;
end $$;
revoke all on function public.rokelux_campaign_claim() from public,anon,authenticated;
grant execute on function public.rokelux_campaign_claim() to service_role;

create or replace function public.rokelux_campaign_cron_authorized(p_token text)
returns boolean language sql security definer set search_path='' as $$
 select coalesce(p_token=(select decrypted_secret from vault.decrypted_secrets where name='rokelux_reminders_secret' limit 1),false);
$$;
revoke all on function public.rokelux_campaign_cron_authorized(text) from public,anon,authenticated;
grant execute on function public.rokelux_campaign_cron_authorized(text) to service_role;

create or replace function public.rokelux_campaign_tick()
returns void language plpgsql security definer set search_path='' as $$
declare token text;
begin
 if not exists(select 1 from public.rokelux_client_campaign_recipients where
 (status='pending' and next_attempt_at<=now()) or (status='processing' and locked_at<now()-interval '5 minutes')) then return; end if;
 select decrypted_secret into token from vault.decrypted_secrets where name='rokelux_reminders_secret' limit 1;
 if token is null then raise exception 'Falta la clave de envío programado'; end if;
 perform net.http_post(url:='https://xrtiwmvvzewlglbmlufm.supabase.co/functions/v1/enviar-comunicaciones',
 headers:=jsonb_build_object('Content-Type','application/json','x-rokelux-cron-secret',token),
 body:='{}'::jsonb);
end $$;
revoke all on function public.rokelux_campaign_tick() from public,anon,authenticated;
do $$ begin
 if exists(select 1 from cron.job where jobname='rokelux-client-campaigns') then perform cron.unschedule('rokelux-client-campaigns'); end if;
 perform cron.schedule('rokelux-client-campaigns','* * * * *','select public.rokelux_campaign_tick();');
end $$;
commit;
