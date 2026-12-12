-- Accept free-form appointment time text while keeping server-side validation,
-- business-hour limits, owner blocks, and collision protection.
drop function if exists public.create_social_scheduled_appointment(text,text,text,text,date,time without time zone);

create function public.create_social_scheduled_appointment(
  p_name text,
  p_phone text,
  p_address text,
  p_allergies text,
  p_date date,
  p_time text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_id uuid;
  v_time time without time zone;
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
  if nullif(btrim(p_time), '') is null or char_length(btrim(p_time)) > 40 then
    raise exception 'Please enter an appointment time.';
  end if;

  begin
    v_time := btrim(p_time)::time without time zone;
  exception when others then
    raise exception 'Please enter a valid time, such as 7:30 PM or 19:30.';
  end;

  if not (
    (v_time >= time '08:00' and v_time < time '15:00')
    or (v_time >= time '18:00' and v_time < time '23:00')
  ) then
    raise exception 'Please choose a time within studio hours: 8:00 AM–3:00 PM or 6:00 PM–11:00 PM.';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtext(p_date::text),
    pg_catalog.hashtext(v_time::text)
  );

  if exists (
    select 1 from public.bookings b
    where b.appointment_date = p_date
      and b.appointment_time = v_time
      and (
        b.status in ('confirmed','scheduled')
        or (b.status = 'pending' and b.payment_deadline is not null)
      )
  ) then
    raise exception 'That exact appointment time is already booked. Please agree on another time with Gel.';
  end if;

  if exists (
    select 1 from public.owner_blocks ob
    where ob.block_date = p_date
      and (
        (ob.start_time is null and ob.end_time is null)
        or (v_time >= ob.start_time and v_time < ob.end_time)
      )
  ) then
    raise exception 'That appointment time is blocked. Please agree on another time with Gel.';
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
    v_time,
    'Service agreed directly with Gel',
    'scheduled',
    'pending',
    'social'
  )
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function public.create_social_scheduled_appointment(text,text,text,text,date,text) from public;
revoke execute on function public.create_social_scheduled_appointment(text,text,text,text,date,text) from authenticated;
grant execute on function public.create_social_scheduled_appointment(text,text,text,text,date,text) to anon;