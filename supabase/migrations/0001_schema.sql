-- 0001: Calendar schema: bookings, settings, intake queue and keys, payment field definitions, profiles, access requests, RLS

set check_function_bodies = off;
set search_path = public, extensions;



--
-- Name: _acc_caller(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public._acc_caller() RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select p.role from public.profiles p where p.id = auth.uid() and p.is_active;

$$;


--
-- Name: _other_admins(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public._other_admins(p_id uuid) RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select count(*)::int from public.profiles where role = 'ADMIN' and is_active and id <> p_id;

$$;


--
-- Name: app_settings_touch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.app_settings_touch() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$

begin

  new.updated_at := clock_timestamp();

  new.updated_by := auth.uid();

  return new;

end $$;


--
-- Name: approve_request(uuid, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.approve_request(p_user uuid, p_role text DEFAULT 'STAFF'::text, p_username text DEFAULT NULL::text, p_display_name text DEFAULT NULL::text, p_letter_code text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$

declare v_role text := public._acc_caller(); u auth.users%rowtype; v_user text; v_name text;

begin

  if v_role is null or v_role not in ('ADMIN','MANAGER') then raise exception 'forbidden'; end if;

  if p_role not in ('ADMIN','MANAGER','STAFF') then raise exception 'invalid_role'; end if;

  if p_role <> 'STAFF' and v_role <> 'ADMIN' then raise exception 'forbidden_role_escalation'; end if;

  select * into u from auth.users where id = p_user;

  if not found then raise exception 'not_found'; end if;

  if exists (select 1 from public.profiles where id = p_user) then raise exception 'already_approved'; end if;

  v_user := coalesce(nullif(trim(u.raw_user_meta_data->>'username_requested'), ''), nullif(trim(p_username), ''),

                     regexp_replace(split_part(lower(coalesce(u.email, '')), '@', 1), '[^a-z0-9.\-]', '', 'g'));

  if v_user is null or v_user !~ '^[A-Za-z0-9가-힣._-]{2,32}$' then raise exception 'invalid_username'; end if;

  if exists (select 1 from public.profiles where lower(username) = lower(v_user)) then raise exception 'username_taken'; end if;

  v_name := coalesce(nullif(trim(p_display_name), ''), nullif(trim(u.raw_user_meta_data->>'full_name'), ''),

                     nullif(trim(u.raw_user_meta_data->>'name'), ''), v_user);

  insert into public.profiles (id, email, username, display_name, role, letter_code, locale, is_active)

  values (p_user, lower(u.email), v_user, v_name, p_role,

          upper(left(coalesce(nullif(trim(p_letter_code), ''), v_name), 1)), 'en', true);

  delete from public.access_requests where user_id = p_user;

end $_$;


--
-- Name: bookings_guard_demo(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bookings_guard_demo() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare

  v_old_demo boolean := coalesce((old.raw_data ->> 'demo')::boolean, false);

  v_new_demo boolean := coalesce((new.raw_data ->> 'demo')::boolean, false);

begin

  if v_old_demo is distinct from v_new_demo then

    if not (select public.is_admin()) then

      raise exception 'Missing admin permission to change a booking''s demo flag' using errcode = '42501';

    end if;

  end if;

  return new;

end $$;


--
-- Name: bookings_guard_money(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bookings_guard_money() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare

  v_uid uuid := auth.uid();

begin

  if (old.raw_data->'localAmount') is distinct from (new.raw_data->'localAmount')

     or (old.raw_data#>'{extra,agency_fee,amount}') is distinct from (new.raw_data#>'{extra,agency_fee,amount}') then

    if not public.user_can_money(v_uid, 'money.local') then

      raise exception 'Missing money.local permission to change local cash / agency fee' using errcode = '42501';

    end if;

  end if;



  if (old.raw_data->'driverAmount') is distinct from (new.raw_data->'driverAmount') then

    if not public.user_can_money(v_uid, 'money.driver') then

      raise exception 'Missing money.driver permission to change driver fee' using errcode = '42501';

    end if;

  end if;



  if (old.raw_data->'bookingAmount') is distinct from (new.raw_data->'bookingAmount')

     or (old.raw_data->'bookingPayCvtAmount') is distinct from (new.raw_data->'bookingPayCvtAmount') then

    if not public.user_can_money(v_uid, 'money.booking') then

      raise exception 'Missing money.booking permission to change booking fee' using errcode = '42501';

    end if;

  end if;



  if (old.raw_data->'naverAmount') is distinct from (new.raw_data->'naverAmount')

     or (old.raw_data->'bookingDepositAmount') is distinct from (new.raw_data->'bookingDepositAmount')

     or (old.raw_data->'prepayVnd') is distinct from (new.raw_data->'prepayVnd') then

    if not public.user_can_money(v_uid, 'money.naver') then

      raise exception 'Missing money.naver permission to change Naver/prepayment amount' using errcode = '42501';

    end if;

  end if;



  return new;

end $$;


--
-- Name: bookings_touch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bookings_touch() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$

begin

  new.updated_at := clock_timestamp();

  new.updated_by := auth.uid();

  new.created_at := old.created_at;

  new.created_by := old.created_by;

  return new;

end $$;


--
-- Name: dismiss_access_request(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.dismiss_access_request(p_user uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if not public.is_manager() then raise exception 'forbidden'; end if;
  update public.access_requests
     set status = 'dismissed', reviewed_by = auth.uid(), reviewed_at = now()
   where user_id = p_user;
end $$;


--
-- Name: find_auth_user(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.find_auth_user(p_email text) RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select id from auth.users where lower(email) = lower(trim(p_email)) limit 1;

$$;


--
-- Name: get_my_access(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_my_access() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select jsonb_build_object('id', p.id, 'email', p.email, 'username', p.username,

    'displayName', p.display_name, 'role', p.role, 'letterCode', p.letter_code, 'isActive', p.is_active)

  from public.profiles p where p.id = auth.uid();

$$;


--
-- Name: intake_key_create(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.intake_key_create() RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare v_key text;

begin

  if not (select public.is_admin()) then

    raise exception 'Only an administrator can create the API key.' using errcode = '42501';

  end if;

  v_key := 'lvk_' || encode(extensions.gen_random_bytes(32), 'hex');

  update public.intake_keys set revoked_at = now() where revoked_at is null;

  insert into public.intake_keys (secret, hint, created_by) values (v_key, right(v_key, 4), auth.uid());

  return jsonb_build_object('key', v_key, 'hint', right(v_key, 4));

end $$;


--
-- Name: intake_key_revoke(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.intake_key_revoke() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

begin

  if not (select public.is_admin()) then

    raise exception 'Only an administrator can revoke the API key.' using errcode = '42501';

  end if;

  update public.intake_keys set revoked_at = now() where revoked_at is null;

end $$;


--
-- Name: intake_key_status(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.intake_key_status() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare k record;

begin

  if not (select public.is_member()) then return null; end if;

  select i.hint, i.created_at, i.last_used_at, p.display_name

    into k

    from public.intake_keys i left join public.profiles p on p.id = i.created_by

   where i.revoked_at is null order by i.created_at desc limit 1;

  if not found then return jsonb_build_object('active', false); end if;

  return jsonb_build_object('active', true, 'hint', k.hint, 'createdAt', k.created_at,

                            'createdBy', k.display_name, 'lastUsedAt', k.last_used_at);

end $$;


--
-- Name: intake_submit(text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.intake_submit(p_body text, p_ts text, p_sig text, p_idem text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare

  k         record;

  v_ts      bigint;

  v_payload jsonb;

  v_entry   jsonb;

  v_id      bigint;

begin

  if p_body is null or length(p_body) > 262144 then

    return jsonb_build_object('ok', false, 'error', 'too_large');

  end if;

  select id, secret into k from public.intake_keys

   where revoked_at is null order by created_at desc limit 1;

  if not found then return jsonb_build_object('ok', false, 'error', 'no_key'); end if;



  begin v_ts := p_ts::bigint;

  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_timestamp'); end;

  if abs(extract(epoch from now()) - v_ts) > 300 then

    return jsonb_build_object('ok', false, 'error', 'stale_timestamp');

  end if;



  if p_sig is null or p_sig <> ('v2=' || encode(extensions.hmac(p_ts || '.' || p_body, k.secret, 'sha256'), 'hex')) then

    return jsonb_build_object('ok', false, 'error', 'bad_signature');

  end if;



  begin v_payload := p_body::jsonb;

  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_json'); end;

  update public.intake_keys set last_used_at = now() where id = k.id;



  if v_payload->>'event' = 'ping' then

    return jsonb_build_object('ok', true, 'ping', true);

  end if;



  v_entry := v_payload->'entry';

  if v_entry is null or jsonb_typeof(v_entry) <> 'object' then

    return jsonb_build_object('ok', false, 'error', 'bad_payload');

  end if;

  if p_idem is null or length(p_idem) not between 8 and 200 then

    return jsonb_build_object('ok', false, 'error', 'bad_idempotency_key');

  end if;



  insert into public.intake (idem_key, event, kv_key, booking_no, entry)

  values (p_idem, coalesce(v_payload->>'event', 'booking.submitted'), v_entry->>'_kvKey',

          coalesce(v_entry->>'bookingNo', v_entry->>'taskId'), v_entry)

  on conflict (idem_key) do nothing

  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id, 'duplicate', v_id is null);

end $$;


--
-- Name: is_admin(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active and p.role = 'ADMIN');

$$;


--
-- Name: is_manager(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_manager() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select exists (select 1 from public.profiles p

                  where p.id = auth.uid() and p.is_active and p.role in ('ADMIN','MANAGER'));

$$;


--
-- Name: is_member(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_member() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active);

$$;


--
-- Name: list_access_requests(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.list_access_requests() RETURNS TABLE(user_id uuid, email text, full_name text, requested_at timestamp with time zone, profile_state text, username text)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

begin

  if not public.is_manager() then raise exception 'forbidden'; end if;

  return query

    select r.user_id, r.email, r.full_name, r.requested_at,

           case when p.id is null then 'none' else 'inactive' end, r.username

      from public.access_requests r

      left join public.profiles p on p.id = r.user_id

     where r.status = 'pending' and coalesce(p.is_active, false) = false

     order by r.requested_at desc;

end $$;


--
-- Name: list_accounts(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.list_accounts() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare v_role text := public._acc_caller();

begin

  if v_role is null or v_role not in ('ADMIN','MANAGER') then raise exception 'forbidden'; end if;

  return coalesce((

    select jsonb_agg(jsonb_build_object(

      'id', p.id, 'email', p.email, 'username', p.username, 'display_name', p.display_name,

      'role', p.role, 'letter_code', p.letter_code, 'locale', p.locale,

      'is_active', case when p.is_active then 1 else 0 end,

      'must_change_pw', case when p.must_change_pw then 1 else 0 end,

      'created_at', p.created_at, 'last_login_at', u.last_sign_in_at)

      order by case p.role when 'ADMIN' then 0 when 'MANAGER' then 1 else 2 end, lower(p.username))

    from public.profiles p left join auth.users u on u.id = p.id

    where v_role = 'ADMIN' or p.role <> 'ADMIN'), '[]'::jsonb);

end $$;


--
-- Name: login_email(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.login_email(p_login text) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select email from public.profiles where lower(username) = lower(trim(p_login)) and is_active limit 1;

$$;


--
-- Name: my_code(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.my_code() RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select p.letter_code from public.profiles p where p.id = auth.uid() and p.is_active;

$$;


--
-- Name: payment_field_defs_touch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.payment_field_defs_touch() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$

begin

  new.updated_at := clock_timestamp();

  new.created_at := old.created_at;

  new.created_by := old.created_by;

  return new;

end $$;


--
-- Name: public_brand(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.public_brand() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select coalesce(

    (select jsonb_strip_nulls(jsonb_build_object(

              'logo',    s.value->'logo',

              'company', s.value->'company',

              'system',  s.value->'system',

              'details', s.value->'details'))

       from public.app_settings s where s.key = 'brand'),

    '{}'::jsonb);

$$;


--
-- Name: remove_account(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.remove_account(p_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare v_role text := public._acc_caller(); t public.profiles%rowtype;

begin

  if v_role is null or v_role not in ('ADMIN','MANAGER') then raise exception 'forbidden'; end if;

  if p_id = auth.uid() then raise exception 'cannot_delete_self'; end if;

  select * into t from public.profiles where id = p_id;

  if not found then raise exception 'not_found'; end if;

  if t.role <> 'STAFF' and v_role <> 'ADMIN' then raise exception 'forbidden'; end if;

  if t.role = 'ADMIN' and public._other_admins(t.id) = 0 then raise exception 'last_admin_protected'; end if;

  delete from public.profiles where id = p_id;

  delete from public.access_requests where user_id = p_id;

end $$;


--
-- Name: request_access(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.request_access() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare

  v_email text; v_name text; v_username text;

begin

  if auth.uid() is null then raise exception 'not signed in'; end if;

  if exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active) then return; end if;

  select lower(u.email),

         coalesce(u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name'),

         nullif(trim(u.raw_user_meta_data->>'username_requested'), '')

    into v_email, v_name, v_username

    from auth.users u where u.id = auth.uid();

  -- the stand-in address is never stored in the queue

  if v_email like '%@users.noemail.invalid' then v_email := null; else v_username := null; end if;

  insert into public.access_requests (user_id, email, full_name, username, requested_at, status, reviewed_by, reviewed_at)

  values (auth.uid(), v_email, v_name, v_username, now(), 'pending', null, null)

  on conflict (user_id) do update

    set email = excluded.email, full_name = excluded.full_name, username = excluded.username,

        requested_at = now(), status = 'pending', reviewed_by = null, reviewed_at = null;

end $$;


--
-- Name: signup_attempt(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.signup_attempt(p_ip_hash text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare v_mine int; v_all int;

begin

  delete from public.signup_throttle where created_at < now() - interval '1 day';

  select count(*) into v_mine from public.signup_throttle where ip_hash = p_ip_hash and created_at >= now() - interval '1 hour';

  select count(*) into v_all from public.signup_throttle where created_at >= now() - interval '1 hour';

  insert into public.signup_throttle (ip_hash) values (p_ip_hash);

  return v_mine < 5 and v_all < 100;

end $$;


--
-- Name: update_account(uuid, text, text, text, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_account(p_id uuid, p_display_name text DEFAULT NULL::text, p_role text DEFAULT NULL::text, p_letter_code text DEFAULT NULL::text, p_is_active boolean DEFAULT NULL::boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$

declare v_role text := public._acc_caller(); t public.profiles%rowtype;

begin

  if v_role is null or v_role not in ('ADMIN','MANAGER') then raise exception 'forbidden'; end if;

  select * into t from public.profiles where id = p_id;

  if not found then raise exception 'not_found'; end if;

  if p_role is not null and p_role not in ('ADMIN','MANAGER','STAFF') then raise exception 'invalid_role'; end if;

  if t.id = auth.uid() then

    if p_is_active is false then raise exception 'cannot_disable_self'; end if;

    if p_role is not null and p_role <> t.role then raise exception 'cannot_change_own_role'; end if;

  end if;

  if t.role = 'ADMIN' and v_role <> 'ADMIN' then raise exception 'forbidden'; end if;

  if t.role <> 'STAFF' and v_role <> 'ADMIN' and t.id <> auth.uid() then raise exception 'forbidden'; end if;

  if p_role is not null and v_role <> 'ADMIN' then raise exception 'forbidden_role_escalation'; end if;

  if t.role = 'ADMIN' and (p_is_active is false or (p_role is not null and p_role <> 'ADMIN'))

     and public._other_admins(t.id) = 0 then raise exception 'last_admin_protected'; end if;

  update public.profiles set

    display_name = coalesce(nullif(trim(p_display_name), ''), display_name),

    role         = coalesce(p_role, role),

    letter_code  = coalesce(nullif(upper(left(trim(p_letter_code), 1)), ''), letter_code),

    is_active    = coalesce(p_is_active, is_active)

  where id = p_id;

end $$;


--
-- Name: user_can_money(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.user_can_money(p_uid uuid, p_key text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select

    exists (

      select 1 from public.profiles p

       where p.id = p_uid and p.is_active and p.role in ('ADMIN','MANAGER')

    )

    or coalesce(

      (

        select (((s.value -> p_uid::text) -> p_key) ->> 'u')::boolean

        from public.app_settings s where s.key = 'perm_overrides'

      ),

      false

    );

$$;


--
-- Name: username_available(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.username_available(p_username text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select not (exists (select 1 from public.profiles where lower(username) = lower(trim(p_username)))

           or exists (select 1 from public.access_requests

                       where status = 'pending' and lower(username) = lower(trim(p_username))));

$$;


--
-- Name: username_taken(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.username_taken(p_username text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$

  select exists (select 1 from public.profiles where lower(username) = lower(trim(p_username)))

      or exists (select 1 from public.access_requests where status = 'pending' and lower(username) = lower(trim(p_username)));

$$;




--
-- Name: access_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.access_requests (
    user_id uuid NOT NULL,
    email text,
    full_name text,
    requested_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    username text,
    CONSTRAINT access_requests_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'dismissed'::text])))
);


--
-- Name: app_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_settings (
    key text NOT NULL,
    value jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid DEFAULT auth.uid()
);


--
-- Name: bookings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bookings (
    row_uid text NOT NULL,
    service_date date,
    calendar_id text,
    stage text,
    owner_code text,
    raw_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid DEFAULT auth.uid(),
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid DEFAULT auth.uid(),
    deleted_at timestamp with time zone
);


--
-- Name: intake; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.intake (
    id bigint NOT NULL,
    idem_key text NOT NULL,
    event text DEFAULT 'booking.submitted'::text NOT NULL,
    kv_key text,
    booking_no text,
    entry jsonb NOT NULL,
    received_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    handled_at timestamp with time zone,
    handled_by text,
    handled_as text,
    CONSTRAINT intake_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'accepted'::text, 'dismissed'::text])))
);


--
-- Name: intake_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.intake ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.intake_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: intake_keys; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.intake_keys (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    secret text NOT NULL,
    hint text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    last_used_at timestamp with time zone,
    revoked_at timestamp with time zone
);


--
-- Name: payment_field_defs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_field_defs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    key text NOT NULL,
    label jsonb NOT NULL,
    kind text DEFAULT 'amount'::text NOT NULL,
    order_no integer DEFAULT 0 NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT payment_field_defs_kind_check CHECK ((kind = ANY (ARRAY['amount'::text, 'number'::text, 'text'::text])))
);


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    email text,
    username text NOT NULL,
    display_name text NOT NULL,
    role text DEFAULT 'STAFF'::text NOT NULL,
    letter_code text,
    locale text DEFAULT 'en'::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    must_change_pw boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT profiles_role_check CHECK ((role = ANY (ARRAY['ADMIN'::text, 'MANAGER'::text, 'STAFF'::text])))
);


--
-- Name: signup_throttle; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.signup_throttle (
    id bigint NOT NULL,
    ip_hash text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: signup_throttle_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.signup_throttle ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.signup_throttle_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: access_requests access_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_requests
    ADD CONSTRAINT access_requests_pkey PRIMARY KEY (user_id);


--
-- Name: app_settings app_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (key);


--
-- Name: bookings bookings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bookings
    ADD CONSTRAINT bookings_pkey PRIMARY KEY (row_uid);


--
-- Name: intake intake_idem_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.intake
    ADD CONSTRAINT intake_idem_key_key UNIQUE (idem_key);


--
-- Name: intake intake_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.intake
    ADD CONSTRAINT intake_pkey PRIMARY KEY (id);


--
-- Name: intake_keys intake_keys_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.intake_keys
    ADD CONSTRAINT intake_keys_pkey PRIMARY KEY (id);


--
-- Name: payment_field_defs payment_field_defs_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_field_defs
    ADD CONSTRAINT payment_field_defs_key_key UNIQUE (key);


--
-- Name: payment_field_defs payment_field_defs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_field_defs
    ADD CONSTRAINT payment_field_defs_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: signup_throttle signup_throttle_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signup_throttle
    ADD CONSTRAINT signup_throttle_pkey PRIMARY KEY (id);


--
-- Name: access_requests_username_pending_uq; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX access_requests_username_pending_uq ON public.access_requests USING btree (lower(username)) WHERE ((username IS NOT NULL) AND (status = 'pending'::text));


--
-- Name: bookings_service_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bookings_service_date_idx ON public.bookings USING btree (service_date) WHERE (deleted_at IS NULL);


--
-- Name: intake_pending_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX intake_pending_idx ON public.intake USING btree (received_at) WHERE (status = 'pending'::text);


--
-- Name: payment_field_defs_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payment_field_defs_active_idx ON public.payment_field_defs USING btree (order_no) WHERE active;


--
-- Name: profiles_username_uq; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX profiles_username_uq ON public.profiles USING btree (lower(username));


--
-- Name: signup_throttle_ip; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX signup_throttle_ip ON public.signup_throttle USING btree (ip_hash, created_at);


--
-- Name: app_settings app_settings_touch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER app_settings_touch BEFORE UPDATE ON public.app_settings FOR EACH ROW EXECUTE FUNCTION public.app_settings_touch();


--
-- Name: bookings bookings_guard_demo; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bookings_guard_demo BEFORE INSERT OR UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.bookings_guard_demo();


--
-- Name: bookings bookings_guard_money; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bookings_guard_money BEFORE UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.bookings_guard_money();


--
-- Name: bookings bookings_touch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bookings_touch BEFORE UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.bookings_touch();


--
-- Name: payment_field_defs payment_field_defs_touch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER payment_field_defs_touch BEFORE UPDATE ON public.payment_field_defs FOR EACH ROW EXECUTE FUNCTION public.payment_field_defs_touch();


--
-- Name: access_requests access_requests_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_requests
    ADD CONSTRAINT access_requests_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: access_requests access_requests_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_requests
    ADD CONSTRAINT access_requests_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: intake_keys intake_keys_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.intake_keys
    ADD CONSTRAINT intake_keys_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: payment_field_defs payment_field_defs_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_field_defs
    ADD CONSTRAINT payment_field_defs_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: profiles profiles_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: access_requests; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.access_requests ENABLE ROW LEVEL SECURITY;

--
-- Name: app_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: app_settings app_settings_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY app_settings_insert ON public.app_settings FOR INSERT TO authenticated WITH CHECK ((( SELECT public.is_manager() AS is_manager) AND ((key <> 'perm_overrides'::text) OR ( SELECT public.is_admin() AS is_admin))));


--
-- Name: app_settings app_settings_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY app_settings_read ON public.app_settings FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));


--
-- Name: app_settings app_settings_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY app_settings_update ON public.app_settings FOR UPDATE TO authenticated USING ((( SELECT public.is_manager() AS is_manager) AND ((key <> 'perm_overrides'::text) OR ( SELECT public.is_admin() AS is_admin)))) WITH CHECK ((( SELECT public.is_manager() AS is_manager) AND ((key <> 'perm_overrides'::text) OR ( SELECT public.is_admin() AS is_admin))));


--
-- Name: bookings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bookings ENABLE ROW LEVEL SECURITY;

--
-- Name: bookings bookings_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bookings_delete ON public.bookings FOR DELETE TO authenticated USING (( SELECT public.is_admin() AS is_admin));


--
-- Name: bookings bookings_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bookings_insert ON public.bookings FOR INSERT TO authenticated WITH CHECK (( SELECT public.is_member() AS is_member));


--
-- Name: bookings bookings_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bookings_read ON public.bookings FOR SELECT TO authenticated USING ((( SELECT public.is_member() AS is_member) AND (((raw_data ->> 'demo'::text) IS DISTINCT FROM 'true'::text) OR ( SELECT public.is_admin() AS is_admin))));


--
-- Name: bookings bookings_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bookings_update ON public.bookings FOR UPDATE TO authenticated USING ((( SELECT public.is_manager() AS is_manager) OR (owner_code = ( SELECT public.my_code() AS my_code)))) WITH CHECK ((( SELECT public.is_manager() AS is_manager) OR (owner_code = ( SELECT public.my_code() AS my_code))));


--
-- Name: intake; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.intake ENABLE ROW LEVEL SECURITY;

--
-- Name: intake intake_handle; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY intake_handle ON public.intake FOR UPDATE TO authenticated USING (( SELECT public.is_member() AS is_member)) WITH CHECK (( SELECT public.is_member() AS is_member));


--
-- Name: intake_keys; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.intake_keys ENABLE ROW LEVEL SECURITY;

--
-- Name: intake intake_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY intake_read ON public.intake FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));


--
-- Name: payment_field_defs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payment_field_defs ENABLE ROW LEVEL SECURITY;

--
-- Name: payment_field_defs payment_field_defs_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_field_defs_read ON public.payment_field_defs FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));


--
-- Name: payment_field_defs payment_field_defs_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_field_defs_write ON public.payment_field_defs TO authenticated USING (( SELECT public.is_manager() AS is_manager)) WITH CHECK (( SELECT public.is_manager() AS is_manager));


--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: profiles profiles_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_read ON public.profiles FOR SELECT TO authenticated USING (((id = ( SELECT auth.uid() AS uid)) OR ( SELECT public.is_admin() AS is_admin) OR (( SELECT public.is_manager() AS is_manager) AND (role <> 'ADMIN'::text))));


--
-- Name: signup_throttle; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.signup_throttle ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--



--
-- Name: FUNCTION _acc_caller(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public._acc_caller() FROM PUBLIC;


--
-- Name: FUNCTION _other_admins(p_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public._other_admins(p_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION app_settings_touch(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.app_settings_touch() FROM PUBLIC;


--
-- Name: FUNCTION approve_request(p_user uuid, p_role text, p_username text, p_display_name text, p_letter_code text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.approve_request(p_user uuid, p_role text, p_username text, p_display_name text, p_letter_code text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.approve_request(p_user uuid, p_role text, p_username text, p_display_name text, p_letter_code text) TO authenticated;


--
-- Name: FUNCTION bookings_guard_demo(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.bookings_guard_demo() FROM PUBLIC;


--
-- Name: FUNCTION bookings_guard_money(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.bookings_guard_money() FROM PUBLIC;


--
-- Name: FUNCTION bookings_touch(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.bookings_touch() FROM PUBLIC;


--
-- Name: FUNCTION dismiss_access_request(p_user uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.dismiss_access_request(p_user uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.dismiss_access_request(p_user uuid) TO authenticated;


--
-- Name: FUNCTION find_auth_user(p_email text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.find_auth_user(p_email text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.find_auth_user(p_email text) TO service_role;


--
-- Name: FUNCTION get_my_access(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_my_access() FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_my_access() TO authenticated;
GRANT ALL ON FUNCTION public.get_my_access() TO service_role;


--
-- Name: FUNCTION intake_key_create(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.intake_key_create() FROM PUBLIC;
GRANT ALL ON FUNCTION public.intake_key_create() TO service_role;
GRANT ALL ON FUNCTION public.intake_key_create() TO authenticated;


--
-- Name: FUNCTION intake_key_revoke(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.intake_key_revoke() FROM PUBLIC;
GRANT ALL ON FUNCTION public.intake_key_revoke() TO service_role;
GRANT ALL ON FUNCTION public.intake_key_revoke() TO authenticated;


--
-- Name: FUNCTION intake_key_status(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.intake_key_status() FROM PUBLIC;
GRANT ALL ON FUNCTION public.intake_key_status() TO service_role;
GRANT ALL ON FUNCTION public.intake_key_status() TO authenticated;


--
-- Name: FUNCTION intake_submit(p_body text, p_ts text, p_sig text, p_idem text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.intake_submit(p_body text, p_ts text, p_sig text, p_idem text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.intake_submit(p_body text, p_ts text, p_sig text, p_idem text) TO service_role;
GRANT ALL ON FUNCTION public.intake_submit(p_body text, p_ts text, p_sig text, p_idem text) TO anon;


--
-- Name: FUNCTION is_admin(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC;
GRANT ALL ON FUNCTION public.is_admin() TO authenticated;
GRANT ALL ON FUNCTION public.is_admin() TO service_role;


--
-- Name: FUNCTION is_manager(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.is_manager() FROM PUBLIC;
GRANT ALL ON FUNCTION public.is_manager() TO service_role;
GRANT ALL ON FUNCTION public.is_manager() TO authenticated;


--
-- Name: FUNCTION is_member(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.is_member() FROM PUBLIC;
GRANT ALL ON FUNCTION public.is_member() TO service_role;
GRANT ALL ON FUNCTION public.is_member() TO authenticated;


--
-- Name: FUNCTION list_access_requests(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.list_access_requests() FROM PUBLIC;
GRANT ALL ON FUNCTION public.list_access_requests() TO authenticated;


--
-- Name: FUNCTION list_accounts(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.list_accounts() FROM PUBLIC;
GRANT ALL ON FUNCTION public.list_accounts() TO authenticated;


--
-- Name: FUNCTION login_email(p_login text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.login_email(p_login text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.login_email(p_login text) TO anon;
GRANT ALL ON FUNCTION public.login_email(p_login text) TO authenticated;
GRANT ALL ON FUNCTION public.login_email(p_login text) TO service_role;


--
-- Name: FUNCTION my_code(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.my_code() FROM PUBLIC;
GRANT ALL ON FUNCTION public.my_code() TO service_role;
GRANT ALL ON FUNCTION public.my_code() TO authenticated;


--
-- Name: FUNCTION payment_field_defs_touch(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.payment_field_defs_touch() FROM PUBLIC;


--
-- Name: FUNCTION public_brand(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.public_brand() FROM PUBLIC;
GRANT ALL ON FUNCTION public.public_brand() TO service_role;
GRANT ALL ON FUNCTION public.public_brand() TO anon;
GRANT ALL ON FUNCTION public.public_brand() TO authenticated;


--
-- Name: FUNCTION remove_account(p_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.remove_account(p_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.remove_account(p_id uuid) TO authenticated;


--
-- Name: FUNCTION request_access(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.request_access() FROM PUBLIC;
GRANT ALL ON FUNCTION public.request_access() TO authenticated;


--
-- Name: FUNCTION signup_attempt(p_ip_hash text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.signup_attempt(p_ip_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.signup_attempt(p_ip_hash text) TO service_role;


--
-- Name: FUNCTION update_account(p_id uuid, p_display_name text, p_role text, p_letter_code text, p_is_active boolean); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.update_account(p_id uuid, p_display_name text, p_role text, p_letter_code text, p_is_active boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.update_account(p_id uuid, p_display_name text, p_role text, p_letter_code text, p_is_active boolean) TO authenticated;


--
-- Name: FUNCTION user_can_money(p_uid uuid, p_key text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.user_can_money(p_uid uuid, p_key text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.user_can_money(p_uid uuid, p_key text) TO service_role;
GRANT ALL ON FUNCTION public.user_can_money(p_uid uuid, p_key text) TO authenticated;


--
-- Name: FUNCTION username_available(p_username text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.username_available(p_username text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.username_available(p_username text) TO anon;
GRANT ALL ON FUNCTION public.username_available(p_username text) TO authenticated;


--
-- Name: FUNCTION username_taken(p_username text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.username_taken(p_username text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.username_taken(p_username text) TO service_role;


--
-- Name: TABLE app_settings; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.app_settings TO service_role;
GRANT SELECT,INSERT,UPDATE ON TABLE public.app_settings TO authenticated;


--
-- Name: TABLE bookings; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.bookings TO service_role;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.bookings TO authenticated;


--
-- Name: TABLE intake; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.intake TO service_role;
GRANT SELECT ON TABLE public.intake TO authenticated;


--
-- Name: COLUMN intake.status; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(status) ON TABLE public.intake TO authenticated;


--
-- Name: COLUMN intake.handled_at; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(handled_at) ON TABLE public.intake TO authenticated;


--
-- Name: COLUMN intake.handled_by; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(handled_by) ON TABLE public.intake TO authenticated;


--
-- Name: COLUMN intake.handled_as; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(handled_as) ON TABLE public.intake TO authenticated;


--
-- Name: TABLE intake_keys; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.intake_keys TO service_role;


--
-- Name: TABLE payment_field_defs; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.payment_field_defs TO service_role;
GRANT SELECT,INSERT,UPDATE ON TABLE public.payment_field_defs TO authenticated;


--
-- Name: TABLE profiles; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.profiles TO authenticated;
GRANT ALL ON TABLE public.profiles TO service_role;


--
-- Name: TABLE signup_throttle; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.signup_throttle TO service_role;


--
-- PostgreSQL database dump complete
--



insert into public.payment_field_defs (key, label, kind, order_no)
values ('agency_fee',
        jsonb_build_object('en','Agency Fee','ko','예약대행금','vi','Phí đại lý','zh','代订费','ja','代行料'),
        'amount', 1)
on conflict (key) do nothing;
