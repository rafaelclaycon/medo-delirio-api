// Visão Geral: the same numbers as MedoHelper's first screen (AnalyticsView.swift).
// Left column: who uses the app and on what. Right column: how a release spreads.

import { api } from './api.js';
import { lineChart, multiLineChart, rankedBars, sparkline, stackedColumnChart, MAX_SERIES, OTHER } from './charts.js';
import { add, h, put } from './dom.js';
import * as fmt from './format.js';
import { liveSection } from './live.js';
import { empty, screen, section, segmented, sheet, source, tile } from './page.js';

// MARK: - What MedoHelper knows that the API doesn't

/** The period picker above the active users card, with the date each one starts at. */
const PERIODS = [
    { id: 'today', label: 'Hoje', title: 'Usuários ativos hoje', start: (d) => d },
    { id: 'week', label: 'Última semana', title: 'Usuários ativos na última semana', start: (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate() - 7) },
    { id: '3months', label: '3 meses', title: 'Usuários ativos em 3 meses', start: (d) => new Date(d.getFullYear(), d.getMonth() - 3, d.getDate()) },
    { id: '6months', label: '6 meses', title: 'Usuários ativos em 6 meses', start: (d) => new Date(d.getFullYear(), d.getMonth() - 6, d.getDate()) },
    { id: 'year', label: '1 ano', title: 'Usuários ativos em 1 ano', start: (d) => new Date(d.getFullYear() - 1, d.getMonth(), d.getDate()) },
    { id: 'all', label: 'Tudo', title: 'Usuários ativos em todo o período', start: () => new Date(1970, 0, 1) },
];

/** iOS "versions" that are bad data. */
const BOGUS_IOS_VERSIONS = new Set(['1', '19']);

/** Device types that open a ranking of their models. iPhones already fill the models card. */
const TYPES_WITH_MODELS = new Set(['iPad', 'Mac']);

/** The last app version that runs on an iOS release the app has since dropped. */
const LAST_SUPPORTED = {
    '7.7.2': { ios: '15', reason: 'Aparelhos como iPhone 6s/7/SE (1ª ger.) não passam do iOS 15; não têm como atualizar.' },
    '8.6.4': { ios: '16', reason: 'iPhone 8/8 Plus/X não passam do iOS 16; não têm como atualizar.' },
    '10.3.2': { ios: '17', reason: 'Todo aparelho com iOS 17 roda iOS 18; provavelmente só não atualizaram o sistema (ou estão sem atualização automática).' },
    '13.1': { ios: '18', reason: 'iPhone XS/XR não recebem o iOS 26; sem como atualizar. Quem pode, provavelmente evita o Liquid Glass.' },
};

/** `didViewSoundsTab` → "Sounds Tab". The same rules as `ScreenViewStat.displayName`. */
function screenTitle(screenName, reactionTitles = new Map()) {
    if (screenName === 'didViewSpecificReaction') return 'Reactions (Categorias)';
    if (screenName === 'didViewSpecificAuthor') return 'Author Detail';
    if (screenName === 'didViewSpecificEpisode') return 'Episode Detail';
    if (screenName === 'didViewFolder') return 'Folder Detail';
    if (screenName === 'didFinishEpisode') return 'Finished Episode';

    // The app logs a shared reaction link as didShareLink(<reaction ID>).
    const shared = /^didShareLink\((.+)\)$/.exec(screenName);
    if (shared) {
        const title = reactionTitles.get(shared[1].toUpperCase());
        return title ? `Compartilhou link: ${title}` : `Compartilhou link: reação ${shared[1]}`;
    }

    let name = screenName;
    if (name.startsWith('didView')) name = name.slice(7);
    else if (name.startsWith('did')) name = name.slice(3);

    const actions = [['Tap', 'Tapped'], ['Play', 'Play '], ['See', 'Saw '], ['Add', 'Added '], ['Dismiss', 'Dismissed '], ['Copy', 'Copied '], ['Pick', 'Picked ']];
    const action = actions.find(([prefix]) => name.startsWith(prefix));
    if (action) name = action[1] + name.slice(action[0].length);

    if (name.startsWith('hadIssue') || name.startsWith('issue')) {
        name = name.replaceAll('hadIssue', 'Issue: ').replaceAll('issue', 'Issue: ');
    }
    if (name.startsWith('pinned')) name = `Pinned ${name.slice(6)}`;
    else if (name.startsWith('unpinned')) name = `Unpinned ${name.slice(8)}`;

    name = name
        .replaceAll('tapped', 'Tapped')
        .replace(/([a-z])([A-Z])/g, '$1 $2')
        .replaceAll('Tab', ' Tab')
        .replaceAll('View', ' View')
        .replaceAll('Screen', ' Screen')
        .replaceAll('  ', ' ')
        .trim();
    return name ? name[0].toUpperCase() + name.slice(1) : name;
}

/** Names for the collapsed families that `screenTitle` would leave looking like code. */
const NAV_NAMES = {
    didShareLink: 'Compartilhou link',
    chapters_loaded: 'Capítulos carregados',
    refresh_sync: 'Sync em segundo plano',
    push_sync: 'Sync por push',
    continuation_ended: 'Continuação encerrada',
    sync_budget_exhausted: 'Orçamento de sync esgotado',
    chapters_load_failed: 'Falha ao carregar capítulos',
    episode_notifications_subscribe_failed: 'Falha ao assinar notificações',
    didFindBrokenAuthorPhoto: 'Foto de autor quebrada',
};

function navTitle(screenName) {
    return NAV_NAMES[screenName] ?? screenTitle(screenName);
}

/** A ▲/▼ pill comparing a row's count to the period before it. Null when there's no baseline. */
function navDelta(current, previous) {
    if (!previous) return null;
    const change = (current - previous) / previous;
    const title = `${fmt.int(current)} vs. ${fmt.int(previous)} no período anterior`;
    if (Math.abs(change) < 0.005) {
        return h('span', { class: 'nav-delta flat', title: `Estável — ${title}` }, '▪');
    }
    const up = change > 0;
    return h('span', { class: `nav-delta ${up ? 'up' : 'down'}`, title },
        `${up ? '▲' : '▼'} ${fmt.pct(Math.abs(change) * 100)}`);
}

/** One ranked group of the navigation card: each row with its sparkline and trend pill. */
function navList(items, total, { slot = 's1', limit = 15 } = {}) {
    const rows = items.slice(0, limit);
    const peak = Math.max(1, ...rows.map((item) => item.view_count));
    return h('ol', { class: 'ranked nav-list' },
        rows.map((item) => h('li', null,
            h('div', { class: 'ranked-row nav-row' },
                h('span', { class: 'ranked-name' }, navTitle(item.screen_name), navDelta(item.view_count, item.previous_count)),
                h('span', { class: 'nav-spark' }, sparkline(item.daily ?? [], { slot })),
                h('span', { class: 'ranked-value' },
                    h('strong', null, fmt.int(item.view_count)),
                    ` (${fmt.pct(fmt.share(item.view_count, total))})`),
                h('span', { class: 'ranked-track' },
                    h('span', { class: `ranked-fill bg-${slot}`, vars: { '--share': `${(item.view_count / peak) * 100}%` } })),
            ),
        )),
    );
}

/** Where a time zone abbreviation is, roughly. The same table as `TimezonePieChart`. */
function timezoneRegion(timezone) {
    const tz = timezone.toUpperCase();
    if (tz.startsWith('GMT')) {
        const offsetText = tz.replaceAll('GMT', '').trim();
        if (offsetText === '') return 'Reino Unido/Irlanda';
        if (/^[+-]?\d+$/.test(offsetText)) {
            const offset = Number(offsetText);
            const known = {
                '-8': 'Pacífico (EUA/Canadá)', '-6': 'América Central', '-5': 'América do Norte (EST)',
                '-3': 'América do Sul', 0: 'Reino Unido/Irlanda', 1: 'Europa Central', 8: 'Ásia (China/Singapura)',
            }[offset];
            if (known) return known;
            if (offset < 0) return 'Américas';
            return offset <= 3 ? 'Europa/África' : 'Ásia/Oceania';
        }
    }
    const known = {
        EST: 'América do Norte (Leste)', EDT: 'América do Norte (Leste)',
        PST: 'América do Norte (Pacífico)', PDT: 'América do Norte (Pacífico)',
        CST: 'América do Norte (Central)', CDT: 'América do Norte (Central)',
        MST: 'América do Norte (Montanha)', MDT: 'América do Norte (Montanha)',
        AMT: 'Amazônia (Brasil)', BRT: 'Brasil',
        CET: 'Europa Central', CEST: 'Europa Central',
        WET: 'Europa Ocidental', WEST: 'Europa Ocidental',
        EET: 'Europa Oriental', EEST: 'Europa Oriental',
        JST: 'Japão', AEST: 'Austrália (Leste)', AEDT: 'Austrália (Leste)', AWST: 'Austrália (Oeste)',
        IST: 'Índia', KST: 'Coreia',
    }[tz];
    if (known) return known;
    if (/EUROPE|PARIS|BERLIN/.test(tz)) return 'Europa';
    if (/AMERICA|NEW_YORK|LOS_ANGELES/.test(tz)) return 'Américas';
    if (/ASIA|TOKYO|BEIJING/.test(tz)) return 'Ásia';
    return '';
}

// MARK: - Version colors

const SLOTS = Array.from({ length: MAX_SERIES }, (_, i) => `s${i + 1}`);

/**
 * A color per app version. A version keeps the color it has in `known` (today's
 * ranking), so it's the same in the three rollout charts; the others take the colors
 * left over, most used first. Past seven, versions have no color and count as "Outras".
 */
function versionSlots(versions, known = new Map()) {
    const slots = new Map();
    for (const version of versions) {
        if (known.has(version)) slots.set(version, known.get(version));
    }
    const taken = new Set(slots.values());
    const free = SLOTS.filter((slot) => !taken.has(slot));
    for (const version of versions) {
        if (!slots.has(version) && free.length) slots.set(version, free.shift());
    }
    return slots;
}

// MARK: - The page

/**
 * Minutes to add to UTC to get this computer's time on `day` (YYYY-MM-DD): -180 in
 * Brasília. Taken at noon, so a day that starts or ends daylight saving time gets the
 * offset that holds for most of it.
 */
function utcOffsetOn(day) {
    return -new Date(`${day}T12:00:00`).getTimezoneOffset();
}

/** `GMT−3`, `GMT+5:30`, `GMT+0`. */
function gmtLabel(minutes) {
    const sign = minutes < 0 ? '−' : '+';
    const hours = Math.trunc(Math.abs(minutes) / 60);
    const rest = Math.abs(minutes) % 60;
    return `GMT${sign}${hours}${rest ? `:${String(rest).padStart(2, '0')}` : ''}`;
}

export function overviewPage() {
    let period = PERIODS[0];
    let rolloutDate = fmt.dayString(new Date());

    const sources = {
        unique: source(() => api.get('v4/unique-users')),
        active: source(() => api.get(`v3/active-users-count-from/${fmt.dayString(period.start(new Date()))}`)),
        daily: source(() => api.get('v3/active-users-daily-last-30-days')),
        devices: source(() => api.get('v3/device-analytics')),
        watch: source(() => api.get('v4/watch-pairing-rate?activeDays=30')),
        optOut: source(() => api.get('v4/usage-data-opt-out?activeDays=30')),
        navigation: source(() => api.get('v4/navigation-analytics')),
        distribution: source(() => api.get('v4/version-distribution')),
        hourly: source(() => api.get(`v4/version-signals-hourly/${rolloutDate}?utcOffsetMinutes=${utcOffsetOn(rolloutDate)}`)),
        trend: source(() => api.get('v4/version-adoption-daily/7')),
    };

    /** Today's version colors, for the charts that aren't the distribution itself. */
    const todaysSlots = async () => {
        try {
            const distribution = await sources.distribution.get();
            return versionSlots(distribution.versions.map((v) => v.appVersion));
        } catch {
            return new Map();
        }
    };
    const withSlots = (from) => ({
        get: async () => {
            const [data, slots] = await Promise.all([from.get(), todaysSlots()]);
            return { data, slots };
        },
        reset: () => from.reset(),
    });

    const dialogs = h('div');

    // Left column

    const unique = section('Usuários únicos', sources.unique, (data, body) => {
        add(body, h('div', { class: 'tiles' },
            tile('Última semana', fmt.int(data.lastWeek), 'usuários únicos'),
            tile('Últimos 30 dias', fmt.int(data.lastMonth), 'usuários únicos'),
            tile('Desde sempre', fmt.int(data.allTime), 'usuários únicos'),
        ));
    }, { plain: true });

    const active = section(period.title, sources.active, (data, body) => {
        add(body, tile(period.title, fmt.int(data.activeUsers)));
    }, { plain: true });

    const periodPicker = segmented('Período dos usuários ativos', 'period', PERIODS, period.id, (id) => {
        period = PERIODS.find((item) => item.id === id);
        page.reload(sources.active);
    });

    const daily = section('Usuários nos últimos 30 dias', sources.daily, (data, body) => {
        if (data.length === 0) return add(body, empty('Sem dados.'));
        const days = [...data].sort((a, b) => a.date.localeCompare(b.date)).map((day) => ({ ...day, when: fmt.parseDay(day.date) }));
        const middle = fmt.median(days.map((day) => day.activeUsers));
        add(body, lineChart(
            days.map((day) => ({
                t: day.when.getTime(), y: day.activeUsers,
                tick: fmt.dayShort(day.when), title: fmt.dayLong(day.when), value: `${fmt.int(day.activeUsers)} usuários`,
            })),
            {
                label: 'Usuários ativos por dia nos últimos 30 dias',
                reference: { y: middle, label: `Mediana: ${fmt.int(middle)}` },
                // Fridays and Sundays, the two days MedoHelper marks.
                marks: days.flatMap((day) => {
                    const letter = { 0: 'D', 5: 'S' }[day.when.getDay()];
                    return letter ? [{ t: day.when.getTime(), label: letter }] : [];
                }),
                table: { columns: ['Dia', 'Usuários'], rows: days.map((day) => [fmt.dayLong(day.when), fmt.int(day.activeUsers)]) },
            },
        ));
    }, { note: 'S marca as sextas e D os domingos.' });

    const iosVersions = section('Versões do iOS', sources.devices, (data, body) => {
        const versions = data.top_ios_versions.filter((v) => !BOGUS_IOS_VERSIONS.has(v.major_version));
        if (versions.length === 0) return add(body, empty('Sem dados.'));
        const total = versions.reduce((sum, v) => sum + v.count, 0);
        add(body,
            rankedBars(versions.map((v) => ({
                name: `iOS ${v.major_version}`,
                amount: v.count,
                value: fmt.int(v.count),
                detail: `(${fmt.pct(fmt.share(v.count, total))})`,
                onSelect: () => iosVersionDialog(dialogs, v.major_version),
            }))),
            h('div', { class: 'actions' },
                h('button', {
                    type: 'button', class: 'button small',
                    onClick: () => combinedDialog(dialogs, 'Todas as versões do iOS', versions.map((v) => ({
                        name: `iOS ${v.major_version}`, path: `v3/ios-version-history/${encodeURIComponent(v.major_version)}`,
                    }))),
                }, 'Ver todas combinadas'),
                h('button', {
                    type: 'button', class: 'button small',
                    onClick: () => searchDialog(dialogs, {
                        title: 'Buscar versão do iOS',
                        subtitle: 'Qualquer versão que o servidor já viu, não só as do topo.',
                        listPath: 'v3/all-ios-versions',
                        placeholder: 'Escolha uma versão…',
                        groups: (names) => [{
                            label: null,
                            models: names.filter((name) => !BOGUS_IOS_VERSIONS.has(name)).sort((a, b) => Number(b) - Number(a)),
                        }],
                        itemTitle: (name) => `iOS ${name}`,
                        historyPath: (name) => `v3/ios-version-history/${encodeURIComponent(name)}`,
                    }),
                }, 'Buscar versão'),
            ),
        );
    }, { note: 'Clique em uma versão para ver a evolução mês a mês e os aparelhos que a usam.' });

    const deviceModels = section('Modelos de dispositivo', sources.devices, (data, body) => {
        const models = data.top_device_models;
        if (models.length === 0) return add(body, empty('Sem dados.'));
        const total = models.reduce((sum, m) => sum + m.count, 0);
        let showAll = false;

        const draw = () => {
            const visible = showAll ? models : models.slice(0, 5);
            const visibleShare = fmt.share(visible.reduce((sum, m) => sum + m.count, 0), total);
            put(body,
                rankedBars(visible.map((m) => ({
                    name: m.model_name,
                    amount: m.count,
                    value: fmt.int(m.count),
                    detail: `(${fmt.pct(fmt.share(m.count, total))})`,
                    onSelect: () => historyDialog(dialogs, {
                        title: m.model_name,
                        path: `v3/device-model-history/${encodeURIComponent(m.model_name)}`,
                    }),
                })), { numbered: true }),
                h('p', { class: 'note' }, `Os ${visible.length} modelos exibidos representam ${fmt.pct(visibleShare)} do total.`),
                h('div', { class: 'actions' },
                    models.length > 5 ? h('button', {
                        type: 'button', class: 'button small',
                        onClick: () => {
                            showAll = !showAll;
                            draw();
                        },
                    }, showAll ? 'Mostrar menos' : 'Mostrar mais') : null,
                    h('button', {
                        type: 'button', class: 'button small',
                        onClick: () => combinedDialog(dialogs, `Os ${visible.length} modelos exibidos`, visible.map((m) => ({
                            name: m.model_name, path: `v3/device-model-history/${encodeURIComponent(m.model_name)}`,
                        }))),
                    }, 'Ver todos combinados'),
                    h('button', {
                        type: 'button', class: 'button small',
                        onClick: () => searchDialog(dialogs, {
                            title: 'Buscar modelo',
                            subtitle: 'Qualquer modelo que o servidor já viu, não só os do topo.',
                            listPath: 'v3/all-device-model-names',
                            placeholder: 'Escolha um modelo…',
                            groups: groupDeviceModels,
                            itemTitle: (name) => name,
                            historyPath: (name) => `v3/device-model-history/${encodeURIComponent(name)}`,
                        }),
                    }, 'Buscar modelo'),
                ),
            );
        };
        draw();
    }, { note: 'Clique em um modelo para ver a evolução mês a mês.' });

    const deviceTypes = section('Tipos de dispositivo', sources.devices, (data, body) => {
        const types = data.top_device_types;
        if (types.length === 0) return add(body, empty('Sem dados.'));
        const total = types.reduce((sum, t) => sum + t.count, 0);
        add(body, rankedBars(types.map((t) => ({
            name: t.device_type,
            amount: t.count,
            value: fmt.int(t.count),
            detail: `(${fmt.pct(fmt.share(t.count, total))})`,
            onSelect: TYPES_WITH_MODELS.has(t.device_type) ? () => typeModelsDialog(dialogs, t, () => page.reload(sources.devices)) : null,
        }))));
    }, { note: 'Clique em iPad ou Mac para ver os modelos mais usados.' });

    const timezones = section('Fusos horários', sources.devices, (data, body) => {
        const zones = data.top_timezones;
        if (zones.length === 0) return add(body, empty('Sem dados.'));
        const total = data.total_timezones_count;
        add(body,
            rankedBars(zones.slice(0, 10).map((zone) => ({
                name: zone.timezone,
                note: timezoneRegion(zone.timezone),
                amount: zone.count,
                value: fmt.int(zone.count),
                detail: `(${fmt.pct(fmt.share(zone.count, total))})`,
            }))),
            h('p', { class: 'note' }, `${fmt.int(total)} usuários em ${fmt.int(zones.length)} fusos.`),
        );
    });

    const watch = section('Apple Watch pareado', sources.watch, (data, body) => {
        const unknown = Math.max(0, data.activeUsers - data.eligibleUsers);
        add(body,
            tile(
                'dos usuários ativos',
                fmt.pct(data.percentage),
                `${fmt.int(data.watchPairedUsers)} de ${fmt.int(data.eligibleUsers)} usuários que reportaram o dado (janela de ${data.activeDays} dias)`,
            ),
            unknown > 0 ? h('p', { class: 'note' },
                `${fmt.int(unknown)} usuários ativos ainda não reportaram (iPad/Mac ou versão anterior à coleta) e não entram no cálculo.`) : null,
        );
    });

    const optOut = section('Dados de uso desligados', sources.optOut, (data, body) => {
        const unknown = Math.max(0, data.activeUsers - data.reportingUsers);
        if (data.reportingUsers === 0) add(body, empty('Ninguém reportou ainda. O app informa isso a partir da versão 14.1.'));
        else {
            add(body, tile(
                'desligaram “Enviar dados de uso”',
                fmt.int(data.optedOutUsers),
                `${fmt.pct(data.percentage)} de ${fmt.int(data.reportingUsers)} usuários que reportaram o dado (janela de ${data.activeDays} dias)`,
            ));
        }
        if (unknown > 0) {
            add(body, h('p', { class: 'note' },
                `${fmt.int(unknown)} usuários ativos ainda não reportaram (versão anterior à 14.1) e não entram no cálculo.`));
        }
    });

    const navigation = section('Telas e eventos', sources.navigation, (data, body) => {
        const hasScreens = data.screens?.length > 0;
        const hasEvents = data.events?.length > 0;
        const hasSystem = data.system?.length > 0;
        if (!hasScreens && !hasEvents) return add(body, empty('Sem dados.'));

        add(body, h('p', { class: 'note' },
            `Últimos ${data.days} dias. A linha e a seta comparam com os ${data.days} dias anteriores.`));

        if (hasScreens) {
            add(body,
                h('h4', { class: 'nav-head' }, 'Telas'),
                navList(data.screens, data.screen_total, { slot: 's1' }),
                // Views of one reaction are a different kind of number (summed across every
                // category), so they stay out of the ranking and its total, as in v3.
                data.reaction ? h('p', { class: 'note' },
                    `Fora da lista: ${navTitle(data.reaction.screen_name)}, com ${fmt.int(data.reaction.view_count)} visualizações.`) : null,
            );
        }
        if (hasEvents) {
            add(body,
                h('h4', { class: 'nav-head' }, 'Eventos'),
                navList(data.events, data.event_total, { slot: 's2' }),
            );
        }
        if (hasSystem) {
            add(body, h('details', { class: 'more nav-system' },
                h('summary', null, `Sistema e sync (${fmt.int(data.system_total)} sinais)`),
                navList(data.system, data.system_total, { slot: 's3' }),
            ));
        }
    });

    // Right column: release rollout

    const latest = section('Versão mais recente', sources.distribution, (data, body) => {
        const newest = data.versions[0];
        add(body, h('div', { class: 'tiles' },
            newest ? tile(
                `Versão ${newest.appVersion}`,
                fmt.int(newest.uniqueUsers),
                `usuários, ${fmt.pct(newest.percentage)} do total`,
            ) : null,
            tile('Total hoje', fmt.int(data.totalUsers), 'usuários ativos'),
        ));
    }, { plain: true });

    const hourly = section('Adoção por hora', withSlots(sources.hourly), ({ data, slots: known }, body, self) => {
        self.setTitle(`Adoção por hora em ${fmt.dayShort(fmt.parseDay(data.date))} (${gmtLabel(utcOffsetOn(data.date))})`);
        if (data.hours.length === 0 || data.dayTotals.length === 0) return add(body, empty('Sem dados para este dia.'));

        // The API already counted this computer's day and hours (utcOffsetMinutes).
        const byLocalHour = new Map(data.hours.map((slot) => [slot.hour, slot.versions]));
        const usersAt = (localHour, keep) => (byLocalHour.get(localHour) ?? [])
            .filter((v) => keep(v.appVersion))
            .reduce((sum, v) => sum + v.uniqueUsers, 0);
        const hours = Array.from({ length: 24 }, (_, i) => i);

        const slots = versionSlots(data.dayTotals.map((v) => v.appVersion), known);
        const series = [...slots].map(([version, slot]) => ({
            name: version, slot, values: hours.map((hour) => usersAt(hour, (v) => v === version)),
        }));
        const others = hours.map((hour) => usersAt(hour, (v) => !slots.has(v)));
        if (others.some((value) => value > 0)) series.push({ name: 'Outras', slot: OTHER, values: others });

        add(body, stackedColumnChart(
            hours.map((hour) => ({ tick: fmt.hour(hour), title: `${fmt.hour(hour)}–${fmt.hour((hour + 1) % 24)}` })),
            series,
            { label: 'Usuários por hora, por versão do app', formatValue: fmt.int, firstColumn: 'Hora', totalLabel: 'usuários na hora' },
        ));
    });

    const distribution = section('Distribuição de versões', sources.distribution, (data, body) => {
        if (data.versions.length === 0) return add(body, empty('Sem dados de versões.'));
        const slots = versionSlots(data.versions.map((v) => v.appVersion));
        add(body,
            rankedBars(data.versions.slice(0, 8).map((v) => {
                const lastFor = LAST_SUPPORTED[v.appVersion];
                return {
                    name: v.appVersion,
                    tag: lastFor ? `Última p/ iOS ${lastFor.ios}` : null,
                    tagTitle: lastFor?.reason,
                    slot: slots.get(v.appVersion) ?? OTHER,
                    amount: v.uniqueUsers,
                    value: fmt.int(v.uniqueUsers),
                    detail: `(${fmt.pct(v.percentage)})`,
                };
            })),
            h('p', { class: 'note' }, `${fmt.int(data.totalUsers)} usuários hoje em ${fmt.int(data.versions.length)} versões.`),
        );
    });

    const trend = section('Tendência nos últimos 7 dias', withSlots(sources.trend), ({ data, slots: known }, body) => {
        const days = data.data;
        if (days.length === 0) return add(body, empty('Sem dados de tendência.'));
        const top = [...days[days.length - 1].versions]
            .sort((a, b) => b.uniqueUsers - a.uniqueUsers)
            .slice(0, 5)
            .map((v) => v.appVersion);
        const slots = versionSlots(top, known);
        add(body, multiLineChart(
            days.map((day) => {
                const when = fmt.parseDay(day.date);
                return { t: when.getTime(), tick: fmt.dayShort(when), title: fmt.dayLong(when) };
            }),
            top.map((version) => ({
                name: version,
                slot: slots.get(version) ?? OTHER,
                values: days.map((day) => day.versions.find((v) => v.appVersion === version)?.uniqueUsers ?? 0),
            })),
            { label: 'Usuários por dia das cinco versões mais usadas', formatValue: fmt.int, firstColumn: 'Dia' },
        ));
    }, { note: 'As cinco versões mais usadas no último dia.' });

    // Wiring

    const page = screen('Visão Geral', Object.values(sources),
        [unique, active, daily, iosVersions, deviceModels, deviceTypes, timezones, watch, optOut, navigation, latest, hourly, distribution, trend]);

    const datePicker = h('input', {
        type: 'date', value: rolloutDate, max: rolloutDate, 'aria-label': 'Dia da adoção por hora',
        onChange: (event) => {
            if (!event.target.value) return;
            rolloutDate = event.target.value;
            page.reload(hourly.from);
        },
    });

    const live = liveSection();
    const el = h('main', { class: 'page' },
        page.head,
        live.el,
        unique.el,
        h('div', { class: 'columns' },
            h('div', { class: 'column' },
                periodPicker,
                active.el,
                daily.el,
                h('h2', null, 'Dispositivos e sistema'),
                iosVersions.el,
                deviceModels.el,
                deviceTypes.el,
                timezones.el,
                watch.el,
                h('h2', null, 'Privacidade'),
                optOut.el,
                h('h2', null, 'Navegação no app'),
                navigation.el,
            ),
            h('div', { class: 'column' },
                h('div', { class: 'column-head' }, h('h2', null, 'Release rollout'), datePicker),
                latest.el,
                hourly.el,
                distribution.el,
                trend.el,
            ),
        ),
        dialogs,
    );

    page.start();
    return {
        el,
        destroy() {
            page.stop();
            live.stop();
        },
    };
}

// MARK: - Models of one device type

/** `iPad16,8`, `Mac16,12`: what the app sends for a model it has no name for. */
const isRawModel = (name) => /^[A-Za-z]+\d+,\d+$/.test(name);

/**
 * The most used models of a row of the device types card, over the same 30 days. Raw
 * identifiers and names given here can be changed; `onRename` runs after each change.
 */
function typeModelsDialog(parent, { device_type: type, count: total }, onRename) {
    const top = 10;
    const body = h('div', { class: 'section-body' }, empty('Carregando…'));
    let showAll = false;
    sheet(parent, `Modelos de ${type}`, 'Usuários nos últimos 30 dias', body);

    const onRenamed = () => {
        onRename();
        return load();
    };

    const draw = (models) => {
        const visible = showAll ? models : models.slice(0, top);
        put(body,
            rankedBars(visible.map((m) => ({
                ...modelName(m, onRenamed),
                amount: m.count,
                value: fmt.int(m.count),
                detail: `(${fmt.pct(fmt.share(m.count, total))})`,
            })), { numbered: true }),
            models.length > top ? h('div', { class: 'actions' },
                h('button', {
                    type: 'button', class: 'button small',
                    onClick: () => {
                        showAll = !showAll;
                        draw(models);
                    },
                }, showAll ? 'Mostrar menos' : `Mostrar todos (${fmt.int(models.length)})`),
            ) : null,
            visible.some((m) => isRawModel(m.model_name) || m.renamed_from.length)
                ? h('p', { class: 'note' }, 'Clique em um nome sublinhado para mudá-lo.') : null,
        );
    };

    const load = async () => {
        try {
            const models = await api.get(`v4/device-type-models/${encodeURIComponent(type)}`);
            if (!body.isConnected) return;
            if (models.length === 0) put(body, empty('Sem dados.'));
            else draw(models);
        } catch (error) {
            if (body.isConnected) put(body, empty(`Não deu para carregar. ${error.message}`));
        }
    };
    load();
}

/** The name of a model in the ranking and what it was renamed from, with what can be changed. */
function modelName({ model_name: name, renamed_from: from, is_merged: isMerged }, onRenamed) {
    // Changing a merged name would change the other model's logs too.
    const canRename = !isMerged && (from.length > 0 || isRawModel(name));
    // With more than one source, each can only be corrected from here on.
    const canSplit = isMerged || from.length > 1;
    return {
        name: canRename ? modelRenamer({
            label: name, oldName: name, current: name, onRenamed,
            hint: 'Troca o nome em todos os registros, inclusive nos próximos.',
        }) : name,
        note: from.length ? [
            isMerged ? 'inclui ' : 'era ',
            from.map((reported, i) => [
                i ? ', ' : null,
                canSplit ? modelRenamer({
                    label: reported, oldName: reported, current: name, onRenamed,
                    hint: `Vale só para os próximos registros de ${reported}. Os antigos já se misturaram e ficam como estão.`,
                }) : reported,
            ]),
        ] : null,
    };
}

/**
 * `label` as a button that turns into a text field, to rename `oldName` in every log it
 * has and in the next ones. `current` is the name it goes by now.
 */
function modelRenamer({ label, oldName, current, hint, onRenamed }) {
    const el = h('span', { class: 'rename' });
    const showName = () => put(el, h('button', {
        type: 'button', class: 'rename-name', title: 'Renomear', onClick: edit,
    }, label));
    const cancel = () => {
        showName();
        el.firstChild.focus();
    };

    function edit() {
        const input = h('input', { type: 'text', value: current, required: true, autocomplete: 'off', 'aria-label': `Novo nome de ${oldName}` });
        const save = h('button', { type: 'submit', class: 'button small primary' }, 'Salvar');
        const back = h('button', { type: 'button', class: 'button small', onClick: cancel }, 'Cancelar');
        const message = h('p', { class: 'form-error', role: 'alert' });
        const form = h('form', null, input, save, back, h('small', null, hint), message);
        const busy = (value) => {
            input.disabled = save.disabled = back.disabled = value;
        };

        /** The name in use that the person already agreed to merge into. */
        let agreedTo = null;
        const ask = (name) => {
            agreedTo = name;
            save.textContent = name ? 'Juntar mesmo assim' : 'Salvar';
            message.textContent = name ? `Já existe “${name}”. Se continuar, os registros dos dois se misturam e não dá mais para separar os antigos.` : '';
        };
        input.addEventListener('input', () => ask(null));

        form.addEventListener('submit', async (event) => {
            event.preventDefault();
            const newName = input.value.trim();
            if (newName === current) return cancel();
            if (!newName) {
                message.textContent = 'Digite um nome.';
                return;
            }
            busy(true);
            try {
                if (agreedTo !== newName && (await api.get('v3/all-device-model-names')).includes(newName)) {
                    ask(newName);
                    busy(false);
                    input.focus();
                    return;
                }
                await api.post(`v4/replace-device-model-name?${new URLSearchParams({ oldName, newName })}`);
            } catch (failure) {
                ask(null);
                message.textContent = `Não deu para renomear. ${failure.message}`;
                busy(false);
                return;
            }
            await onRenamed();
        });
        // Escape leaves the field, not the whole sheet.
        form.addEventListener('keydown', (event) => {
            if (event.key !== 'Escape') return;
            event.preventDefault();
            if (!input.disabled) cancel();
        });
        put(el, form);
        input.focus();
        input.select();
    }

    showName();
    return el;
}

// MARK: - History of one iOS version or device model

/** Devices whose last iOS is this one, as `lastSupportedIOSVersion` in MedoHelper. */
const LAST_IOS_FOR = {
    15: ['iPhone 6s', 'iPhone 6s Plus', 'iPhone 7', 'iPhone 7 Plus', 'iPhone SE'],
    16: ['iPhone 8', 'iPhone 8 Plus', 'iPhone X'],
    18: ['iPhone XR', 'iPhone XS', 'iPhone XS Max'],
    26: ['iPhone 11', 'iPhone 11 Pro', 'iPhone 11 Pro Max', 'iPhone SE (2nd generation)'],
};

/** A straight line through the points, by least squares. */
function trendOf(points) {
    const n = points.length;
    if (n < 2) return null;
    const sumX = points.reduce((sum, p) => sum + p.t, 0);
    const sumY = points.reduce((sum, p) => sum + p.y, 0);
    const sumXY = points.reduce((sum, p) => sum + p.t * p.y, 0);
    const sumXX = points.reduce((sum, p) => sum + p.t * p.t, 0);
    const denominator = n * sumXX - sumX * sumX;
    if (denominator === 0) return null;
    const slope = (n * sumXY - sumX * sumY) / denominator;
    const intercept = (sumY - slope * sumX) / n;
    // An end that would dip under zero stops where the line reaches it instead.
    const zeroAt = slope === 0 ? null : -intercept / slope;
    return [points[0], points[n - 1]].map((p) => {
        const y = slope * p.t + intercept;
        return y < 0 && zeroAt !== null ? { t: zeroAt, y: 0 } : { t: p.t, y: Math.max(0, y) };
    });
}

const percentAxis = (value) => `${value.toLocaleString('pt-BR', { maximumFractionDigits: 1 })}%`;

/** Loads `path` and draws one history into `body`: % of all users per month. */
function historyChart(body, { title, path }) {
    put(body, empty('Carregando…'));
    api.get(path).then(({ history }) => {
        if (!body.isConnected) return;
        if (history.length === 0) return put(body, empty('Sem dados históricos.'));

        const months = history.map((month) => {
            const when = fmt.parseMonth(month.month);
            return { ...month, when, t: when.getTime(), y: fmt.share(month.count, month.total) };
        });
        // The median is of users, so the line sits at the month closest to it.
        const middle = fmt.median(months.map((m) => m.count).filter((count) => count > 0));
        const nearest = months.reduce((best, m) => (Math.abs(m.count - middle) < Math.abs(best.count - middle) ? m : best));
        const trend = trendOf(months);
        let showTrend = false;

        const draw = () => {
            put(body,
                lineChart(
                    months.map((m) => ({
                        t: m.t, y: m.y, tick: fmt.monthShort(m.when), title: fmt.monthLong(m.when),
                        value: `${fmt.pct(m.y)} (${fmt.int(m.count)} de ${fmt.int(m.total)})`,
                    })),
                    {
                        label: `${title}: % do total de usuários por mês`,
                        height: 260,
                        wholeNumbers: false,
                        formatY: percentAxis,
                        reference: middle > 0 ? { y: nearest.y, label: `Mediana: ${fmt.int(middle)} usuários` } : null,
                        trend: showTrend ? trend : null,
                        table: {
                            columns: ['Mês', '% do total', 'Usuários', 'Total'],
                            rows: months.map((m) => [fmt.monthLong(m.when), fmt.pct(m.y), fmt.int(m.count), fmt.int(m.total)]),
                        },
                    },
                ),
                trend ? h('label', { class: 'check' },
                    h('input', {
                        type: 'checkbox', checked: showTrend,
                        onChange: (event) => {
                            showTrend = event.target.checked;
                            draw();
                        },
                    }),
                    'Linha de tendência',
                ) : null,
            );
        };
        draw();
    }).catch((error) => {
        if (body.isConnected) put(body, empty(`Não deu para carregar. ${error.message}`));
    });
}

function historyDialog(parent, { title, path }) {
    const body = h('div', { class: 'section-body' });
    sheet(parent, title, '% do total de usuários ao longo do tempo', body);
    historyChart(body, { title, path });
}

/**
 * Lines of several histories on one chart, from `[{ name, history }]` where `history`
 * is `[{ month, count, total }]`. The seven largest in the latest month get a color;
 * the rest are added up as "Outras".
 */
function combinedHistoryChart(histories, label, { foldRest = true } = {}) {
    const months = [...new Set(histories.flatMap((item) => item.history.map((m) => m.month)))].sort();
    const totals = new Map();
    for (const item of histories) {
        for (const m of item.history) totals.set(m.month, Math.max(totals.get(m.month) ?? 0, m.total));
    }
    // Months before anyone was counted say nothing.
    const counted = months.filter((month) => (totals.get(month) ?? 0) > 0);
    if (counted.length === 0) return empty('Sem dados históricos.');

    const countIn = (item, month) => item.history.find((m) => m.month === month)?.count ?? null;
    const last = counted[counted.length - 1];
    const ranked = [...histories].sort((a, b) => (countIn(b, last) ?? 0) - (countIn(a, last) ?? 0));
    const shown = ranked.slice(0, MAX_SERIES);
    const rest = ranked.slice(MAX_SERIES);

    const series = shown.map((item, i) => ({
        name: item.name,
        slot: `s${i + 1}`,
        values: counted.map((month) => {
            const count = countIn(item, month);
            return count === null ? null : fmt.share(count, totals.get(month));
        }),
    }));
    // A long tail drawn as one line can dwarf every line it hides: then it's a sentence instead.
    let restNote = null;
    if (rest.length && !foldRest) {
        const restCount = rest.reduce((sum, item) => sum + (countIn(item, last) ?? 0), 0);
        restNote = h('p', { class: 'note' },
            `Os outros ${rest.length} modelos somam ${fmt.pct(fmt.share(restCount, totals.get(last)))} em ${fmt.monthLong(fmt.parseMonth(last))}.`);
    } else if (rest.length) {
        series.push({
            name: `Outras (${rest.length})`,
            slot: OTHER,
            values: counted.map((month) => fmt.share(rest.reduce((sum, item) => sum + (countIn(item, month) ?? 0), 0), totals.get(month))),
        });
    }

    return [
        multiLineChart(
            counted.map((month) => {
                const when = fmt.parseMonth(month);
                return { t: when.getTime(), tick: fmt.monthShort(when), title: fmt.monthLong(when) };
            }),
            series,
            { label, height: 280, formatValue: fmt.pct, formatY: percentAxis, wholeNumbers: false, firstColumn: 'Mês' },
        ),
        restNote,
    ];
}

/** "Ver todos combinados": every history in `items` (`[{ name, path }]`) on one chart. */
function combinedDialog(parent, title, items) {
    const body = h('div', { class: 'section-body' }, empty('Carregando…'));
    sheet(parent, title, '% do total de usuários ao longo do tempo', body);
    Promise.all(items.map(async (item) => ({ name: item.name, history: (await api.get(item.path)).history })))
        .then((histories) => {
            if (body.isConnected) put(body, combinedHistoryChart(histories, title));
        })
        .catch((error) => {
            if (body.isConnected) put(body, empty(`Não deu para carregar. ${error.message}`));
        });
}

/** The history of an iOS version, with a second tab for the devices that run it. */
function iosVersionDialog(parent, major) {
    const title = `iOS ${major}`;
    const body = h('div', { class: 'section-body' });
    let devices;

    const showDevices = () => {
        put(body, empty('Carregando…'));
        devices ??= api.get(`v3/ios-version-device-breakdown/${encodeURIComponent(major)}`);
        devices.then((data) => {
            if (!body.isConnected) return;
            const histories = data.devices.map((device) => ({
                name: device.model_name,
                // The breakdown has counts only: the share is of this iOS version's users.
                history: device.history,
            }));
            // Each month's total is everyone on this version that month.
            const totals = new Map();
            for (const item of histories) {
                for (const m of item.history) totals.set(m.month, (totals.get(m.month) ?? 0) + m.count);
            }
            for (const item of histories) {
                item.history = item.history.map((m) => ({ ...m, total: totals.get(m.month) }));
            }
            const lastOn = (LAST_IOS_FOR[major] ?? []).filter((name) => histories.some((item) => item.name === name));
            put(body,
                combinedHistoryChart(histories, `Aparelhos no iOS ${major}, % por mês`, { foldRest: false }),
                lastOn.length ? h('p', { class: 'note' }, `O iOS ${major} é a última versão para: ${lastOn.join(', ')}.`) : null,
            );
        }).catch((error) => {
            devices = undefined;
            if (body.isConnected) put(body, empty(`Não deu para carregar. ${error.message}`));
        });
    };

    const tabs = segmented(`Vista do ${title}`, `ios-${major}-view`, [
        { id: 'trend', label: 'Tendência' },
        { id: 'devices', label: 'Dispositivos' },
    ], 'trend', (id) => {
        if (id === 'trend') historyChart(body, { title, path: `v3/ios-version-history/${encodeURIComponent(major)}` });
        else showDevices();
    });
    tabs.classList.add('compact');

    sheet(parent, title, '% do total de usuários ao longo do tempo', tabs, body);
    historyChart(body, { title, path: `v3/ios-version-history/${encodeURIComponent(major)}` });
}

// MARK: - Search

/** Release years of Apple devices, to group the model picker. `DeviceModelSearchSheet`'s table. */
const DEVICE_YEARS = [
    [2014, ['iPad Air 2']],
    [2015, ['iPhone 6s', 'iPhone 6s Plus', 'iPad mini 4', 'iPad Pro (12.9-inch) (1st generation)']],
    [2016, ['iPhone 7', 'iPhone 7 Plus', 'iPhone SE', 'iPad Pro (9.7-inch)']],
    [2017, ['iPhone 8', 'iPhone 8 Plus', 'iPhone X', 'iPad (5th generation)', 'iPad Pro (10.5-inch)', 'iPad Pro (12.9-inch) (2nd generation)']],
    [2018, ['iPhone XR', 'iPhone XS', 'iPhone XS Max', 'iPad (6th generation)', 'iPad Pro (11-inch) (1st generation)', 'iPad Pro (12.9-inch) (3rd generation)']],
    [2019, ['iPhone 11', 'iPhone 11 Pro', 'iPhone 11 Pro Max', 'iPod touch (7th generation)', 'iPad mini (5th generation)', 'iPad (7th generation)', 'iPad Air (3rd generation)']],
    [2020, ['iPhone 12', 'iPhone 12 mini', 'iPhone 12 Pro', 'iPhone 12 Pro Max', 'iPhone SE (2nd generation)', 'iPad (8th generation)', 'iPad Air (4th generation)', 'iPad Pro (11-inch) (2nd generation)', 'iPad Pro (12.9-inch) (4th generation)']],
    [2021, ['iPhone 13', 'iPhone 13 mini', 'iPhone 13 Pro', 'iPhone 13 Pro Max', 'iPad mini (6th generation)', 'iPad (9th generation)', 'iPad Air (5th generation)', 'iPad Pro (11-inch) (3rd generation)', 'iPad Pro (12.9-inch) (5th generation)']],
    [2022, ['iPhone 14', 'iPhone 14 Plus', 'iPhone 14 Pro', 'iPhone 14 Pro Max', 'iPhone SE (3rd generation)', 'iPad (10th generation)', 'iPad Pro (12.9-inch) (6th generation)', 'iPad Pro (11-inch) (4th generation)']],
    [2023, ['iPhone 15', 'iPhone 15 Plus', 'iPhone 15 Pro', 'iPhone 15 Pro Max']],
    [2024, ['iPhone 16', 'iPhone 16 Plus', 'iPhone 16 Pro', 'iPhone 16 Pro Max', 'iPad mini (A17 Pro)', 'iPad Air 11-inch (M2)', 'iPad Air 13-inch (M2)', 'iPad Pro 11-inch (M4)', 'iPad Pro 13-inch (M4)']],
    [2025, ['iPhone 16e', 'iPhone 17', 'iPhone 17 Pro', 'iPhone 17 Pro Max', 'iPhone Air', 'iPad (A16)', 'iPad Air 11-inch (M3)', 'iPad Air 13-inch (M3)']],
    [2026, ['iPhone 17e', 'iPhone 18 Pro', 'iPhone 18 Pro Max', 'iPhone Duo']],
];

/** The model names grouped the way MedoHelper's picker groups them. */
function groupDeviceModels(names) {
    const real = names.filter((name) => !name.startsWith('Simulator'));
    const isOther = (name) => ['Apple TV', 'Apple Vision', 'Mac'].some((prefix) => name.startsWith(prefix));
    const dated = new Set(DEVICE_YEARS.flatMap(([, devices]) => devices));
    const iPhonesFirst = (a, b) => (a.startsWith('iPhone') !== b.startsWith('iPhone') ? (a.startsWith('iPhone') ? -1 : 1) : a.localeCompare(b));

    const groups = DEVICE_YEARS
        .map(([year, devices]) => ({ label: String(year), models: real.filter((name) => devices.includes(name)).sort(iPhonesFirst) }));
    const undated = real.filter((name) => !isOther(name) && !isRawModel(name) && !dated.has(name));
    if (undated.length) groups.unshift({ label: 'Sem ano', models: undated });
    groups.push({ label: 'Outros', models: real.filter(isOther) });
    groups.push({ label: 'Identificadores', models: real.filter(isRawModel) });
    return groups.filter((group) => group.models.length);
}

/** A sheet with a picker of every name the server knows, and the history of the one picked. */
function searchDialog(parent, { title, subtitle, listPath, placeholder, groups, itemTitle, historyPath }) {
    const body = h('div', { class: 'section-body' });
    const picker = h('select', { 'aria-label': title, disabled: true }, h('option', { value: '' }, 'Carregando…'));
    picker.addEventListener('change', () => {
        const name = picker.value;
        if (!name) return put(body, empty('Escolha um item acima para ver o histórico.'));
        historyChart(body, { title: itemTitle(name), path: historyPath(name) });
    });
    sheet(parent, title, subtitle, picker, body);

    api.get(listPath).then((names) => {
        put(picker,
            h('option', { value: '' }, placeholder),
            groups(names).map((group) => (group.label
                ? h('optgroup', { label: group.label }, group.models.map((name) => h('option', { value: name }, itemTitle(name))))
                : group.models.map((name) => h('option', { value: name }, itemTitle(name))))),
        );
        picker.disabled = false;
        picker.focus();
        put(body, empty('Escolha um item acima para ver o histórico.'));
    }).catch((error) => {
        put(picker, h('option', { value: '' }, 'Não deu para carregar'));
        put(body, empty(`Não deu para carregar. ${error.message}`));
    });
}
