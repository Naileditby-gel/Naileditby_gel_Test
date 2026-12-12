-- The social-media form no longer asks the client to select a service.
-- The service has already been agreed directly with Gel; retain a descriptive
-- internal value in the existing non-null bookings.service column.

drop function if exists public.create_social_scheduled_appointment(text,text,text,text,date,time without time zone,text);

create function public.create_social_scheduled_appointment(
  p_name text,
  p_phone text,
  p_address text,
  p_allergies text,
  p_date date,
  p_time time without time zone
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

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtext(p_date::text),
    pg_catalog.hashtext(p_time::text)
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
    btrim(p_name),
    coalesce(nullif(btrim(coalesce(p_phone,'')), ''), ''),
    btrim(p_address),
    btrim(p_allergies),
    p_date,
    p_time,
    'Service agreed directly with Gel',
    'scheduled',
    'pending',
    'social'
  )
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function public.create_social_scheduled_appointment(text,text,text,text,date,time without time zone) from public;
revoke execute on function public.create_social_scheduled_appointment(text,text,text,text,date,time without time zone) from authenticated;
grant execute on function public.create_social_scheduled_appointment(text,text,text,text,date,time without time zone) to anon;
