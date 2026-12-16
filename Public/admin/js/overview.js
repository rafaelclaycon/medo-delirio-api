// Visão Geral: the same numbers as MedoHelper's first screen (AnalyticsView.swift).
// Left column: who uses the app and on what. Right column: how a release spreads.

import { api } from './api.js';
import { lineChart, multiLineChart, rankedBars, stackedColumnChart, MAX_SERIES, OTHER } from './charts.js';
import { add, h, put } from './dom.js';
import * as fmt from './format.js';

const REFRESH_EVERY = 10 * 60 * 1000;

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

/** The last app version that runs on an iOS release the app has since dropped. */
const LAST_SUPPORTED = {
    '7.7.2': { ios: '15', reason: 'Aparelhos como iPhone 6s/7/SE (1ª ger.) não passam do iOS 15; não têm como atualizar.' },
    '8.6.4': { ios: '16', reason: 'iPhone 8/8 Plus/X não passam do iOS 16; não têm como atualizar.' },
    '10.3.2': { ios: '17', reason: 'Todo aparelho com iOS 17 roda iOS 18; provavelmente só não atualizaram o sistema (ou estão sem atualização automática).' },
    '13.1': { ios: '18', reason: 'iPhone XS/XR não recebem o iOS 26; sem como atualizar. Quem pode, provavelmente evita o Liquid Glass.' },
};

/** `didViewSoundsTab` → "Sounds Tab". The same rules as `ScreenViewStat.displayName`. */
function screenTitle(screenName) {
    if (screenName === 'didViewSpecificReaction') return 'Reactions (Categorias)';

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

// MARK: - Loading

/** One request shared by every card that shows part of its answer. */
function source(fetcher) {
    let promise;
    return {
        get: () => (promise ??= fetcher()),
        reset() {
            promise = undefined;
        },
    };
}

/**
 * A piece of the page that loads by itself: its own "carregando", its own error with a
 * retry, and on a refresh it keeps what it shows, dimmed, until the new numbers arrive.
 *
 * @param render `(data, body, section)` fills `body`.
 * @param options.plain no card around it and no heading (the rows of big numbers).
 */
function section(title, from, render, { plain = false, note } = {}) {
    const heading = h('h3', null, title);
    const body = h('div', { class: 'section-body' });
    const el = h('section', { class: plain ? 'plain' : 'card' },
        plain ? null : h('header', { class: 'card-head' }, heading, note ? h('p', { class: 'note' }, note) : null),
        body,
    );

    let request = 0;
    let filled = false;
    const self = {
        el,
        from,
        retry: () => self.reload(),
        setTitle: (text) => {
            heading.textContent = text;
        },
        async reload() {
            const mine = ++request;
            if (filled) el.classList.add('refreshing');
            else put(body, h('p', { class: 'placeholder' }, 'Carregando…'));

            try {
                const data = await from.get();
                if (mine !== request) return;
                put(body);
                render(data, body, self);
                filled = true;
            } catch (error) {
                if (mine !== request) return;
                filled = false;
                put(body, h('p', { class: 'placeholder' },
                    `Não deu para carregar. ${error.message} `,
                    h('button', { type: 'button', class: 'button small', onClick: () => self.retry() }, 'Tentar de novo'),
                ));
            } finally {
                if (mine === request) el.classList.remove('refreshing');
            }
        },
    };
    return self;
}

function tile(label, value, caption) {
    return h('div', { class: 'tile' },
        h('p', { class: 'tile-label' }, label),
        h('p', { class: 'tile-value' }, value),
        caption ? h('p', { class: 'tile-caption' }, caption) : null,
    );
}

function empty(text) {
    return h('p', { class: 'placeholder' }, text);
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
        navigation: source(() => api.get('v3/navigation-analytics')),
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

    const periodPicker = h('fieldset', { class: 'segmented' },
        h('legend', { class: 'visually-hidden' }, 'Período dos usuários ativos'),
        PERIODS.map((item) => h('label', null,
            h('input', {
                type: 'radio', name: 'period', value: item.id, checked: item === period,
                onChange: () => {
                    period = item;
                    reload(sources.active);
                },
            }),
            h('span', null, item.label),
        )),
    );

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
        add(body, rankedBars(versions.map((v) => ({
            name: `iOS ${v.major_version}`,
            amount: v.count,
            value: fmt.int(v.count),
            detail: `(${fmt.pct(fmt.share(v.count, total))})`,
            onSelect: () => historyDialog(dialogs, {
                title: `iOS ${v.major_version}`,
                path: `v3/ios-version-history/${encodeURIComponent(v.major_version)}`,
            }),
        }))));
    }, { note: 'Clique em uma versão para ver a evolução mês a mês.' });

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
                models.length > 5 ? h('button', {
                    type: 'button', class: 'button small',
                    onClick: () => {
                        showAll = !showAll;
                        draw();
                    },
                }, showAll ? 'Mostrar menos' : 'Mostrar mais') : null,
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
        }))));
    });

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

    const navigation = section('Telas mais acessadas', sources.navigation, (data, body) => {
        // Views of one reaction are a different kind of number, so they stay out of the
        // ranking and of its total.
        const reaction = data.top_screens.find((screen) => screen.screen_name === 'didViewSpecificReaction');
        const screens = data.top_screens.filter((screen) => screen !== reaction);
        const total = data.total_views - (reaction?.view_count ?? 0);
        if (screens.length === 0) return add(body, empty('Sem dados.'));
        add(body,
            h('p', { class: 'note' }, `${fmt.int(total)} visualizações.`),
            rankedBars(screens.slice(0, 15).map((screen) => ({
                name: screenTitle(screen.screen_name),
                amount: screen.view_count,
                value: fmt.int(screen.view_count),
                detail: `(${fmt.pct(fmt.share(screen.view_count, total))})`,
            }))),
            reaction ? h('p', { class: 'note' },
                `Fora da lista: ${screenTitle(reaction.screen_name)}, com ${fmt.int(reaction.view_count)} visualizações.`) : null,
        );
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

    const sections = [unique, active, daily, iosVersions, deviceModels, deviceTypes, timezones, watch, navigation, latest, hourly, distribution, trend];
    // A retry asks the server again, for every card that shows the same answer.
    for (const item of sections) item.retry = () => reload(item.from);

    function reload(from) {
        from.reset();
        for (const item of sections) {
            if (item.from === from) item.reload();
        }
    }

    const updated = h('span', { class: 'note' });
    function reloadAll() {
        for (const from of Object.values(sources)) from.reset();
        for (const item of sections) item.reload();
        updated.textContent = `Atualizado às ${fmt.time(new Date())}`;
    }

    const datePicker = h('input', {
        type: 'date', value: rolloutDate, max: rolloutDate, 'aria-label': 'Dia da adoção por hora',
        onChange: (event) => {
            if (!event.target.value) return;
            rolloutDate = event.target.value;
            reload(hourly.from);
        },
    });

    const el = h('main', { class: 'page' },
        h('header', { class: 'page-head' },
            h('h1', null, 'Visão Geral'),
            updated,
            h('button', { type: 'button', class: 'button', onClick: reloadAll }, 'Atualizar'),
        ),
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

    reloadAll();
    const timer = setInterval(reloadAll, REFRESH_EVERY);
    return {
        el,
        destroy() {
            clearInterval(timer);
        },
    };
}

// MARK: - History of one iOS version or device model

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

function historyDialog(parent, { title, path }) {
    const body = h('div', { class: 'section-body' }, empty('Carregando…'));
    const dialog = h('dialog', { class: 'sheet', 'aria-label': title },
        h('header', { class: 'card-head' },
            h('h2', null, title),
            h('p', { class: 'note' }, '% do total de usuários ao longo do tempo'),
            h('button', { type: 'button', class: 'button small close', onClick: () => dialog.close() }, 'Fechar'),
        ),
        body,
    );
    dialog.addEventListener('close', () => dialog.remove());
    // A click on the backdrop lands on the dialog itself, not on what's inside it.
    dialog.addEventListener('click', (event) => {
        if (event.target === dialog) dialog.close();
    });
    add(parent, dialog);
    dialog.showModal();

    api.get(path).then(({ history }) => {
        if (!dialog.isConnected) return;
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
                        formatY: (value) => `${value.toLocaleString('pt-BR', { maximumFractionDigits: 1 })}%`,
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
        if (dialog.isConnected) put(body, empty(`Não deu para carregar. ${error.message}`));
    });
}
