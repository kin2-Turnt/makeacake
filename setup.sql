-- Run once in Supabase > SQL Editor. Then change the email on the next insert to hers.
create table bakers(email text primary key);
insert into bakers values ('baker@example.com');
create table settings(id int primary key check(id=1), data jsonb not null);
insert into settings values (1,'{}');
create table orders(
  id uuid primary key default gen_random_uuid(), created timestamptz default now(),
  name text not null, phone text not null, email text, area text not null,
  due timestamptz not null, details jsonb not null, notes text, mpesa text,
  status text not null default 'pending' check(status in('pending','confirmed','delivered','cancelled')));
create table reviews(
  id uuid primary key default gen_random_uuid(), created timestamptz default now(),
  name text not null, phone text not null, stars int not null check(stars between 1 and 5),
  body text not null check(length(body)<1000), approved boolean not null default false);

create function is_baker() returns boolean language sql security definer set search_path=public as
$$ select exists(select 1 from bakers where email = auth.jwt()->>'email') $$;

create function week_count(d timestamptz) returns int language sql security definer set search_path=public as
$$ select count(*)::int from orders where status in('confirmed','delivered')
   and date_trunc('week', due at time zone 'Africa/Nairobi') = date_trunc('week', d at time zone 'Africa/Nairobi') $$;

create function check_order() returns trigger language plpgsql security definer set search_path=public as $$
declare s jsonb; mx int; hrs int;
begin
  select data into s from settings where id=1;
  mx := coalesce((s->>'maxPerWeek')::int,4); hrs := coalesce((s->>'noticeHours')::int,48);
  if tg_op='INSERT' and not is_baker() then
    if new.status<>'pending' then raise exception 'Invalid status'; end if;
    if new.due < now() + make_interval(hours=>hrs) then raise exception 'That date is too soon'; end if;
    if week_count(new.due) >= mx then raise exception 'That week is fully booked'; end if;
  end if;
  if tg_op='UPDATE' then
    if new.status='confirmed' and old.status<>'confirmed' then
      perform pg_advisory_xact_lock(1);
      if week_count(new.due) >= mx then raise exception 'That week is fully booked'; end if;
    end if;
  end if;
  return new;
end $$;
create trigger order_rules before insert or update on orders for each row execute function check_order();

-- only people with a confirmed or delivered order can leave a review
create function check_review() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if not exists(select 1 from orders where status in('confirmed','delivered')
    and right(regexp_replace(phone,'\D','','g'),9)=right(regexp_replace(new.phone,'\D','','g'),9))
  then raise exception 'Use the phone number you ordered with'; end if;
  new.approved := false; return new;
end $$;
create trigger review_rules before insert on reviews for each row execute function check_review();

create view public_reviews as select name,stars,body,created from reviews where approved;
grant select on public_reviews to anon, authenticated;

alter table bakers enable row level security;
alter table settings enable row level security;
alter table orders enable row level security;
alter table reviews enable row level security;
create policy a on settings for select using(true);
create policy b on settings for update using(is_baker());
create policy c on orders for insert with check(true);
create policy d on orders for all using(is_baker()) with check(is_baker());
create policy e on reviews for insert with check(true);
create policy f on reviews for all using(is_baker()) with check(is_baker());
