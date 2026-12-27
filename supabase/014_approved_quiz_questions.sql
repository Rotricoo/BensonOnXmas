-- Run after 013_bonus_santa_symbols.sql.
-- Approved questions only for new quizzes, preserving historical answers.
begin;

alter table public.quiz_question_bank
  add column approved boolean not null default false;

insert into public.quiz_question_bank (category, question, options, correct_answer, difficulty, approved) values
  -- Natal: two questions at each difficulty.
  ('natal', 'Em qual país existe a tradição de comer KFC no Natal?', array['Coreia do Sul', 'Japão', 'China', 'Tailândia'], 'Japão', 1, true),
  ('natal', 'Em Esqueceram de Mim, para onde viaja a família de Kevin?', array['Londres', 'Roma', 'Paris', 'Berlim'], 'Paris', 1, true),
  ('natal', 'Em qual país surgiu a música Noite Feliz?', array['Alemanha', 'Suíça', 'Áustria', 'Noruega'], 'Áustria', 2, true),
  ('natal', 'Em qual país fica Rovaniemi, conhecida como a terra do Papai Noel?', array['Suécia', 'Finlândia', 'Islândia', 'Dinamarca'], 'Finlândia', 2, true),

  -- Pop Culture: three possibilities per phase.
  ('pop', 'Qual é o nome do rato protagonista de Ratatouille?', array['Linguini', 'Emile', 'Remy', 'Gusteau'], 'Remy', 1, true),
  ('pop', 'Qual personagem cria os uniformes dos super-heróis em Os Incríveis?', array['Violeta', 'Helen', 'Edna Moda', 'Mirage'], 'Edna Moda', 1, true),
  ('pop', 'Em Monstros S.A., qual é o apelido da menininha?', array['Lilo', 'Dora', 'Boo', 'Bonnie'], 'Boo', 1, true),
  ('pop', 'Qual é o nome do colar azul do filme Titanic?', array['Estrela do Mar', 'Coração do Oceano', 'Lágrima Azul', 'Diamante do Atlântico'], 'Coração do Oceano', 2, true),
  ('pop', 'Qual espécie de peixe é a Dory?', array['Peixe-palhaço', 'Baiacu', 'Cirurgião-azul', 'Peixe-anjo'], 'Cirurgião-azul', 2, true),
  ('pop', 'Qual é o nome da cafeteria de Friends?', array['Coffee House', 'Central Perk', 'The Daily Grind', 'Central Café'], 'Central Perk', 2, true),

  -- Austrália: two questions at each difficulty.
  ('australia', 'Qual animal aparece ao lado do canguru no brasão australiano?', array['Coala', 'Dingo', 'Emu', 'Ornitorrinco'], 'Emu', 1, true),
  ('australia', 'Qual animal australiano faz cocô em formato de cubo?', array['Dingo', 'Quokka', 'Wombat', 'Ornitorrinco'], 'Wombat', 1, true),
  ('australia', 'Qual foi a primeira cidade australiana a sediar as Olimpíadas?', array['Sydney', 'Perth', 'Melbourne', 'Brisbane'], 'Melbourne', 2, true),
  ('australia', 'Qual animal aparece na moeda australiana de cinco centavos?', array['Coala', 'Canguru', 'Equidna', 'Wombat'], 'Equidna', 2, true),

  -- Brasil: three regular questions and two for the harder phase.
  ('brasil', 'Qual foi a primeira capital do Brasil colonial?', array['Rio de Janeiro', 'São Paulo', 'Recife', 'Salvador'], 'Salvador', 1, true),
  ('brasil', 'Qual destes países não faz fronteira com o Brasil?', array['Bolívia', 'Colômbia', 'Chile', 'Peru'], 'Chile', 1, true),
  ('brasil', 'Quem foi o primeiro astronauta brasileiro?', array['Santos Dumont', 'Ayrton Senna', 'Marcos Pontes', 'José Bonifácio'], 'Marcos Pontes', 1, true),
  ('brasil', 'Quem pintou o quadro Abaporu?', array['Anita Malfatti', 'Portinari', 'Tarsila do Amaral', 'Di Cavalcanti'], 'Tarsila do Amaral', 2, true),
  ('brasil', 'Quem compôs Garota de Ipanema?', array['Caetano e Gil', 'Tom Jobim e Vinicius de Moraes', 'Roberto e Erasmo Carlos', 'Chico Buarque e Djavan'], 'Tom Jobim e Vinicius de Moraes', 2, true);

-- Validate the complete two-phase bank before activating the new selection.
do $$
begin
  if (select count(*) from public.quiz_question_bank where approved) <> 19
    or exists (
      select category.name, phase.number
      from unnest(array['natal','pop','australia','brasil']) as category(name)
      cross join generate_series(1,2) as phase(number)
      where (
        select count(*) from public.quiz_question_bank bank
        where bank.approved and bank.category = category.name and bank.difficulty = phase.number
      ) < 2
    ) then
    raise exception 'O banco precisa de duas perguntas aprovadas por categoria e fase';
  end if;
end;
$$;

create or replace function public.start_quiz_question(p_round_id uuid, p_number integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  selected public.quiz_question_bank;
  shuffled_options text[];
  question_start timestamptz;
  question_end timestamptz;
  use_approved_bank boolean;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'christmas_quiz' then raise exception 'Quiz round not found'; end if;

  -- A quiz already underway finishes with the same bank it started with.
  select coalesce((
    select bank.approved from public.quiz_questions q
      join public.quiz_question_bank bank on bank.id = q.question_id
      where q.round_id = game.id and q.question_number = 1
  ), true) into use_approved_bank;

  select bank.* into selected from public.quiz_question_bank bank
    where bank.approved = use_approved_bank and bank.difficulty = game.phase and bank.category = (array['natal','pop','australia','brasil'])[1 + (p_number - 1) / 2]
      and not exists (select 1 from public.quiz_questions q
      join public.game_rounds played on played.id = q.round_id
      where played.room_id = game.room_id and q.question_id = bank.id)
    order by random() limit 1;
  if not found then raise exception 'Não há perguntas suficientes para esta categoria'; end if;

  select array_agg(choice order by random()) into shuffled_options from unnest(selected.options) as choice;
  question_start := clock_timestamp() + interval '3 seconds';
  question_end := question_start + (case when game.phase = 2 then 9 else 12 end) * interval '1 second';

  insert into public.quiz_questions (round_id, question_number, question_id, options, correct_option, starts_at, answer_ends_at)
    values (game.id, p_number, selected.id, shuffled_options,
      array_position(shuffled_options, selected.correct_answer), question_start, question_end);

  update public.game_rounds set status = 'playing', starts_at = question_start, ends_at = question_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

commit;
