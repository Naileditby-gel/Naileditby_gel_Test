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
      and b.status in ('pending','confirmed','scheduled')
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

drop policy if exists "public can submit undecided booking requests" on public.bookings;

create policy "public can submit undecided booking requests"
on public.bookings
for insert
to anon, authenticated
with check (
  (
    status = 'pending'
    and total_design_price is null
    and deposit_amount is null
    and payment_deadline is null
    and payment_submitted_at is null
    and payment_reference is null
    and payment_method is null
    and deposit_status = 'pending'
  )
  or
  (
    status = 'scheduled'
    and booking_source = 'social'
    and nullif(btrim(name), '') is not null
    and char_length(btrim(name)) <= 120
    and nullif(btrim(customer_address), '') is not null
    and char_length(btrim(customer_address)) <= 300
    and nullif(btrim(allergy_information), '') is not null
    and char_length(btrim(allergy_information)) <= 2000
    and (phone is null or char_length(btrim(phone)) <= 40)
    and appointment_date >= current_date
    and appointment_time in (
      '08:00'::time, '10:00'::time, '12:00'::time, '14:00'::time,
      '16:00'::time, '18:00'::time, '20:00'::time, '21:00'::time
    )
    and service in ('Minimal Design','Extra Design','Custom Set')
    and total_design_price is null
    and deposit_amount is null
    and payment_deadline is null
    and payment_submitted_at is null
    and payment_reference is null
    and payment_method is null
    and deposit_verified_at is null
    and payment_proof_path is null
    and expired_at is null
    and customer_email is null
    and customer_user_id is null
    and notes is null
    and inspo_files = '[]'::jsonb
    and status_reason is null
    and customer_message is null
    and deposit_status = 'pending'
  )
);
