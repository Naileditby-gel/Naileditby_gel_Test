-- Correct the public social appointment path: use one narrowly scoped RPC.
-- Keep the original direct-table INSERT policy limited to undecided online requests.

drop policy if exists "public can submit undecided booking requests" on public.bookings;

create policy "public can submit undecided booking requests"
on public.bookings
for insert
to anon, authenticated
with check (
  status = 'pending'
  and total_design_price is null
  and deposit_amount is null
  and payment_deadline is null
  and payment_submitted_at is null
  and payment_reference is null
  and payment_method is null
  and deposit_status = 'pending'
);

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
set search_path = ''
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
  if p_service is null or p_service not in ('Minimal Design','Extra Design','Custom Set') then
    raise exception 'Please choose a valid nail service.';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtext(p_date::text),
    pg_catalog.hashtext(p_time::text)
  );

  if exists (
    select 1 from public.bookings b
    where b.appointment_date = p_date
      and b.appointment_time = p_time
      and b.status in ('pending','confirmed','scheduled')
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
    btrim(p_name),
    coalesce(nullif(btrim(coalesce(p_phone,'')), ''), ''),
    btrim(p_address),
    btrim(p_allergies),
    p_date,
    p_time,
    p_service,
    'scheduled',
    'pending',
    'social'
  )
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function public.create_social_scheduled_appointment(text,text,text,text,date,time,text) from public;
revoke execute on function public.create_social_scheduled_appointment(text,text,text,text,date,time,text) from authenticated;
grant execute on function public.create_social_scheduled_appointment(text,text,text,text,date,time,text) to anon;
