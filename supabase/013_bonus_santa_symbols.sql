-- Run after 012_finale.sql. Only phase two uses the additional symbols.
begin;
alter table public.santa_commands drop constraint santa_commands_symbol_check;
alter table public.santa_commands add constraint santa_commands_symbol_check
  check (symbol in ('tree','gift','bell','star','snowman','candy'));
alter table public.santa_answers drop constraint santa_answers_symbol_check;
alter table public.santa_answers add constraint santa_answers_symbol_check
  check (symbol in ('tree','gift','bell','star','snowman','candy'));

create or replace function public.start_santa_command(p_round_id uuid, p_number integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  command_start timestamptz;
  command_end timestamptz;
  symbols text[];
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'santa_says' then raise exception 'Santa Says round not found'; end if;

  symbols := case when game.phase = 2 then array['tree','gift','bell','star','snowman','candy']
    else array['tree','gift','bell','star'] end;
  command_start := clock_timestamp() + (case when p_number = 1 then 3 else 2 end) * interval '1 second';
  command_end := command_start + greatest(case when game.phase = 2 then 1.6 else 2 end, (case when game.phase = 2 then 4 else 5 end) - (p_number - 1) * 0.35) * interval '1 second';
  insert into public.santa_commands (round_id, command_number, symbol, obey, starts_at, ends_at)
    values (game.id, p_number, symbols[1 + floor(random()*cardinality(symbols))::integer],
      p_number = 1 or random() < 0.65, command_start, command_end);

  update public.game_rounds set status = 'playing', starts_at = command_start, ends_at = command_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

create or replace function public.submit_santa_answer(p_round_id uuid, p_command_number integer, p_symbol text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  command public.santa_commands;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Santa Says round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'santa_says' or game.status <> 'playing' then return false; end if;
  select p.id into guest_id from public.santa_contestants c join public.players p on p.id = c.player_id
    where c.round_id = game.id and c.active and p.user_id = auth.uid();
  if not found then raise exception 'Only active players can answer'; end if;

  select * into command from public.santa_commands where round_id = game.id order by command_number desc limit 1;
  submitted := clock_timestamp();
  if p_command_number is distinct from command.command_number or
    submitted < command.starts_at or submitted >= command.ends_at then return false; end if;
  if p_symbol is null or not (p_symbol = any(case when game.phase = 2 then array['tree','gift','bell','star','snowman','candy'] else array['tree','gift','bell','star'] end)) then raise exception 'Choose a Christmas symbol'; end if;

  insert into public.santa_answers (round_id, command_number, player_id, symbol, submitted_at)
    values (game.id, command.command_number, guest_id, p_symbol, submitted)
    on conflict (round_id, command_number, player_id) do nothing;
  return true;
end;
$$;

commit;
