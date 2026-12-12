-- Social media appointments: direct Scheduled records without entering the deposit workflow.
-- This migration is additive and preserves the existing online-booking confirmation safeguards.

alter table public.bookings
  add column if not exists allergy_information text,
  add column if not exists booking_source text not null default 'online';

alter table public.bookings
  drop constraint if exists bookings_status_check;
alter table public.bookings
  add constraint bookings_status_check
  check (status = any (array['pending','confirmed','scheduled','rejected','cancelled','completed','expired']));

alter table public.bookings
  drop constraint if exists bookings_booking_source_check;
alter table public.bookings
  add constraint bookings_booking_source_check
  check (booking_source = any (array['online','social']));

create or replace function public.prevent_double_booking_slot()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if new.status in ('pending', 'confirmed', 'scheduled') then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtext(new.appointment_date::text),
      pg_catalog.hashtext(new.appointment_time::text)
    );

    if exists (
      select 1
      from public.bookings b
      where b.appointment_date = new.appointment_date
        and b.appointment_time = new.appointment_time
        and b.status in ('pending', 'confirmed', 'scheduled')
        and b.id <> new.id
        and (
          b.status in ('confirmed', 'scheduled')
          or (b.status = 'pending' and b.payment_deadline is not null)
        )
    ) then
      raise exception 'This appointment slot is no longer available. Please choose another date or time.'
        using errcode = '23505';
    end if;
  end if;
  return new;
end;
$function$;

create or replace function public.validate_booking_reserved_slot()
returns trigger
language plpgsql
security definer
set search_path = 'public'
as $function$
begin
  if (
    (new.payment_deadline is not null and (tg_op = 'INSERT' or old.payment_deadline is distinct from new.payment_deadline))
    or (new.status in ('confirmed','scheduled') and (tg_op = 'INSERT' or old.status is distinct from new.status))
  ) then
    if exists (
      select 1
      from public.owner_blocks ob
      where ob.block_date = new.appointment_date
        and (
          (ob.start_time is null and ob.end_time is null)
          or (new.appointment_time >= ob.start_time and new.appointment_time < ob.end_time)
        )
    ) then
      raise exception 'This appointment time is blocked. Please choose another slot.';
    end if;
  end if;

  if new.status = 'confirmed' and (tg_op = 'INSERT' or old.status is distinct from new.status) then
    if new.deposit_status <> 'paid' then
      raise exception 'Payment must be verified before confirming this appointment.';
    end if;
    if new.total_design_price is null or new.deposit_amount is null or new.deposit_amount <= 0 or new.deposit_amount > new.total_design_price then
      raise exception 'A valid total price and deposit are required before confirmation.';
    end if;
  end if;

  return new;
end;
$function$;

create or replace function public.get_public_booking_availability(p_date date)
returns table(appointment_time time without time zone)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform public.expire_unpaid_booking_requests();

  return query
  with slots(appointment_time) as (
    values
      ('08:00'::time), ('10:00'::time), ('12:00'::time), ('14:00'::time),
      ('16:00'::time), ('18:00'::time), ('20:00'::time), ('21:00'::time)
  )
  select s.appointment_time
  from slots s
  where exists (
    select 1 from public.bookings b
    where b.appointment_date = p_date
      and b.appointment_time = s.appointment_time
      and (
        b.status in ('confirmed','scheduled')
        or (b.status = 'pending' and b.payment_deadline is not null)
      )
  )
  or exists (
    select 1 from public.owner_blocks ob
    where ob.block_date = p_date
      and (
        (ob.start_time is null and ob.end_time is null)
        or (s.appointment_time >= ob.start_time and s.appointment_time < ob.end_time)
      )
  )
  order by s.appointment_time;
end;
$function$;

create or replace function public.create_social_scheduled_appointment(
  p_name text,
  p_phone text,
  p_address text,
  p_allergies text,
  p_date date,
  p_time time without time zone,
  p_service text
)
returns uuid
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_id uuid;
begin
  if nullif(btrim(p_name), '') is null or char_length(btrim(p_name)) > 120 then
    raise exception 'Please enter the client’s full name.';
  end if;
  if nullif(btrim(p_address), '') is null or char_length(btrim(p_address)) > 300 then
    raise exception 'Please enter the client’s address.';
  end if;
  if nullif(btrim(p_allergies), '') is null or char_length(btrim(p_allergies)) > 2000 then
    raise exception 'Please provide allergy information. Enter “None” if there are no known allergies.';
  end if;
  if p_phone is not null and char_length(btrim(p_phone)) > 40 then
    raise exception 'Please check the phone number.';
  end if;
  if p_date is null or p_date < current_date then
    raise exception 'Please choose a valid future appointment date.';
  end if;
  if p_time is null or p_time not in (
    '08:00'::time, '10:00'::time, '12:00'::time, '14:00'::time,
    '16:00'::time, '18:00'::time, '20:00'::time, '21:00'::time
  ) then
    raise exception 'Please choose one of the available appointment times.';
  end if;
  if p_service not in ('Minimal Design','Extra Design','Custom Set') then
    raise exception 'Please choose a valid nail service.';
  end if;

  perform pg_advisory_xact_lock(
    hashtext(p_date::text),
    hashtext(p_time::text)
  );

  if exists (
    select 1 from public.bookings b
    where b.appointment_date = p_date
      and b.appointment_time = p_time
      and (
        b.status in ('confirmed','scheduled')
        or (b.status = 'pending' and b.payment_deadline is not null)
      )
  ) then
    raise exception 'This appointment time is no longer available. Please choose another date or time.';
  end if;

  if exists (
    select 1 from public.owner_blocks ob
    where ob.block_date = p_date
      and (
        (ob.start_time is null and ob.end_time is null)
        or (p_time >= ob.start_time and p_time < ob.end_time)
      )
  ) then
    raise exception 'This appointment time is blocked. Please choose another time.';
  end if;

  insert into public.bookings (
    name, phone, customer_address, allergy_information,
    appointment_date, appointment_time, service,
    status, deposit_status, booking_source
  ) values (
    btrim(p_name), nullif(btrim(coalesce(p_phone,'')), ''),
    btrim(p_address), btrim(p_allergies),
    p_date, p_time, p_service,
    'scheduled', 'pending', 'social'
  )
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function public.create_social_scheduled_appointment(text,text,text,text,date,time,text) from public;
grant execute on function public.create_social_scheduled_appointment(text,text,text,text,date,time,text) to anon, authenticated;
