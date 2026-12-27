import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY as string | undefined

export const supabase = url && key ? createClient(url, key) : null

export function requireSupabase() {
  if (!supabase) {
    throw new Error('Supabase não configurado. Adicione a URL e a chave pública ao .env.local.')
  }
  return supabase
}

let pendingSignIn: Promise<string> | null = null

// Guests get a temporary account on this device without filling in a login form.
export async function getUserId(): Promise<string> {
  const client = requireSupabase()
  if (!pendingSignIn) {
    pendingSignIn = (async () => {
      const { data, error } = await client.auth.getSession()
      if (error) throw error
      if (data.session) return data.session.user.id

      const result = await client.auth.signInAnonymously()
      if (result.error) throw result.error
      if (!result.data.user) throw new Error('Não foi possível iniciar sua sessão.')
      return result.data.user.id
    })().finally(() => {
      pendingSignIn = null
    })
  }
  return pendingSignIn
}

const errorTranslations: Record<string, string> = {
  'Room not found': 'Sala não encontrada.',
  'Room access required': 'Você precisa entrar na sala.',
  'Sign-in required': 'Não foi possível iniciar a sessão.',
  'This room is full': 'Esta sala está cheia.',
  'The host does not play as a guest': 'O host não pode entrar como jogador nesta sessão.',
  'Wait for the host to open the Christmas Lounge': 'Aguarde o host abrir o lounge.',
  'The gift draw has already started. Ask the host for help.': 'O sorteio já começou. Peça ajuda ao host.',
  'At least one player must join before the draw': 'Aguarde pelo menos um jogador entrar.',
  'There are not enough gifts': 'Não há presentes suficientes.',
  'At least two players are required': 'São necessários pelo menos dois jogadores.',
  'At least two players are required for a gift mission': 'São necessários pelo menos dois jogadores para a missão.',
  'Draw the gifts first': 'Sorteie os presentes primeiro.',
  'Open the Christmas Lounge first': 'Abra o Christmas Lounge primeiro.',
  'Finish the current minigame first': 'Termine o minigame atual primeiro.',
  'Finish the current gift mission first': 'Termine a missão atual primeiro.',
  'Finish the current mission first': 'Termine a missão atual primeiro.',
  'Let the roulette finish first': 'Aguarde a roleta terminar.',
  'All configured rounds have been played': 'Todas as rodadas foram concluídas.',
  'No more minigames are available yet': 'Todos os minigames disponíveis foram jogados.',
  'Minigame not found': 'Minigame não encontrado.',
  'Memory game not found': 'Christmas Memory não encontrado.',
  'Gift Catch round not found': 'Gift Catch não encontrado.',
  'Bomb round not found': 'Pass the Bomb não encontrado.',
  'Santa Says round not found': 'Santa Says não encontrado.',
  'Quiz round not found': 'Christmas Quiz não encontrado.',
  'No quiz questions remaining': 'Não há mais perguntas disponíveis.',
  'Mission not found': 'Missão não encontrada.',
  'Mission is already in progress': 'A missão já está em andamento.',
  'Only the winner can make this choice': 'Somente o vencedor pode escolher.',
  'Choose another player': 'Escolha outro jogador.',
  'Choose another active player': 'Escolha outro jogador ativo.',
  'Select two different players': 'Selecione dois jogadores diferentes.',
  'Choose two different players other than yourself': 'Escolha dois jogadores diferentes.',
  'That player does not have a gift': 'Esse jogador não tem presente.',
  'First player has no gift': 'O primeiro jogador não tem presente.',
  'Second player has no gift': 'O segundo jogador não tem presente.',
  'Select a player who has a gift': 'Selecione um jogador que tenha presente.',
  'Choose whether to swap or keep the present': 'Escolha trocar ou manter o presente.',
  'Confirm when you finish peeking': 'Confirme quando terminar de espiar.',
  'A mission action is required': 'Escolha uma ação.',
  'Invalid mission action': 'Ação inválida para a missão.',
  'Only the room host can change the stage': 'Somente o host pode mudar a etapa.',
  'Only the room host can draw the gifts': 'Somente o host pode sortear os presentes.',
  'Only the host can spin the roulette': 'Somente o host pode girar a roleta.',
  'Only the host can start a minigame': 'Somente o host pode iniciar um minigame.',
  'Only active players can answer': 'Somente jogadores ativos podem responder.',
  'Only active players can pass the bomb': 'Somente jogadores ativos podem passar a bomba.',
  'Only players can answer the quiz': 'Somente jogadores podem responder ao quiz.',
  'Only players can submit a guess': 'Somente jogadores podem enviar palpites.',
  'Only players can submit a sequence': 'Somente jogadores podem enviar sequências.',
  'Only players can catch gifts': 'Somente jogadores podem pegar presentes.',
  'This game is not accepting answers': 'Este minigame não está aceitando respostas.',
  'This game is not accepting guesses': 'Este minigame não está aceitando palpites.',
  'This game is not accepting catches': 'Este minigame não está aceitando capturas.',
  'This minigame is not ready yet': 'Este minigame ainda não está disponível.',
  'Choose a Christmas symbol': 'Escolha um símbolo natalino.',
  'Choose a whole number from 1 to 100': 'Escolha um número inteiro de 1 a 100.',
  'Choose one of the four answers': 'Escolha uma das quatro respostas.',
  'Submit the complete sequence using the four Christmas symbols': 'Envie a sequência completa com os quatro símbolos.',
  'Wait for the countdown': 'Aguarde a contagem regressiva.',
  'Wait for the sequence to disappear': 'Aguarde a sequência desaparecer.',
  'That memory level has ended': 'Este nível já terminou.',
  'Item not found': 'Item não encontrado.',
  'That item has not started falling yet': 'Este item ainda não começou a cair.',
  'That item is no longer available': 'Este item não está mais disponível.',
  'You are out of this minigame': 'Você foi eliminado deste minigame.',
  'You have been eliminated': 'Você foi eliminado.',
  'Time is up': 'Tempo esgotado.',
  'Failed to fetch': 'Falha de conexão. Tente novamente.',
  'NetworkError when attempting to fetch resource.': 'Falha de conexão. Tente novamente.',
}

export function errorMessage(error: unknown) {
  const message = error && typeof error === 'object' && 'message' in error ? String(error.message) : String(error)
  return errorTranslations[message] ?? message
}
