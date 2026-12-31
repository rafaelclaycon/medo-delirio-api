// "Jornadas" in the live section: one lane per person, with what they did in this visit
// linked from left to right. The face at the end of each chain walks to the right as time
// passes, and what the person does next lands where it stands.

import { api } from './api.js';
import { h, put } from './dom.js';
import * as fmt from './format.js';
import { ago, KINDS } from './live-events.js';

const POLL_EVERY = 5_000;
const LANES = 5;
/** Without anything new for this long, someone gives their lane to whoever is around. */
const IDLE_AFTER = 5 * 60_000;
/** The end of a chain that plays when it comes in, and the time between its steps. */
const PLAYED_STEPS = 4;
const STEP_EVERY = 650;
/** Links shorter than this don't say how long they took. */
const LABEL_AFTER = 10_000;

/** Nobody's name: just something to tell the lanes apart. */
const FACES = [
    ['🦊', 'Raposa'], ['🐸', 'Sapo'], ['🐼', 'Panda'], ['🦁', 'Leão'], ['🐨', 'Coala'], ['🐯', 'Tigre'],
    ['🐵', 'Macaco'], ['🦉', 'Coruja'], ['🐧', 'Pinguim'], ['🦜', 'Papagaio'], ['🐢', 'Tartaruga'], ['🐙', 'Polvo'],
    ['🦋', 'Borboleta'], ['🐝', 'Abelha'], ['🦄', 'Unicórnio'], ['🐳', 'Baleia'], ['🦥', 'Preguiça'], ['🦦', 'Lontra'],
    ['🐊', 'Jacaré'], ['🦩', 'Flamingo'], ['🐞', 'Joaninha'], ['🦔', 'Ouriço'], ['🐰', 'Coelho'], ['🐺', 'Lobo'],
];

/** How long a link is after `ms`: fast in the first seconds, then slower and slower. */
const reach = (ms) => 20 + 100 * (1 - Math.exp(-Math.max(0, ms) / 90_000));

function duration(ms) {
    const seconds = Math.round(ms / 1000);
    return seconds < 60 ? `${seconds} s` : `${Math.round(seconds / 60)} min`;
}

/** The same thing done again right after is one step, with how many times. */
function steps(events) {
    const list = [];
    for (const event of events) {
        const last = list.at(-1);
        if (last && last.kind === event.kind && last.subject === event.subject) {
            last.times += 1;
            last.until = event.date;
        } else {
            list.push({ ...event, times: 1, until: event.date });
        }
    }
    return list;
}

// MARK: - A lane

function lane(journey, face) {
    const chain = h('ol', { class: 'journey-chain' });
    const tail = h('li', { class: 'journey-tail', 'aria-hidden': 'true' });
    const walker = h('li', { class: 'journey-walker', 'aria-hidden': 'true' }, face[0]);
    const track = h('div', { class: 'journey-track', tabindex: '0', role: 'group', 'aria-label': `O que ${face[1]} fez` }, chain);
    const summary = h('p', { class: 'note' });
    const device = h('p', { class: 'note' });
    const el = h('li', { class: 'journey' },
        h('header', { class: 'journey-head' }, h('strong', null, face[1]), summary),
        track,
        device,
    );

    let events = journey.events;
    const showDevice = ({ deviceModel, appVersion, systemVersion }) => {
        device.textContent = [
            deviceModel ?? 'Aparelho desconhecido',
            appVersion && `app ${appVersion}`,
            systemVersion,
        ].filter(Boolean).join(' · ');
    };
    /** On screen: `{ step, el, count }`. */
    let shown = [];
    /** Steps waiting for their turn. */
    let queue = [];
    let timer;
    /** Follows the walker, unless someone went back to see the beginning. */
    let following = true;

    const letGo = () => {
        following = false;
    };
    track.addEventListener('pointerdown', letGo);
    track.addEventListener('keydown', letGo);
    track.addEventListener('wheel', (event) => {
        if (event.deltaX !== 0 || event.shiftKey) letGo();
    }, { passive: true });
    track.addEventListener('scroll', () => {
        if (track.scrollWidth - track.clientWidth - track.scrollLeft < 10) following = true;
    });

    function node(step, animated) {
        const [emoji, slot, text, name] = KINDS[step.kind];
        const subject = step.subject ? name?.(step.subject) : null;
        const count = h('span', { class: 'journey-times' });
        const el = h('li', { class: `journey-step${animated ? ' landing' : ''}`, title: new Date(step.date).toLocaleTimeString('pt-BR') },
            h('span', { class: 'live-emoji', 'aria-hidden': 'true', vars: { '--live-color': `var(--${slot})` } }, emoji, count),
            h('span', { class: 'journey-text' }, text(step.subject), subject ? ' ' : null, subject ? h('strong', null, subject) : null),
        );
        const item = { step, el, count };
        setTimes(item, step.times);
        return item;
    }

    function setTimes(item, times) {
        item.step.times = times;
        item.count.textContent = times > 1 ? `×${times}` : '';
    }

    function append(step, animated) {
        const previous = shown.at(-1)?.step;
        if (previous) {
            const gap = step.date - previous.until;
            const link = h('li', { class: 'journey-link', 'aria-hidden': 'true' }, gap >= LABEL_AFTER ? h('span', null, duration(gap)) : null);
            // Takes over from the tail where it stopped, so the walker doesn't jump.
            link.style.width = `${animated ? tail.offsetWidth : reach(gap)}px`;
            chain.insertBefore(link, tail);
            if (animated) {
                void link.offsetWidth; // Starts the transition from here.
                link.style.width = `${reach(gap)}px`;
            }
        }
        const item = node(step, animated);
        chain.insertBefore(item.el, tail);
        shown.push(item);
    }

    function moveTail() {
        const last = shown.at(-1)?.step;
        if (!last) return;
        // While steps are still coming, the walker stays close to the last one.
        // Someone who left isn't walking anywhere.
        tail.style.width = `${reach(queue.length || last.kind === 'leftApp' ? 0 : Date.now() - last.until)}px`;
    }

    function follow(smooth) {
        if (following) track.scrollTo({ left: track.scrollWidth, behavior: smooth ? 'smooth' : 'instant' });
    }

    function playNext() {
        clearTimeout(timer);
        const step = queue.shift();
        if (!step) return;
        const last = shown.at(-1);
        if (last && last.step.kind === step.kind && last.step.subject === step.subject) {
            last.step.until = step.until;
            setTimes(last, last.step.times + step.times);
            last.count.classList.remove('bump');
            void last.count.offsetWidth; // Restarts the animation.
            last.count.classList.add('bump');
        } else {
            append(step, true);
        }
        moveTail();
        follow(true);
        timer = setTimeout(playNext, STEP_EVERY);
    }

    function start(played) {
        clearTimeout(timer);
        const all = steps(events);
        queue = played ? all.splice(Math.max(1, all.length - played)) : [];
        shown = [];
        put(chain, tail, walker);
        for (const step of all) append(step, false);
        moveTail();
        timer = setTimeout(playNext, STEP_EVERY);
    }

    function tick() {
        const last = events.at(-1).date;
        const idle = Date.now() - last > IDLE_AFTER;
        el.classList.toggle('is-idle', idle || events.at(-1).kind === 'leftApp');
        const span = last - events[0].date;
        summary.textContent = [
            `${fmt.int(events.length)} ${events.length === 1 ? 'ação' : 'ações'}${span >= LABEL_AFTER ? ` em ${duration(span)}` : ''}`,
            ago(last),
        ].join(' · ');
        moveTail();
        follow(false);
    }

    showDevice(journey);
    start(PLAYED_STEPS);
    tick();

    return {
        el,
        id: journey.id,
        face,
        get last() {
            return events.at(-1).date;
        },
        update(next) {
            showDevice(next);
            const known = new Set(events.map((event) => event.id));
            const fresh = next.events.filter((event) => !known.has(event.id));
            if (fresh.length === 0) return;
            // From the new answer, because the clocks are compared again each time.
            const last = next.events.find((event) => event.id === events.at(-1).id);
            // A search arrives after what it led to, and a new visit starts from nothing:
            // both need the chain drawn again.
            const continues = last && fresh[0].date >= last.date;
            events = next.events;
            if (continues) {
                const wasPlaying = queue.length > 0;
                queue.push(...steps(fresh));
                if (!wasPlaying) playNext();
            } else {
                start(0);
            }
            tick();
        },
        tick,
        stop() {
            clearTimeout(timer);
        },
    };
}

// MARK: - The view

export function journeysView() {
    const list = h('ol', { class: 'journeys' });
    const status = h('p', { class: 'placeholder' }, 'Carregando…');
    const note = h('p', { class: 'note' },
        'Cada linha é a visita mais recente de uma pessoa. Os bichos são sorteados, e as buscas saem daqui depois de um dia.');
    const el = h('div', { class: 'journeys-view', hidden: true }, list, status, note);

    let lanes = [];
    let open = false;
    let loading = false;
    let pollTimer;
    let clock;

    /** The same face for the same person, unless a lane already has it. */
    function faceFor(id) {
        const taken = new Set(lanes.map((item) => item.face));
        const first = parseInt(id.slice(0, 6), 16) % FACES.length;
        for (let i = 0; i < FACES.length; i++) {
            const face = FACES[(first + i) % FACES.length];
            if (!taken.has(face)) return face;
        }
        return FACES[first];
    }

    function receive(data) {
        // How far this computer's clock is behind the server's.
        const offset = Date.parse(data.generatedAt) - Date.now();
        const journeys = data.journeys.map((journey) => ({
            id: journey.id,
            deviceModel: journey.deviceModel,
            appVersion: journey.appVersion,
            systemVersion: journey.systemVersion,
            // A newer server can send kinds this page doesn't know yet.
            events: journey.events
                .filter((event) => KINDS[event.kind])
                .map((event) => ({ ...event, date: Date.parse(event.dateTime) - offset })),
        })).filter((journey) => journey.events.length > 0);

        for (const journey of journeys) lanes.find((item) => item.id === journey.id)?.update(journey);

        // Whoever is around now comes first, with the longer stories ahead.
        const isIdle = (last) => Date.now() - last > IDLE_AFTER;
        const waiting = journeys
            .filter((journey) => !lanes.some((item) => item.id === journey.id))
            .map((journey) => ({ journey, last: journey.events.at(-1).date }))
            .sort((a, b) => isIdle(a.last) - isIdle(b.last)
                || (isIdle(a.last) ? b.last - a.last : b.journey.events.length - a.journey.events.length));

        for (const { journey, last } of waiting) {
            if (lanes.length < LANES) {
                const item = lane(journey, faceFor(journey.id));
                lanes.push(item);
                list.append(item.el);
                item.tick();
                continue;
            }
            // Lanes stay where they are, so nothing jumps: the newcomer takes the place of
            // whoever has been idle for longest.
            const oldest = lanes.reduce((a, b) => (a.last <= b.last ? a : b));
            if (!isIdle(oldest.last) || last <= oldest.last) break;
            oldest.stop();
            const item = lane(journey, faceFor(journey.id));
            lanes[lanes.indexOf(oldest)] = item;
            oldest.el.replaceWith(item.el);
            item.tick();
        }

        status.hidden = lanes.length > 0;
        status.textContent = 'Ninguém usou o app nas últimas 24 horas.';
    }

    async function poll() {
        clearTimeout(pollTimer);
        // Nobody is looking: `visibilitychange` starts it again.
        if (!open || loading || document.hidden) return;
        loading = true;
        try {
            const data = await api.get('v4/live-journeys');
            if (open) receive(data);
        } catch (error) {
            // What's on screen stays, and the next poll tries again.
            status.hidden = false;
            status.textContent = `Não deu para atualizar. ${error.message} Tentando de novo…`;
        } finally {
            loading = false;
            if (open) pollTimer = setTimeout(poll, POLL_EVERY);
        }
    }

    return {
        el,
        toggle(isOpen) {
            if (open === isOpen) return;
            open = isOpen;
            el.hidden = !open;
            clearTimeout(pollTimer);
            clearInterval(clock);
            document.removeEventListener('visibilitychange', poll);
            for (const item of lanes) item.stop();
            // Opening it again plays the chains from the current state.
            lanes = [];
            put(list);
            if (!open) return;
            status.hidden = false;
            status.textContent = 'Carregando…';
            clock = setInterval(() => lanes.forEach((item) => item.tick()), 1_000);
            document.addEventListener('visibilitychange', poll);
            poll();
        },
    };
}
