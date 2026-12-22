// "Agora no app": what people are doing right now, at the top of Visão Geral, as a feed or
// as journeys (`journeys.js`). Asks the server every few seconds and lets the new events in
// one at a time, so they arrive as a stream instead of in bursts.

import { api } from './api.js';
import { h, put } from './dom.js';
import * as fmt from './format.js';
import { journeysView } from './journeys.js';
import { ago, KINDS } from './live-events.js';
import { segmented } from './page.js';

const POLL_EVERY = 10_000;
const VISIBLE_EVENTS = 5;
/** With nothing newer than this, the section says "Agora há pouco" instead. */
const LIVE_FOR = 5 * 60_000;
/** The slowest pace between two events. A longer queue goes faster, to fit in one poll. */
const MAX_GAP = 2_000;

export function liveSection() {
    const title = h('h2', null, 'Agora no app');
    const count = h('strong', { class: 'live-count' }, '–');
    const countLabel = h('span', { class: 'note' }, 'pessoas ativas nos últimos 5 minutos');
    const bars = h('div', { class: 'live-bars', role: 'img' });
    const feed = h('ol', { class: 'live-feed' });
    const status = h('p', { class: 'placeholder' }, 'Carregando…');
    const journeys = journeysView();
    const body = h('div', { class: 'live-body' },
        h('div', { class: 'live-now' },
            h('p', { class: 'live-total' }, count, ' ', countLabel),
            bars,
            h('p', { class: 'note' }, 'Atividade nos últimos 30 minutos'),
        ),
        h('div', { class: 'live-stream' }, feed, status),
    );
    const picker = segmented('O que mostrar', 'live-view', [
        { id: 'feed', label: 'Ações' }, { id: 'journeys', label: 'Jornadas' },
    ], 'feed', (id) => {
        body.hidden = id === 'journeys';
        journeys.toggle(id === 'journeys');
    });
    const el = h('section', { class: 'card live' },
        h('header', { class: 'live-head' }, h('span', { class: 'live-dot', 'aria-hidden': 'true' }), title, picker),
        body,
        journeys.el,
    );

    /** Events already shown or waiting, by ID. */
    let known = new Set();
    /** Waiting to come in, oldest first. */
    let queue = [];
    /** On screen, newest first: `{ row, time, date }`. */
    let shown = [];
    let newest = 0;
    /** How far this computer's clock is behind the server's. */
    let clockOffset = 0;
    let first = true;
    let stopped = false;
    let loading = false;
    let pollTimer;
    let releaseTimer;

    function show(event, delay = 0) {
        const [emoji, slot, text, name] = KINDS[event.kind];
        const subject = event.subject ? name?.(event.subject) : null;
        const date = Date.parse(event.dateTime) - clockOffset;
        const time = h('time', { class: 'note', datetime: event.dateTime }, ago(date));
        const row = h('li', { class: 'live-event', vars: { '--delay': `${delay}ms` } },
            h('div', { class: 'live-event-inner' },
                h('span', { class: 'live-emoji', 'aria-hidden': 'true', vars: { '--live-color': `var(--${slot})` } }, emoji),
                h('span', { class: 'live-text' }, `Alguém ${text(event.subject)}`, subject ? ' ' : null, subject ? h('strong', null, subject) : null),
                time,
            ),
        );
        // Plays arrive a few seconds late, and from older app versions hours late, so an
        // event goes where its time puts it, which isn't always the top.
        const place = shown.findIndex((item) => item.date <= date);
        const at = place === -1 ? shown.length : place;
        feed.insertBefore(row, shown[at]?.row ?? null);
        shown.splice(at, 0, { row, time, date });
        for (const old of shown.splice(VISIBLE_EVENTS)) old.row.remove();
        newest = Math.max(newest, date);
        updateTimes();
    }

    function updateTimes() {
        for (const item of shown) item.time.textContent = ago(item.date);
        const live = Date.now() - newest < LIVE_FOR;
        el.classList.toggle('is-live', live);
        title.textContent = live ? 'Agora no app' : 'Agora há pouco';
    }

    function release() {
        clearTimeout(releaseTimer);
        // What's older than everything on screen would come in and go right out.
        const oldest = shown.length < VISIBLE_EVENTS ? 0 : shown.at(-1).date;
        queue = queue.filter((event) => Date.parse(event.dateTime) - clockOffset > oldest);
        if (stopped || queue.length === 0) return;
        const gap = Math.min(MAX_GAP, POLL_EVERY / (queue.length + 1));
        show(queue.shift());
        releaseTimer = setTimeout(release, gap);
    }

    function receive(data) {
        clockOffset = Date.parse(data.generatedAt) - Date.now();

        // A newer server can send kinds this page doesn't know yet.
        const events = data.events.filter((event) => KINDS[event.kind]);
        const fresh = events.filter((event) => !known.has(event.id)).reverse();
        known = new Set(events.map((event) => event.id));

        if (first) {
            const latest = fresh.slice(-VISIBLE_EVENTS);
            latest.forEach((event, i) => show(event, (latest.length - 1 - i) * 90));
            first = false;
        } else {
            // After a while in another tab, only the latest are worth playing.
            queue = [...queue, ...fresh]
                .sort((a, b) => Date.parse(a.dateTime) - Date.parse(b.dateTime))
                .slice(-VISIBLE_EVENTS * 2);
            release();
        }

        const total = fmt.int(data.activeNow);
        if (count.textContent !== total) {
            count.textContent = total;
            count.classList.remove('bump');
            void count.offsetWidth; // Restarts the animation.
            count.classList.add('bump');
        }
        countLabel.textContent = data.activeNow === 1 ? 'pessoa ativa nos últimos 5 minutos' : 'pessoas ativas nos últimos 5 minutos';

        drawBars(data.perMinute);
        status.hidden = events.length > 0;
        status.textContent = 'Nada nas últimas 24 horas.';
        updateTimes();
    }

    function drawBars(perMinute) {
        const max = Math.max(1, ...perMinute);
        if (bars.children.length !== perMinute.length) put(bars, perMinute.map(() => h('i')));
        perMinute.forEach((value, i) => bars.children[i].style.setProperty('--level', value / max));
        const sum = perMinute.reduce((a, b) => a + b, 0);
        bars.setAttribute('aria-label', `${fmt.int(sum)} ${sum === 1 ? 'evento' : 'eventos'} nos últimos 30 minutos`);
    }

    async function poll() {
        clearTimeout(pollTimer);
        // Nobody is looking: `visibilitychange` starts it again.
        if (stopped || loading || document.hidden) return;
        loading = true;
        try {
            const data = await api.get('v4/live-activity');
            if (stopped) return;
            receive(data);
        } catch (error) {
            if (stopped) return;
            // What's on screen stays, and the next poll tries again.
            status.hidden = false;
            status.textContent = `Não deu para atualizar. ${error.message} Tentando de novo…`;
        } finally {
            loading = false;
            if (!stopped) pollTimer = setTimeout(poll, POLL_EVERY);
        }
    }

    const clock = setInterval(updateTimes, 1_000);
    document.addEventListener('visibilitychange', poll);
    poll();

    return {
        el,
        stop() {
            stopped = true;
            journeys.toggle(false);
            clearTimeout(pollTimer);
            clearTimeout(releaseTimer);
            clearInterval(clock);
            document.removeEventListener('visibilitychange', poll);
        },
    };
}
