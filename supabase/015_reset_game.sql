-- Run after 014_approved_quiz_questions.sql.
-- Reset one game transactionally, preserving the room, players and settings.
begin;

create or replace function public.reset_room_game(p_code text)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
begin
  -- The same room lock is used by draws, minigames, responses and missions.
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) and host_id = auth.uid()
    for update;
  if not found then
    raise exception 'Somente o host pode reiniciar a partida';
  end if;

  -- Round-specific answers, items, secrets and contestants are cascaded.
  delete from public.game_rounds where room_id = target_room.id;
  delete from public.gift_rewards where room_id = target_room.id;
  delete from public.room_bonus_gifts where room_id = target_room.id;
  delete from public.room_bonus_finalists where room_id = target_room.id;
  delete from public.room_gifts where room_id = target_room.id;

  update public.rooms set
    stage = 'attention',
    gifts_drawn_at = null,
    finale_status = null,
    gift_revision = gift_revision + 1,
    game_revision = game_revision + 1
  where id = target_room.id
  returning * into target_room;

  return target_room;
end;
$$;

revoke all on function public.reset_room_game(text) from public, anon;
grant execute on function public.reset_room_game(text) to authenticated;

commit;
