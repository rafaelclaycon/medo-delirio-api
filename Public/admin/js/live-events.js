// What each event of the live section looks like, for the feed and the journeys.

const SCREENS = {
    sounds: 'as Vírgulas',
    episodes: 'os Episódios', reactions: 'as Reações', trends: 'as Tendências',
    personalTrends: 'as próprias tendências', you: 'a aba Você', songs: 'as Músicas',
    favorites: 'os Favoritos', folders: 'as Pastas', authors: 'os Autores',
    icons: 'os ícones do app', devices: 'os próprios aparelhos',
};
const GAMES = { whoseFace: 'De quem é essa fuça?', whoseVoice: 'Eu já ouvi essa voz antes…' };

const sounds = (count) => (count === '1' ? '1 som' : `${count ?? 'vários'} sons`);

/** Per kind: an emoji, a color, what comes after "Alguém", and the name it's about. */
export const KINDS = {
    viewedScreen: ['👀', 's1', (s) => `abriu ${SCREENS[s] ?? 'uma tela'}`],
    viewedEpisode: ['📻', 's7', () => 'abriu o episódio', (s) => s],
    playedEpisode: ['🎧', 's7', () => 'deu play no episódio', (s) => s],
    finishedEpisode: ['✅', 's7', () => 'ouviu até o fim o episódio', (s) => s],
    bookmarkedEpisode: ['🔖', 's7', () => 'marcou um momento de um episódio'],
    sharedEpisode: ['📤', 's3', () => 'compartilhou um episódio'],
    tappedChapter: ['📑', 's7', () => 'pulou para o capítulo', (s) => s],
    readTranscript: ['📝', 's7', () => 'abriu a transcrição de um episódio'],
    sharedClip: ['✂️', 's3', () => 'compartilhou um clipe'],
    viewedReaction: ['🎭', 's5', () => 'abriu a reação', (s) => s],
    pinnedReaction: ['📌', 's5', () => 'fixou a reação', (s) => s],
    sharedReaction: ['📤', 's3', () => 'compartilhou uma reação'],
    viewedAuthor: ['👤', 's1', () => 'abriu os sons de', (s) => s],
    viewedFolder: ['📂', 's4', () => 'abriu uma pasta'],
    playedSound: ['📢', 's2', () => 'tocou', (s) => s],
    playedSong: ['🎵', 's2', () => 'tocou a música', (s) => s],
    sharedSound: ['📤', 's3', () => 'compartilhou', (s) => s],
    sharedSong: ['📤', 's3', () => 'compartilhou a música', (s) => s],
    sharedVideo: ['🎬', 's3', () => 'compartilhou em vídeo', (s) => s],
    playedRandomSound: ['🎲', 's2', () => 'tocou um som aleatório', (s) => s],
    playedWidgetSound: ['🔊', 's2', () => 'tocou um som pelo widget'],
    favoritedSounds: ['⭐️', 's4', (s) => `favoritou ${sounds(s)}`],
    addedSoundsToFolder: ['📁', 's4', (s) => `guardou ${sounds(s)} numa pasta`],
    startedGame: ['🎮', 's6', () => 'começou a jogar', (s) => GAMES[s] ?? s],
    finishedGame: ['🏁', 's6', () => 'terminou uma partida de', (s) => GAMES[s] ?? s],
    sharedGameResult: ['🏆', 's3', () => 'compartilhou o resultado de', (s) => GAMES[s] ?? s],
    sharedMonthlyStats: ['📊', 's3', () => 'compartilhou os números do mês'],
    openedNotification: ['🔔', 's1', () => 'abriu uma notificação'],
    openedApp: ['🚪', 's1', () => 'entrou no app'],
    leftApp: ['👋', 's1', () => 'saiu do app'],
    searched: ['🔍', 's1', () => 'buscou', (s) => `“${s}”`],
    searchedWithoutResults: ['🤷', 's2', () => 'buscou e não achou', (s) => `“${s}”`],
    startedElectionActivity: ['🗳️', 's1', () => 'começou a acompanhar a apuração'],
};

export function ago(date) {
    const seconds = Math.max(0, Math.round((Date.now() - date) / 1000));
    if (seconds < 5) return 'agora';
    if (seconds < 60) return `há ${seconds} s`;
    if (seconds < 3600) return `há ${Math.floor(seconds / 60)} min`;
    return `há ${Math.floor(seconds / 3600)} h`;
}
