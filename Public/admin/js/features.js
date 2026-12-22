// Por Funcionalidade: the same numbers as MedoHelper's FeatureAnalyticsView, plus what
// people search for. The Retrospectiva and the searches across the top, the games,
// episodes, Share Clip and chapters in columns, and election night ("Apuração ao Vivo")
// across the bottom.

import { api } from './api.js';
import { lineChart, multiLineChart, rankedBars, stackedBars, stackedColumnChart, OTHER } from './charts.js';
import { add, h } from './dom.js';
import * as fmt from './format.js';
import { caveats, countList, empty, miniTiles, screen, section, segmented, source } from './page.js';

// MARK: - Small helpers

const decimal = (n, digits = 2) => n.toLocaleString('pt-BR', { minimumFractionDigits: digits, maximumFractionDigits: digits });
/** A share of a total, as "(12%)". */
const ofTotal = (count, total) => `(${Math.round(fmt.share(count, total))}%)`;

/** A smaller card inside a feature's card. */
function panel(title, note, ...content) {
    return h('div', { class: 'panel' },
        h('h4', null, title),
        note ? h('p', { class: 'note' }, note) : null,
        content,
    );
}

/** One point per day, for the 30-day charts the episode features share. */
function dailyChart(days, { label, unit, slot = 's1', median = false, weekMarks = false }) {
    const sorted = [...days].sort((a, b) => a.date.localeCompare(b.date)).map((day) => ({ ...day, when: fmt.parseDay(day.date) }));
    const middle = fmt.median(sorted.map((day) => day.value).filter((value) => value > 0));
    return lineChart(
        sorted.map((day) => ({
            t: day.when.getTime(), y: day.value,
            tick: fmt.dayShort(day.when), title: fmt.dayLong(day.when), value: `${fmt.int(day.value)} ${unit}`,
        })),
        {
            label,
            slot,
            height: 180,
            reference: median && middle > 0 ? { y: middle, label: `Mediana: ${fmt.int(middle)}` } : null,
            marks: weekMarks ? sorted.flatMap((day) => {
                const letter = { 0: 'D', 5: 'S' }[day.when.getDay()];
                return letter ? [{ t: day.when.getTime(), label: letter }] : [];
            }) : [],
            table: { columns: ['Dia', unit[0].toUpperCase() + unit.slice(1)], rows: sorted.map((day) => [fmt.dayLong(day.when), fmt.int(day.value)]) },
        },
    );
}

/** Days from the API's UTC day strings, for multi-line charts. */
function daySteps(days) {
    return days.map((day) => {
        const when = fmt.parseDay(day.date);
        return { t: when.getTime(), tick: fmt.dayShort(when), title: fmt.dayLong(when) };
    });
}

// MARK: - Brasília time, for election night

const BRASILIA = 'America/Sao_Paulo';
const brasiliaTime = new Intl.DateTimeFormat('pt-BR', { timeZone: BRASILIA, hour: '2-digit', minute: '2-digit' });
const brasiliaHour = new Intl.DateTimeFormat('pt-BR', { timeZone: BRASILIA, hour: '2-digit' });
const brasiliaDay = new Intl.DateTimeFormat('pt-BR', { timeZone: BRASILIA, day: '2-digit', month: '2-digit' });

/** Midnight in Brasília today. Brazil has had no daylight saving time since 2019. */
function brasiliaMidnight(now = new Date()) {
    const local = new Date(now.getTime() - 3 * 3600_000);
    return new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate()) + 3 * 3600_000);
}

/** Election nights: from the start of the count, 17h in Brasília, to 3h the next day. */
const ELECTION_PERIODS = [
    { id: 'today', label: 'Hoje', window: (now) => ({ since: brasiliaMidnight(now), until: now }) },
    { id: '24h', label: 'Últimas 24h', window: (now) => ({ since: new Date(now - 24 * 3600_000), until: now }) },
    { id: '7d', label: 'Últimos 7 dias', window: (now) => ({ since: new Date(now - 7 * 24 * 3600_000), until: now }), hourly: true },
    { id: 'round1', label: '04/10', window: () => ({ since: new Date('2026-10-04T20:00:00Z'), until: new Date('2026-10-05T06:00:00Z') }) },
    { id: 'round2', label: '25/10', window: () => ({ since: new Date('2026-10-25T20:00:00Z'), until: new Date('2026-10-26T06:00:00Z') }) },
];

// MARK: - The games' names

const GAME_NAMES = { whoseFace: 'De quem é essa fuça?', whoseVoice: 'Eu já ouvi essa voz antes…' };
const SHARE_FORMATS = { square: 'Formato quadrado', stories: 'Formato stories' };
const SHARE_DESTINATIONS = {
    'com.burbn.instagram.shareextension': 'Instagram',
    'net.whatsapp.WhatsApp.ShareExtension': 'WhatsApp',
    'com.apple.UIKit.activity.SaveToCameraRoll': 'Salvar imagem',
    'com.apple.UIKit.activity.Message': 'Mensagens',
    'com.apple.UIKit.activity.CopyToPasteboard': 'Copiar',
    'com.apple.UIKit.activity.AirDrop': 'AirDrop',
    'com.apple.UIKit.activity.Mail': 'Mail',
    'com.atebits.Tweetie2.ShareExtension': 'X',
    'ph.telegra.Telegraph.Share': 'Telegram',
    'com.facebook.Facebook.ShareExtension': 'Facebook',
    unknown: 'Desconhecido',
};

// MARK: - The Retrospectiva's names

const RETRO_PAGES = {
    loading: 'Carregando', intro: 'Abertura', shares: 'Compartilhamentos', topAuthor: 'Autor',
    topSound3: 'Top 3', topSound2: 'Top 2', topSound1: 'Top 1', listening: 'Episódios ouvidos',
    topEpisode: 'Episódio favorito', habits: 'Hábitos', share: 'Compartilhar',
};
const CLOSE_REASONS = [
    { key: 'closeButton', name: 'Botão fechar', slot: 's1' },
    { key: 'swipeDown', name: 'Deslizou para baixo', slot: 's2' },
    { key: 'tappedPastEnd', name: 'Tocou depois do fim', slot: 's3' },
    { key: 'other', name: 'Outro', slot: OTHER },
];

// MARK: - The page

export function featuresPage() {
    let gamesWindow = 30;
    let searchesWindow = 30;
    let electionPeriod = ELECTION_PERIODS[0];

    const sources = {
        retro: source(() => api.get('v4/retro2026-analytics')),
        searches: source(() => api.get(`v4/search-terms?days=${searchesWindow}`)),
        games: source(() => api.get(`v4/games-analytics?days=${gamesWindow}`)),
        episodes: source(() => api.get('v4/episode-analytics')),
        transcripts: source(loadTranscripts),
        shareClip: source(() => api.get('v4/share-clip-analytics')),
        chapters: source(() => api.get('v4/chapters-usage-analytics')),
        election: source(() => loadElection(electionPeriod)),
    };

    const retro = section('Retrospectiva 2026', sources.retro, (data, body, self) => {
        const since = data.firstEventAt ? new Date(data.firstEventAt) : null;
        self.setTitle(since
            ? `Retrospectiva 2026 · desde ${since.toLocaleDateString('pt-BR', { day: 'numeric', month: 'long' })}`
            : 'Retrospectiva 2026');
        if (!since) {
            add(body, empty('Os números aparecem quando chegar a primeira versão com o banner da Retrospectiva 2026.'));
        } else {
            renderRetro(data, body);
        }
        add(body, retroComparison(data), caveats([
            'Pessoas são contadas por instalação. Aparelhos de desenvolvimento com a Retrospectiva forçada nas opções de dev mandam os mesmos eventos e entram nas contas.',
            '"Chegaram ao fim" é quem fechou na página Compartilhar ou tocou em Compartilhar. Quem fecha o app com os Stories abertos não manda o fechamento.',
            'Compartilhar conta toques, não compartilhamentos feitos: a folha ainda pode ser cancelada.',
            'O que as imagens mostravam conta cada pessoa uma vez, com o último compartilhamento dela.',
            'Os dados começam na primeira versão com estes eventos.',
        ]));
    });

    const searchesPicker = segmented('Janela das buscas', 'searches-window',
        [7, 30, 90].map((days) => ({ id: String(days), label: `${days} dias` })), String(searchesWindow), (id) => {
            searchesWindow = Number(id);
            page.reload(sources.searches);
        });
    searchesPicker.classList.add('compact');
    const searches = section('Buscas', sources.searches, renderSearches, { aside: searchesPicker });

    const gamesPicker = segmented('Janela dos jogos', 'games-window',
        [7, 30, 90].map((days) => ({ id: String(days), label: `${days} dias` })), String(gamesWindow), (id) => {
            gamesWindow = Number(id);
            page.reload(sources.games);
        });
    gamesPicker.classList.add('compact');
    const games = section('Jogos', sources.games, renderGames, { aside: gamesPicker });

    const episodes = section('Episódios', sources.episodes, (data, body) => {
        const viewers = data.totalViewers ?? data.totalUniqueUsers;
        add(body,
            miniTiles([
                ['Ouvintes únicos', fmt.int(data.totalUniqueUsers)],
                ['Reproduziram', fmt.int(data.usersWhoPlayed), `${fmt.pct(fmt.share(data.usersWhoPlayed, viewers))} de quem abriu`],
                ['Favoritaram', fmt.int(data.usersWhoBookmarked), `${fmt.pct(fmt.share(data.usersWhoBookmarked, viewers))} de quem abriu`],
                ['Média de reproduções por pessoa', decimal(data.averagePlaysPerUser)],
                ['Média de favoritos por pessoa', decimal(data.averageBookmarksPerUser)],
            ]),
            data.dailyUniqueUsers.length ? panel('Ouvintes únicos por dia', 'S marca as sextas e D os domingos.',
                dailyChart(data.dailyUniqueUsers.map((d) => ({ date: d.date, value: d.activeUsers })), {
                    label: 'Ouvintes únicos por dia nos últimos 30 dias', unit: 'ouvintes', median: true, weekMarks: true,
                })) : null,
        );
    }, { note: 'Últimos 30 dias.' });

    const transcripts = section('Transcrições', sources.transcripts, ({ episodes: list, manifest }, body, self) => {
        if (list.length === 0) return add(body, empty('O servidor ainda não guardou nenhum episódio do feed.'));
        if (!manifest) {
            self.setTitle('Transcrições');
            return add(body, empty('Não deu para ler a lista de transcrições (transcripts/v1/manifest.json) neste servidor.'));
        }
        const done = new Set(manifest.files.map((file) => file.episodeId));
        const transcribed = list.filter((episode) => done.has(episode.id)).length;
        self.setTitle(`Transcrições: ${transcribed} de ${list.length}`);
        add(body, h('ul', { class: 'status-list' }, list.map((episode) => {
            const has = done.has(episode.id);
            return h('li', { class: has ? 'yes' : 'no' },
                h('span', { class: 'status-mark', 'aria-hidden': 'true' }, has ? '✓' : '✗'),
                h('span', { class: 'status-name' },
                    episode.title,
                    episode.pubDate ? h('small', null, new Date(episode.pubDate).toLocaleDateString('pt-BR')) : null,
                ),
                h('span', { class: 'status-text' }, has ? 'Com transcrição' : 'Sem transcrição'),
            );
        })));
    }, { note: 'Os 10 episódios mais recentes.' });

    const shareClip = section('Compartilhar clipe', sources.shareClip, (data, body) => {
        add(body,
            miniTiles([
                ['Toques em "Compartilhar clipe"', fmt.int(data.tapCount)],
                ['Compartilhados', fmt.int(data.sharedCount), `${Math.round(data.conversionRate * 100)}% de conversão`],
                ['Falhas na geração', fmt.int(data.generationFailedCount)],
                ['Com transcrição', fmt.int(data.sharedWithTranscriptCount)],
                ['Sem transcrição', fmt.int(data.sharedWithoutTranscriptCount)],
                ['Pedido de apoio exibido', fmt.int(data.supportPromptShownCount)],
                ['"O que há de novo" dispensado', fmt.int(data.whatsNewDismissedCount)],
            ]),
            data.dailySharesLast30Days.length ? panel('Compartilhamentos por dia', null,
                dailyChart(data.dailySharesLast30Days.map((d) => ({ date: d.date, value: d.activeUsers })), {
                    label: 'Clipes compartilhados por dia nos últimos 30 dias', unit: 'compartilhamentos',
                })) : null,
        );
    }, { note: 'Do botão em Tocando Agora ao vídeo compartilhado. Últimos 30 dias.' });

    const chapters = section('Capítulos', sources.chapters, (data, body) => {
        const loads = data.loadedCount + data.loadFailedCount;
        add(body,
            miniTiles([
                ['Toques em capítulos', fmt.int(data.tapCountEpisodeDetail + data.tapCountNowPlaying)],
                ['No detalhe do episódio', fmt.int(data.tapCountEpisodeDetail)],
                ['Em Tocando Agora', fmt.int(data.tapCountNowPlaying)],
                ['Capítulo anterior', fmt.int(data.previousCount)],
                ['Próximo capítulo', fmt.int(data.nextCount)],
                ['Carregados com sucesso', fmt.int(data.loadedCount), loads ? `${Math.round(fmt.share(data.loadedCount, loads))}% de sucesso` : null],
                ['Falhas ao carregar', fmt.int(data.loadFailedCount)],
                ['Lista ocultada', fmt.int(data.hiddenCount)],
                ['Problema reportado', fmt.int(data.issueReportedCount)],
            ]),
            data.dailyChapterTapsLast30Days.length ? panel('Toques por dia', null,
                dailyChart(data.dailyChapterTapsLast30Days.map((d) => ({ date: d.date, value: d.tapCount })), {
                    label: 'Toques em capítulos por dia nos últimos 30 dias', unit: 'toques',
                })) : null,
            data.topChapters.length ? panel('Capítulos mais tocados', null,
                rankedBars(data.topChapters.map((chapter) => ({
                    name: chapter.title, amount: chapter.tapCount, value: fmt.int(chapter.tapCount),
                })), { numbered: true })) : null,
        );
    }, { note: 'Últimos 30 dias.' });

    const electionPicker = segmented('Período da apuração', 'election-period', ELECTION_PERIODS, electionPeriod.id, (id) => {
        electionPeriod = ELECTION_PERIODS.find((item) => item.id === id);
        page.reload(sources.election);
    });
    electionPicker.classList.add('compact');
    const election = section('Apuração ao Vivo', sources.election, renderElection, {
        aside: electionPicker,
        note: 'A Atividade ao Vivo da eleição, pelo banner "Acompanhar ao Vivo". Sazonal: as rodadas foram em 04/10 e 25/10.',
    });

    const page = screen('Por Funcionalidade', Object.values(sources),
        [retro, searches, games, episodes, transcripts, shareClip, chapters, election]);

    const el = h('main', { class: 'page' },
        page.head,
        retro.el,
        searches.el,
        h('div', { class: 'columns' },
            h('div', { class: 'column' }, games.el),
            h('div', { class: 'column' }, episodes.el, transcripts.el),
            h('div', { class: 'column' }, shareClip.el, chapters.el),
        ),
        election.el,
    );

    page.start();
    return { el, destroy: page.stop };
}

// MARK: - Loading

/** The newest episodes, and which of them the transcript manifest lists. */
async function loadTranscripts() {
    const [episodes, manifest] = await Promise.all([
        api.get('v4/latest-episodes?limit=10'),
        // Served next to the API, not by it, so a server without it shouldn't break the card.
        api.getFile('/transcripts/v1/manifest.json').catch(() => null),
    ]);
    return { episodes, manifest };
}

/** The period's numbers, and the 10-minute series when the period fits in it (48 hours). */
async function loadElection(period) {
    const now = new Date();
    const { since, until } = period.window(now);
    const live = api.get(`v4/election-live-analytics?since=${encodeURIComponent(since.toISOString())}`);
    const series = period.hourly ? Promise.resolve(null) : api.get(
        `v4/election-live-analytics/series?since=${encodeURIComponent(since.toISOString())}`
        + `&until=${encodeURIComponent(until.toISOString())}&bucketMinutes=10`,
    // Without the series the charts fall back to hours, as in MedoHelper.
    ).catch(() => null);
    return { live: await live, series: await series, since, until };
}

// MARK: - Games

const SEARCH_MODES = { virgulas: 'Vírgulas', episodios: 'Episódios' };

function renderSearches(data, body) {
    if (data.searches === 0) {
        add(body, empty('Nenhuma busca neste período. Os números começam na primeira versão do app que envia as buscas.'));
        return;
    }
    const rows = (terms, amountOf) => rankedBars(terms.map((item) => ({
        name: item.term, tag: SEARCH_MODES[item.mode], tagTitle: 'Onde buscaram', amount: amountOf(item), value: fmt.int(amountOf(item)),
    })), { numbered: true });

    add(body,
        miniTiles([
            ['Buscas', fmt.int(data.searches)],
            ['Não acharam nada', fmt.int(data.withoutResults), `${fmt.pct(fmt.share(data.withoutResults, data.searches))} das buscas`],
        ]),
        h('div', { class: 'panels' },
            panel('Mais buscados', null, h('div', { class: 'term-list', tabindex: '0' }, rows(data.top, (item) => item.searches))),
            panel('Buscaram e não acharam', 'Ideias do que falta no app.', data.missing.length
                ? h('div', { class: 'term-list', tabindex: '0' }, rows(data.missing, (item) => item.withoutResults))
                : empty('Todas as buscas acharam alguma coisa.')),
        ),
        caveats([
            'Aqui só entra o total de cada termo por dia. Quem buscou fica guardado por cerca de um dia, para as Jornadas da Visão Geral.',
            'Conta a busca terminada, não cada letra. Repetir a mesma busca em menos de um dia conta uma vez por pessoa.',
            'Maiúsculas e acentos não fazem diferença. Textos longos ou que parecem e-mail, telefone ou CPF ficam de fora.',
            'Quem desligou o envio de dados de uso no app não entra na conta.',
            'Em Episódios, quem não baixou as transcrições só busca em títulos e descrições, então pode não achar algo que existe.',
        ]),
    );
}

function renderGames(data, body) {
    add(body, miniTiles([
        ['Pessoas que jogaram', fmt.int(data.players), `${fmt.pct(data.playerPercentage)} de ${fmt.int(data.activeUsersWithGames)} na 13.6+`],
        ['Voltaram a jogar', fmt.int(data.returningPlayers), 'Jogaram em 2 dias ou mais'],
        ['Partidas iniciadas', fmt.int(data.starts), `${fmt.int(data.finishes)} terminadas (${fmt.pct(data.completionPercentage)})`],
        ['Abandonos', fmt.int(data.abandons), 'Saíram antes do fim'],
        ['Compartilhamentos', fmt.int(data.shares), 'De resultados de partidas'],
        ['Pedido de apoio aberto', fmt.int(data.supportSheetShownCount), 'Pelo cartão dos jogos'],
    ]));

    if (data.starts === 0) {
        add(body, empty(`Nenhuma partida começou nos últimos ${data.days} dias.`));
    } else {
        add(body,
            panel('Pessoas por dia', 'Dias em UTC.', multiLineChart(daySteps(data.daily), [
                { name: 'Jogaram', slot: 's1', values: data.daily.map((d) => d.players) },
                { name: 'Primeira vez no período', slot: 's2', values: data.daily.map((d) => d.newPlayers) },
            ], { label: 'Pessoas que jogaram por dia', formatValue: fmt.int, firstColumn: 'Dia' })),
            data.games.map(gamePanel),
            panel('Compartilhamentos', null, data.shares === 0
                ? empty('Ninguém compartilhou um resultado no período.')
                : [
                    countList(data.sharesByFormat.map((f) => [SHARE_FORMATS[f.name] ?? f.name, fmt.int(f.count), ofTotal(f.count, data.shares)])),
                    countList(data.sharesByDestination.map((d) => [SHARE_DESTINATIONS[d.name] ?? d.name, fmt.int(d.count), ofTotal(d.count, data.shares)])),
                ]),
            panel('Outros eventos', null,
                countList([
                    ['Música desligada', fmt.int(data.musicMutedCount)],
                    ['Música religada', fmt.int(data.musicUnmutedCount)],
                ]),
                h('h5', null, 'Fotos de autor que não carregaram'),
                data.brokenAuthorPhotos.length
                    ? countList(data.brokenAuthorPhotos.slice(0, 10).map((a) => [h('code', null, a.name), fmt.int(a.count)]))
                    : empty('Nenhuma no período.'),
                data.brokenAuthorPhotos.length > 10
                    ? h('p', { class: 'note' }, `E mais ${fmt.int(data.brokenAuthorPhotos.length - 10)} autores.`)
                    : null,
            ),
        );
    }

    add(body, caveats([
        'Pessoas são contadas por instalação. A porcentagem compara quem jogou com quem abriu o app numa versão com jogos (13.6 ou mais nova) no período.',
        'Terminadas e abandonos não somam as partidas iniciadas: quem fecha o app no meio do jogo não envia nenhum dos dois.',
        'Em "De quem é essa fuça?" a pontuação vai de 0 a cerca de 10.000 (mais rápido, mais pontos). Em "Eu já ouvi essa voz antes…" ela é o número de acertos.',
        '"Voltaram a jogar" e "Primeira vez no período" olham só para a janela escolhida, com dias em UTC (21h no horário de Brasília).',
    ]));
}

function gamePanel(game) {
    const scoresPoints = game.game === 'whoseFace';
    const one = (n) => n.toLocaleString('pt-BR', { maximumFractionDigits: 1 });
    const hits = Array.from({ length: 11 }, (_, i) => i);
    const rounds = Array.from({ length: 10 }, (_, i) => i + 1);
    const byHits = new Map(game.hitsDistribution.map((item) => [item.hits, item.finishes]));
    const byRound = new Map(game.abandonsByRound.map((item) => [item.round, item]));

    return panel(GAME_NAMES[game.game] ?? game.game, null,
        countList([
            ['Pessoas', fmt.int(game.players)],
            ['Partidas', fmt.int(game.starts)],
            ['Terminadas', fmt.int(game.finishes), `(${fmt.pct(game.completionPercentage)})`],
            ['Abandonos', fmt.int(game.abandons)],
            game.averageScore != null ? [scoresPoints ? 'Pontuação média' : 'Acertos médios', one(game.averageScore)] : null,
            scoresPoints && game.averageHits != null ? ['Acertos médios', one(game.averageHits)] : null,
            game.averageSecondsPerRound != null ? ['Tempo médio por rodada', `${decimal(game.averageSecondsPerRound, 1)} s`] : null,
            ['Novos recordes', fmt.int(game.newRecords)],
            ['Compartilhamentos', fmt.int(game.shares)],
        ].filter(Boolean)),
        game.hitsDistribution.length ? [
            h('h5', null, 'Partidas terminadas por acertos'),
            stackedColumnChart(hits.map((n) => ({ tick: String(n), title: `${n} acertos` })),
                [{ name: 'Partidas', slot: 's1', values: hits.map((n) => byHits.get(n) ?? 0) }],
                { label: `${GAME_NAMES[game.game]}: partidas terminadas por número de acertos`, height: 150, formatValue: fmt.int, firstColumn: 'Acertos', labelGap: 18 }),
        ] : null,
        game.abandonsByRound.length ? [
            h('h5', null, 'Abandonos por rodada'),
            stackedColumnChart(rounds.map((n) => ({ tick: String(n), title: `Rodada ${n}` })), [
                { name: 'Antes de responder', slot: 's1', values: rounds.map((n) => (byRound.get(n) ? byRound.get(n).abandons - byRound.get(n).answered : 0)) },
                { name: 'Depois de responder', slot: 's2', values: rounds.map((n) => byRound.get(n)?.answered ?? 0) },
            ], { label: `${GAME_NAMES[game.game]}: abandonos por rodada`, height: 150, formatValue: fmt.int, firstColumn: 'Rodada', totalLabel: 'abandonos', labelGap: 18 }),
        ] : null,
    );
}

// MARK: - Retrospectiva

function renderRetro(data, body) {
    const funnel = data.funnel;
    add(body,
        miniTiles([
            ['Viram o banner', fmt.int(funnel.shown), `Em ${fmt.int(data.bannerImpressions)} aberturas do app`],
            ['Abriram', fmt.int(funnel.opened), `${fmt.pct(funnel.openRate)} de quem viu · ${fmt.int(data.opens)} vezes`],
            ['Chegaram ao fim', fmt.int(funnel.reachedEnd), `${fmt.pct(funnel.completionRate)} de quem abriu`],
            ['Tocaram em Compartilhar', fmt.int(funnel.tappedShare), `${fmt.pct(funnel.shareRate)} de quem abriu · ${fmt.int(data.shareTaps)} toques`],
            ['Dispensaram o banner', fmt.int(funnel.dismissed), `${fmt.pct(funnel.dismissRate)} de quem viu`],
            ['Fecharam carregando', fmt.int(data.closesBeforeLoading), `${fmt.int(data.opensWithoutClose)} aberturas sem fechamento`],
        ]),
        h('div', { class: 'panels' },
            panel('Funil', 'Pessoas em cada etapa.',
                rankedBars([
                    ['Viram o banner', funnel.shown],
                    ['Abriram', funnel.opened],
                    ['Chegaram ao fim', funnel.reachedEnd],
                    ['Compartilhar', funnel.tappedShare],
                ].map(([name, count]) => ({ name, amount: count, value: fmt.int(count) }))),
                countList([
                    ['Abertura (abriram / viram)', fmt.pct(funnel.openRate)],
                    ['Conclusão (chegaram ao fim / abriram)', fmt.pct(funnel.completionRate)],
                    ['Compartilhamento (compartilhar / abriram)', fmt.pct(funnel.shareRate)],
                ]),
            ),
            panel('Onde fecharam', 'Fechamentos pela página mais distante que alcançaram.',
                stackedBars(
                    data.dropOff.map((page) => ({ name: RETRO_PAGES[page.page] ?? page.page, values: CLOSE_REASONS.map((reason) => page[reason.key]) })),
                    CLOSE_REASONS,
                    { formatValue: fmt.int, firstColumn: 'Página' },
                ),
            ),
        ),
        data.daily.length ? panel('Pessoas por dia', 'Dias em UTC.', multiLineChart(daySteps(data.daily), [
            { name: 'Viram o banner', slot: 's1', values: data.daily.map((d) => d.shown) },
            { name: 'Abriram', slot: 's2', values: data.daily.map((d) => d.opened) },
            { name: 'Tocaram em Compartilhar', slot: 's3', values: data.daily.map((d) => d.tappedShare) },
        ], { label: 'Pessoas por dia na Retrospectiva 2026', formatValue: fmt.int, firstColumn: 'Dia' })) : null,
        h('h4', null, 'Por versão e plataforma'),
        h('div', { class: 'panels' },
            breakdownTable('Versão do app', data.byAppVersion, (name) => name),
            breakdownTable('Sistema', data.bySystemName, (name) => name),
            breakdownTable('Mac', data.byMac, (name) => (name === 'true' ? 'Mac (app de iPhone)' : 'iPhone e iPad')),
        ),
        h('h4', null, 'O que as imagens compartilhadas mostravam'),
        retroStats(data.stats, true),
    );
}

function breakdownTable(title, rows, nameOf) {
    return panel(title, null, rows.length === 0 ? empty('Nada ainda.') : h('table', { class: 'data-table' },
        h('thead', null, h('tr', null, h('th', null, ''), h('th', null, 'Viram'), h('th', null, 'Abriram'), h('th', null, 'Compart.'))),
        h('tbody', null, rows.map((row) => h('tr', null,
            h('th', { scope: 'row' }, nameOf(row.name || '?')),
            h('td', null, fmt.int(row.shown)),
            h('td', null, fmt.int(row.opened)),
            h('td', null, fmt.int(row.tappedShare)),
        ))),
    ));
}

function retroStats(stats, showsListening) {
    if (stats.people === 0) return empty('Ninguém tocou em Compartilhar ainda.');

    const ranking = (title, note, items) => panel(title, note, items.length === 0 ? empty('Nada ainda.') : rankedBars(items.map((item) => ({
        name: item.name, amount: item.count, value: fmt.int(item.count), detail: ofTotal(item.count, stats.people),
    })), { numbered: true }));
    const distribution = (title, note, items) => panel(title, note, items.length === 0 ? empty('Nada ainda.') : stackedColumnChart(
        items.map((item) => ({ tick: item.name, title: item.name })),
        [{ name: 'Pessoas', slot: 's1', values: items.map((item) => item.count) }],
        { label: title, height: 150, formatValue: fmt.int, firstColumn: 'Faixa', labelGap: 30 },
    ));
    const shortDay = (day) => (day.endsWith('-feira') ? day.slice(0, 3) : day);

    return h('div', { class: 'panels' },
        ranking('Vírgula #1', 'A primeira do ranking.', stats.topFirstSounds),
        ranking('No top 5', 'Em qualquer posição.', stats.topSounds),
        ranking('Autores', `${fmt.int(stats.withoutAuthor)} sem autor.`, stats.topAuthors),
        distribution('Compartilhamentos no ano', stats.medianShareCount != null ? `Mediana: ${fmt.int(stats.medianShareCount)}.` : null, stats.shareCounts),
        distribution('Dia favorito', null, stats.favoriteDays.map((day) => ({ name: shortDay(day.name), count: day.count }))),
        showsListening ? distribution('Tempo ouvindo episódios',
            `${stats.medianListeningMinutes != null ? `Mediana: ${fmt.int(stats.medianListeningMinutes)} min · ` : ''}${fmt.int(stats.withoutEpisodes)} sem episódios.`,
            stats.listeningMinutes) : null,
        showsListening ? ranking('Episódio favorito', null, stats.topEpisodes) : null,
    );
}

function retroComparison(data) {
    const before = data.comparison.retro2025;
    const now = data.stats;
    const days = data.comparison.daily;
    const row = (name, a, b) => h('tr', null, h('th', { scope: 'row' }, name), h('td', null, a), h('td', null, b));
    const dash = (value) => value ?? '–';

    return h('div', { class: 'comparison' },
        h('h4', null, 'Comparação com 2025'),
        h('p', { class: 'note' }, 'Em 2025 só os toques em Compartilhar eram registrados, então só eles e o que as imagens mostravam se comparam.'),
        h('div', { class: 'panels' },
            days.length ? panel('Toques em Compartilhar por dia', 'Dias desde o primeiro toque de cada ano.', multiLineChart(
                days.map((d) => ({ t: d.day, tick: `Dia ${d.day}`, title: `Dia ${d.day} desde o primeiro toque` })),
                [
                    { name: '2025', slot: OTHER, values: days.map((d) => d.retro2025) },
                    { name: '2026', slot: 's1', values: days.map((d) => d.retro2026) },
                ],
                { label: 'Toques em Compartilhar por dia, 2025 e 2026', formatValue: fmt.int, firstColumn: 'Dia' },
            )) : null,
            panel('Lado a lado', null, h('table', { class: 'data-table' },
                h('thead', null, h('tr', null, h('th', null, ''), h('th', null, '2025'), h('th', null, '2026'))),
                h('tbody', null,
                    row('Toques em Compartilhar', fmt.int(before.shareTaps), fmt.int(now.shareTaps)),
                    row('Pessoas', fmt.int(before.people), fmt.int(now.people)),
                    row('Mediana de compartilhamentos', dash(before.medianShareCount && fmt.int(before.medianShareCount)), dash(now.medianShareCount && fmt.int(now.medianShareCount))),
                    row('Vírgula #1 mais comum', dash(before.topFirstSounds[0]?.name), dash(now.topFirstSounds[0]?.name)),
                    row('Autor mais comum', dash(before.topAuthors[0]?.name), dash(now.topAuthors[0]?.name)),
                ),
            )),
        ),
        h('details', { class: 'more' },
            h('summary', null, 'O que as imagens de 2025 mostravam'),
            retroStats(before, false),
        ),
    );
}

// MARK: - Election night

function renderElection({ live, series, since, until }, body) {
    add(body, miniTiles([
        ['Pessoas que iniciaram', fmt.int(live.uniqueStarters), `${fmt.int(live.totalStarts)} inícios`],
        ['Provavelmente acompanhando agora', fmt.int(live.likelyWatchingNow), 'Estimativa (últimas 8h)'],
        ['Pessoas que pararam', fmt.int(live.uniqueStoppers), `${fmt.int(live.totalStops)} paradas`],
        ['Fecharam a novidade', fmt.int(live.whatsNewDismissals), 'Tela de novidades da eleição'],
    ]));

    if (live.hourly.length === 0) {
        add(body, empty('Ninguém iniciou a Apuração ao Vivo pelo banner neste período.'));
    } else if (series && series.buckets.length) {
        add(body, h('div', { class: 'panels' }, ...seriesCharts(series)));
    } else {
        add(body, h('div', { class: 'panels' }, ...hourlyCharts(live.hourly, since, until)));
    }

    if (live.startersByVersion.length) {
        add(body, panel('Por versão do app', null, rankedBars(live.startersByVersion.map((v) => ({
            name: v.appVersion || 'Desconhecida', amount: v.starters, value: fmt.int(v.starters), detail: ofTotal(v.starters, live.uniqueStarters),
        })))));
    }

    add(body, caveats([
        'Entram os inícios e as paradas feitos pelo banner "Acompanhar ao Vivo" e, a partir da versão seguinte à 13.2, pela tela de resultados. Nas versões 13.1 e 13.2, a tela de resultados não envia eventos, então o 1º turno (04/10) ficou abaixo do real.',
        'Um início só é contado se a Atividade ao Vivo começou de fato. Quem tem Atividades ao Vivo desligadas ou teve erro não aparece.',
        'Pessoas são contadas por instalação: iniciar e parar várias vezes conta uma vez só.',
        '"Acompanhando agora" considera quem teve como último evento um início nas últimas 8h. Não enxerga atividades encerradas pelo sistema ou pelo push de fim da apuração: depois do resultado final, a estimativa fica acima do real. A linha "Acompanhando" dos gráficos usa a mesma regra a cada intervalo.',
        'Os cartões contam do início do período até agora. Em "04/10" e "25/10", os gráficos vão das 17h às 3h do dia seguinte, no horário de Brasília.',
    ]));
}

/** The 10-minute series: totals at the end of each bucket, activity over it. */
function seriesCharts(series) {
    const minutes = series.bucketMinutes;
    const buckets = series.buckets.map((bucket) => {
        const start = new Date(bucket.start);
        const end = new Date(start.getTime() + minutes * 60_000);
        return { ...bucket, start, end };
    });
    const at = (date) => brasiliaTime.format(date);

    return [
        panel('Pessoas ao longo do tempo', `A cada ${minutes} min, horário de Brasília.`, multiLineChart(
            buckets.map((b) => ({ t: b.end.getTime(), tick: at(b.end), title: `Às ${at(b.end)}` })),
            [
                { name: 'Já iniciaram', slot: 's1', values: buckets.map((b) => b.cumulativeStarters) },
                { name: 'Acompanhando (estimativa)', slot: 's2', values: buckets.map((b) => b.watchingEstimate) },
            ],
            { label: 'Pessoas que já iniciaram e que provavelmente acompanham, ao longo da noite', formatValue: fmt.int, firstColumn: 'Hora' },
        )),
        panel('Inícios e paradas', `Pessoas a cada ${minutes} min.`, multiLineChart(
            buckets.map((b) => ({ t: b.start.getTime(), tick: at(b.start), title: `${at(b.start)}–${at(b.end)}` })),
            [
                { name: 'Iniciaram', slot: 's1', values: buckets.map((b) => b.starters) },
                { name: 'Pararam', slot: 's2', values: buckets.map((b) => b.stoppers) },
            ],
            { label: 'Pessoas que iniciaram e que pararam a cada intervalo', formatValue: fmt.int, firstColumn: 'Intervalo' },
        )),
    ];
}

/** Hour by hour, for periods longer than the series covers. Hours with nobody count as zero. */
function hourlyCharts(hourly, since, until) {
    const byHour = new Map(hourly.map((item) => [item.hour, item]));
    const first = Math.floor(since.getTime() / 3600_000) * 3600_000;
    const last = Math.min(until.getTime(), Date.now());
    const hours = [];
    for (let t = first; t <= last; t += 3600_000) {
        const when = new Date(t);
        hours.push({ when, ...(byHour.get(when.toISOString().slice(0, 13)) ?? { starters: 0, newStarters: 0, stoppers: 0 }) });
    }
    const spansDays = hours.length > 48;
    const tick = (date) => (spansDays ? brasiliaDay.format(date) : `${brasiliaHour.format(date)}h`);
    const title = (date) => `${brasiliaDay.format(date)}, ${brasiliaHour.format(date)}h`;
    let total = 0;

    return [
        panel('Pessoas por hora', 'Horário de Brasília.', multiLineChart(
            hours.map((item) => ({ t: item.when.getTime(), tick: tick(item.when), title: title(item.when) })),
            [
                { name: 'Iniciaram', slot: 's1', values: hours.map((item) => item.starters) },
                { name: 'Pararam', slot: 's2', values: hours.map((item) => item.stoppers) },
            ],
            { label: 'Pessoas que iniciaram e que pararam por hora', formatValue: fmt.int, firstColumn: 'Hora' },
        )),
        panel('Total acumulado de pessoas', 'Pessoas distintas que já iniciaram no período.', lineChart(
            hours.map((item) => {
                total += item.newStarters;
                return { t: item.when.getTime(), y: total, tick: tick(item.when), title: title(item.when), value: `${fmt.int(total)} pessoas` };
            }),
            { label: 'Total acumulado de pessoas que iniciaram', height: 220 },
        )),
    ];
}
