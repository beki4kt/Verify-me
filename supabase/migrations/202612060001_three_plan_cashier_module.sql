-- Three CHEKMI packages: Basic, Restaurant and Pro.
--
--   Basic       waiter + admin only, no cashier system
--   Restaurant  cashier system included and always on
--   Pro         every workflow, with a cashier-system on/off toggle
--
-- The package decides seat limits and whether the cashier system exists.
-- The server enforces the same rules the client shows, so a client cannot
-- grant itself a cashier system or extra seats.

-- Normalize legacy tier values written before the three-package offer.
update public.businesses
set subscription_tier = case lower(btrim(subscription_tier))
    when 'pro' then 'pro'
    when 'restaurant' then 'restaurant'
    when 'growth' then 'restaurant'
    when 'business' then 'restaurant'
    when 'enterprise' then 'pro'
    else 'basic' end
where lower(btrim(subscription_tier)) not in ('basic','restaurant','pro');

-- Entitlements follow the package. These updates only ever widen an existing
-- workspace so no current customer loses seats during the migration.
update public.businesses set has_cashier_module=true
where subscription_tier='restaurant' and not has_cashier_module;
update public.businesses set has_cashier_module=false
where subscription_tier='basic' and has_cashier_module;
update public.businesses set max_staff_limit=2
where subscription_tier='basic' and max_staff_limit<2;
update public.businesses set max_staff_limit=10
where subscription_tier='restaurant' and max_staff_limit<10;

create or replace function public.plan_entitlements(p_plan text)
returns table(max_staff integer,has_cashier boolean,cashier_toggle boolean)
language sql immutable set search_path=public as $$
  select v.max_staff,v.has_cashier,v.cashier_toggle
  from (values
    ('basic',2,false,false),
    ('restaurant',10,true,false),
    ('pro',2147483647,true,true)
  ) as v(plan,max_staff,has_cashier,cashier_toggle)
  where v.plan = case
    when lower(btrim(coalesce(p_plan,''))) in ('restaurant','pro')
      then lower(btrim(p_plan))
    else 'basic' end;
$$;
revoke all on function public.plan_entitlements(text) from public;
grant execute on function public.plan_entitlements(text) to service_role;

-- Only Pro may switch the cashier system off. Restaurant keeps it on and
-- Basic never has it. The audit log records who changed it.
create or replace function public.set_cashier_module(
  p_token text,p_enabled boolean
) returns jsonb language plpgsql security definer
set search_path=public,extensions as $$
declare s public.staff_sessions; b public.businesses; before_value boolean;
begin
  s:=public.require_staff_session(p_token);
  if not public.staff_can(s.business_id,s.staff_number,'manage_workspace') then
    raise exception 'Workspace settings permission required' using errcode='42501';
  end if;
  if p_enabled is null then
    raise exception 'Choose whether the cashier system is enabled' using errcode='22023';
  end if;
  select * into b from public.businesses where business_id=s.business_id for update;
  if b.subscription_tier='basic' then
    raise exception 'The cashier system is not included in Basic' using errcode='42501';
  end if;
  if b.subscription_tier='restaurant' and not p_enabled then
    raise exception 'The cashier system is included in Restaurant and stays on' using errcode='42501';
  end if;
  if b.subscription_tier not in ('restaurant','pro') then
    raise exception 'This package cannot change the cashier system' using errcode='42501';
  end if;
  before_value:=b.has_cashier_module;
  if before_value<>p_enabled then
    update public.businesses set has_cashier_module=p_enabled
    where business_id=s.business_id;
    insert into public.security_audit_log
      (business_id,actor_staff_number,action,subject_type,subject_id,metadata)
    values(s.business_id,s.staff_number,'cashier_module_updated','business',
      s.business_id::text,jsonb_build_object('before',before_value,
      'after',p_enabled,'plan',b.subscription_tier));
  end if;
  return public.get_workspace_profile(p_token);
end $$;
revoke all on function public.set_cashier_module(text,boolean) from public;
grant execute on function public.set_cashier_module(text,boolean) to anon,authenticated;

-- The profile now tells the client which package is active so the cashier
-- switch can be shown, locked or hidden truthfully.
create or replace function public.get_workspace_profile(p_token text) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare s public.staff_sessions; profile public.workspace_profiles;
  business public.businesses;
begin
  s:=public.require_staff_session(p_token);
  select * into profile from public.workspace_profiles where business_id=s.business_id;
  select * into business from public.businesses where business_id=s.business_id;
  return jsonb_build_object(
    'use_case',profile.use_case,'default_reference_kind',profile.default_reference_kind,
    'review_policy',profile.review_policy,'tips_enabled',profile.tips_enabled,
    'overpayment_policy',profile.overpayment_policy,
    'plan_tier',business.subscription_tier,
    'has_cashier_module',business.has_cashier_module,
    'cashier_toggle_allowed',business.subscription_tier='pro',
    'capabilities',jsonb_build_object(
      'verify_payment',public.staff_can(s.business_id,s.staff_number,'verify_payment'),
      'review_payment',public.staff_can(s.business_id,s.staff_number,'review_payment'),
      'view_ledger',public.staff_can(s.business_id,s.staff_number,'view_ledger'),
      'manage_members',public.staff_can(s.business_id,s.staff_number,'manage_members'),
      'manage_receiving_accounts',public.staff_can(s.business_id,s.staff_number,'manage_receiving_accounts'),
      'manage_workspace',public.staff_can(s.business_id,s.staff_number,'manage_workspace'),
      'manage_tips',public.staff_can(s.business_id,s.staff_number,'manage_tips')));
end $$;

-- Cashier capability follows the package and the workspace toggle.
create or replace function public.staff_can(
  p_business_id uuid,p_staff_number text,p_capability text
) returns boolean language plpgsql stable security definer set search_path=public as $$
declare explicit_grant boolean; member_role text;
begin
  if p_capability not in
    ('verify_payment','review_payment','view_ledger','manage_members',
     'manage_receiving_accounts','manage_workspace','manage_tips') then
    return false;
  end if;
  select st.role into member_role from public.staff st
  where st.business_id=p_business_id and st.staff_number=p_staff_number and st.is_active;
  if member_role is null then return false; end if;
  -- The restaurant cashier system follows the package: Basic has none,
  -- Restaurant always has it, and Pro can switch it off.
  if member_role='cashier' and exists(
      select 1 from public.workspace_profiles wp
      where wp.business_id=p_business_id and wp.use_case='restaurant')
     and not coalesce((select b.has_cashier_module from public.businesses b
       where b.business_id=p_business_id),false) then
    return false;
  end if;
  select mc.allowed into explicit_grant from public.workspace_member_capabilities mc
  where mc.business_id=p_business_id and mc.staff_number=p_staff_number
    and mc.capability=p_capability;
  if found then return explicit_grant; end if;
  return case member_role
    when 'admin' then true
    when 'waiter' then p_capability = 'verify_payment'
    when 'cashier' then p_capability in ('review_payment','view_ledger')
    else false end;
end $$;

-- Staff sessions carry the package so the client can render entitlements.
create or replace function public.login_staff(
  p_business_id uuid,p_phone text,p_password text
) returns jsonb
language plpgsql security definer set search_path=public,extensions as $$
declare candidate public.staff; business public.businesses; raw_token text; failures integer;
begin
  select * into business from public.businesses b
  where b.business_id=p_business_id and public.subscription_has_access(b);
  if not found then return null; end if;
  select * into candidate from public.staff st
  where st.business_id=p_business_id and st.phone_number=btrim(p_phone) limit 1 for update;
  if not found or not candidate.is_active then
    insert into public.security_audit_log(business_id,action,subject_type,subject_id,metadata)
    values(p_business_id,'login_failed','staff',btrim(p_phone),jsonb_build_object('reason','invalid_credentials'));
    return null;
  end if;
  if candidate.locked_until is not null and candidate.locked_until>now() then
    insert into public.security_audit_log(business_id,actor_staff_number,action,subject_type,subject_id,metadata)
    values(p_business_id,candidate.staff_number,'login_blocked','staff',candidate.staff_number,
      jsonb_build_object('locked_until',candidate.locked_until));
    return null;
  end if;
  if not ((candidate.password_hash is not null and
      extensions.crypt(p_password,candidate.password_hash)=candidate.password_hash)
    or (candidate.password_hash is null and candidate.password=p_password)) then
    failures:=candidate.failed_login_attempts+1;
    update public.staff set failed_login_attempts=failures,
      locked_until=case when failures>=5 then now()+interval '15 minutes' else null end
    where business_id=p_business_id and staff_number=candidate.staff_number;
    insert into public.security_audit_log(business_id,actor_staff_number,action,subject_type,subject_id,metadata)
    values(p_business_id,candidate.staff_number,'login_failed','staff',candidate.staff_number,
      jsonb_build_object('attempt',failures,'locked',failures>=5));
    return null;
  end if;
  if candidate.password_hash is null then
    update public.staff set password_hash=extensions.crypt(p_password,extensions.gen_salt('bf')),password=null
    where business_id=p_business_id and staff_number=candidate.staff_number;
  end if;
  update public.staff set failed_login_attempts=0,locked_until=null,last_login_at=now()
  where business_id=p_business_id and staff_number=candidate.staff_number;
  raw_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.staff_sessions(token_hash,business_id,staff_number,role,expires_at)
  values(extensions.digest(convert_to(raw_token,'UTF8'),'sha256'),p_business_id,
    candidate.staff_number,candidate.role,now()+interval '12 hours');
  insert into public.security_audit_log(business_id,actor_staff_number,action,subject_type,subject_id)
  values(p_business_id,candidate.staff_number,'login_succeeded','session',candidate.staff_number);
  return jsonb_build_object(
    'token',raw_token,'business_id',p_business_id,'business_name',business.name,
    'staff_number',candidate.staff_number,'role',candidate.role,
    'max_staff_limit',business.max_staff_limit,'has_cashier_module',business.has_cashier_module,
    'subscription_tier',business.subscription_tier,
    'subscription_status',business.subscription_status,'subscription_ends_at',business.subscription_ends_at,
    'expires_at',now()+interval '12 hours'
  );
end $$;

-- Owner sessions carry the package as well.
create or replace function public.start_owner_workspace_session() returns jsonb
language plpgsql security definer set search_path=public,auth,extensions as $$
declare user_id uuid := auth.uid(); identity public.workspace_owner_identities;
  business public.businesses; member public.staff; raw_token text;
  owner_email_confirmed_at timestamptz; owner_phone_confirmed_at timestamptz;
  auth_phone text;
begin
  if user_id is null then
    raise exception 'Sign in first' using errcode='42501';
  end if;
  select * into identity from public.workspace_owner_identities
    where auth_user_id=user_id;
  if not found then
    raise exception 'No registered workspace' using errcode='P0002';
  end if;
  select * into member from public.staff where business_id=identity.business_id
    and staff_number=identity.staff_number and is_active;
  if not found then
    raise exception 'Owner account is unavailable' using errcode='42501';
  end if;
  select u.email_confirmed_at,u.phone_confirmed_at,u.phone
    into owner_email_confirmed_at,owner_phone_confirmed_at,auth_phone
    from auth.users u where u.id=user_id;
  if owner_email_confirmed_at is null and not (
    owner_phone_confirmed_at is not null and auth_phone=member.phone_number
  ) then
    raise exception 'Confirm your owner identity before opening this workspace'
      using errcode='42501';
  end if;
  select * into business from public.businesses
    where business_id=identity.business_id;
  if not public.subscription_has_access(business) then
    raise exception 'Workspace activation is pending or unavailable'
      using errcode='42501';
  end if;
  raw_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.staff_sessions(token_hash,business_id,staff_number,role,expires_at)
  values(extensions.digest(convert_to(raw_token,'UTF8'),'sha256'),
    business.business_id,member.staff_number,member.role,now()+interval '12 hours');
  return jsonb_build_object('token',raw_token,'business_id',business.business_id,
    'business_name',business.name,'staff_number',member.staff_number,'role',member.role,
    'max_staff_limit',business.max_staff_limit,
    'has_cashier_module',business.has_cashier_module,
    'subscription_tier',business.subscription_tier,
    'expires_at',now()+interval '12 hours');
end $$;

-- Registration accepts all three packages and derives their entitlements.
create or replace function public.request_owner_workspace(
  p_name text,p_owner_name text,p_owner_phone text,p_use_case text,
  p_reference_kind text,p_review_policy text,p_team boolean,
  p_plan text,p_billing_period text,p_provider text,p_receiving_account text
) returns jsonb language plpgsql security definer
set search_path=public,auth,extensions as $$
declare user_id uuid := auth.uid(); owner_email text; confirmed_email_at timestamptz;
  auth_phone text; confirmed_phone_at timestamptz;
  created public.businesses; generated_code text; owner_number text;
  provider_key text; attempt integer; plan_seats integer; plan_cashier boolean;
begin
  if user_id is null then
    raise exception 'Sign in to create a workspace' using errcode='42501';
  end if;
  -- Serializes repeated requests from the same Auth identity. A completed
  -- request is returned unchanged, including after a lost network response.
  select u.email,u.email_confirmed_at,u.phone,u.phone_confirmed_at
    into owner_email,confirmed_email_at,auth_phone,confirmed_phone_at
    from auth.users u where u.id=user_id for update;
  if not found then
    raise exception 'Owner identity is unavailable' using errcode='42501';
  end if;
  if exists(select 1 from public.workspace_owner_identities
      where auth_user_id=user_id) then
    return public.my_owner_registration();
  end if;
  if length(btrim(coalesce(p_name,''))) not between 2 and 120 or
     length(btrim(coalesce(p_owner_name,''))) not between 2 and 120 or
     coalesce(p_owner_phone,'') !~ '^\+251[79][0-9]{8}$' then
    raise exception 'Enter a business name, owner name and valid +251 phone'
      using errcode='22023';
  end if;
  -- New phone owners must prove ownership of the submitted phone. Existing
  -- confirmed-email owners continue to use their current identity and do
  -- not receive an automatic second owner account.
  if confirmed_email_at is null and not (
    confirmed_phone_at is not null and auth_phone=p_owner_phone
  ) then
    raise exception 'Confirm your owner identity before registration'
      using errcode='42501';
  end if;
  if p_use_case not in ('general','personal','shop','restaurant','service') or
     p_reference_kind not in ('none','invoice','order','booking','customer','table','note') or
     p_review_policy not in ('automatic','review_required') or
     p_plan not in ('basic','restaurant','pro') or
     p_billing_period not in ('monthly','quarterly') or p_team is null then
    raise exception 'Invalid workspace choices' using errcode='22023';
  end if;
  if p_team and p_plan='basic' then
    raise exception 'Choose Restaurant or Pro to add team members' using errcode='22023';
  end if;
  select e.max_staff,e.has_cashier into plan_seats,plan_cashier
    from public.plan_entitlements(p_plan) e;
  provider_key:=lower(regexp_replace(coalesce(p_provider,''),'[^a-z0-9]','','g'));
  if provider_key not in ('telebirr','cbe','cbebirr','dashen','abyssinia','mpesa') or
     length(btrim(coalesce(p_receiving_account,''))) not between 6 and 80 then
    raise exception 'Select a provider and enter its receiving account'
      using errcode='22023';
  end if;
  owner_number:='OWNER-'||upper(substr(replace(user_id::text,'-',''),1,12));
  for attempt in 1..5 loop
    generated_code:='CK-'||upper(encode(extensions.gen_random_bytes(5),'hex'));
    exit when not exists(select 1 from public.businesses
      where business_code=generated_code);
  end loop;
  insert into public.businesses(
    name,business_code,subscription_tier,subscription_status,
    max_staff_limit,has_cashier_module,is_active,bank_accounts
  ) values (
    btrim(p_name),generated_code,p_plan,'pending_activation',
    plan_seats,plan_cashier,false,
    jsonb_build_object(provider_key||'_number',btrim(p_receiving_account))
  ) returning * into created;
  -- Supabase Auth is the only owner login. The random legacy staff password
  -- is never shown to or chosen by the registering owner.
  insert into public.staff(staff_number,business_id,name,phone_number,password,role,is_active)
  values(owner_number,created.business_id,btrim(p_owner_name),p_owner_phone,
    encode(extensions.gen_random_bytes(32),'hex'),'admin',true);
  update public.workspace_profiles set
    use_case=p_use_case,default_reference_kind=p_reference_kind,
    review_policy=p_review_policy,tips_enabled=false,overpayment_policy='unresolved'
  where business_id=created.business_id;
  insert into public.workspace_owner_identities
    (auth_user_id,business_id,staff_number,requested_billing_period)
  values(user_id,created.business_id,owner_number,p_billing_period);
  insert into public.security_audit_log
    (business_id,actor_staff_number,action,subject_type,subject_id,metadata)
  values(created.business_id,owner_number,'owner_registration_requested','business',
    created.business_id::text,jsonb_build_object(
      'plan',p_plan,'billing_period',p_billing_period,
      'identity_method',case when confirmed_email_at is not null
        then 'confirmed_email' else 'confirmed_phone' end));
  return public.my_owner_registration();
end $$;

revoke all on function public.get_workspace_profile(text) from public;
grant execute on function public.get_workspace_profile(text) to anon,authenticated;
revoke all on function public.request_owner_workspace(text,text,text,text,text,text,boolean,text,text,text,text) from public,anon;
grant execute on function public.request_owner_workspace(text,text,text,text,text,text,boolean,text,text,text,text) to authenticated;
revoke all on function public.start_owner_workspace_session() from public,anon;
grant execute on function public.start_owner_workspace_session() to authenticated;
