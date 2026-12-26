// What every screen of the admin is made of: cards that load by themselves, tiles of
// big numbers, and a header with "Atualizar" that also refreshes on its own.

import { add, h, put } from './dom.js';
import * as fmt from './format.js';

/** MedoHelper refreshes its screens every 10 minutes too. A hidden tab waits until it's back. */
export const REFRESH_EVERY = 10 * 60 * 1000;

/** One request shared by every card that shows part of its answer. */
export function source(fetcher) {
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
 * @param options.aside something at the right of the heading, like a picker.
 */
export function section(title, from, render, { plain = false, note, aside } = {}) {
    const heading = h('h3', null, title);
    const body = h('div', { class: 'section-body' });
    const el = h('section', { class: plain ? 'plain' : 'card' },
        plain ? null : h('header', { class: `card-head${aside ? ' with-aside' : ''}` },
            heading,
            aside ? h('div', { class: 'card-aside' }, aside) : null,
            note ? h('p', { class: 'note' }, note) : null,
        ),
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

export function tile(label, value, caption) {
    return h('div', { class: 'tile' },
        h('p', { class: 'tile-label' }, label),
        h('p', { class: 'tile-value' }, value),
        caption ? h('p', { class: 'tile-caption' }, caption) : null,
    );
}

/** A grid of small number tiles, for the rows of counts inside a card. */
export function miniTiles(items) {
    return h('div', { class: 'mini-tiles' }, items.filter(Boolean).map(([label, value, caption]) => h('div', { class: 'mini-tile' },
        h('p', { class: 'tile-label' }, label),
        h('p', { class: 'mini-value' }, value),
        caption ? h('p', { class: 'tile-caption' }, caption) : null,
    )));
}

export function empty(text) {
    return h('p', { class: 'placeholder' }, text);
}

/** "Como ler estes números", closed until asked for. */
export function caveats(lines) {
    return h('details', { class: 'caveats' },
        h('summary', null, 'Como ler estes números'),
        h('ul', null, lines.map((line) => h('li', null, line))),
    );
}

/** Rows of a name and a number, with an optional share: the small lists of a card. */
export function countList(rows) {
    return h('dl', { class: 'count-list' }, rows.map(([name, value, detail]) => h('div', null,
        h('dt', null, name),
        h('dd', null, h('strong', null, value), detail ? ` ${detail}` : null),
    )));
}

/** A segmented control: `options` are `[{ id, label }]`. */
export function segmented(legend, name, options, selected, onChange) {
    return h('fieldset', { class: 'segmented' },
        h('legend', { class: 'visually-hidden' }, legend),
        options.map((option) => h('label', null,
            h('input', {
                type: 'radio', name, value: option.id, checked: option.id === selected,
                onChange: () => onChange(option.id),
            }),
            h('span', null, option.label),
        )),
    );
}

/**
 * Ties a screen's cards to their requests: a retry asks the server again for every card
 * that shows the same answer, "Atualizar" reloads everything, and so does a timer.
 */
export function screen(title, sources, sections, ...headExtras) {
    for (const item of sections) item.retry = () => reload(item.from);

    function reload(from) {
        from.reset();
        for (const item of sections) {
            if (item.from === from) item.reload();
        }
    }

    const updated = h('span', { class: 'note' });
    /** Only screens that call `start()` refresh on their own. */
    let started = false;
    let timer;
    let loadedAt = 0;

    function reloadAll() {
        clearTimeout(timer);
        if (started) timer = setTimeout(refreshIfDue, REFRESH_EVERY);
        loadedAt = Date.now();
        for (const from of sources) from.reset();
        for (const item of sections) item.reload();
        updated.textContent = `Atualizado às ${fmt.time(new Date())}`;
    }

    /** Runs when the time is up and when the tab shows or hides. */
    function refreshIfDue() {
        // Nobody is looking: `visibilitychange` checks again.
        if (document.hidden) return;
        const wait = loadedAt + REFRESH_EVERY - Date.now();
        clearTimeout(timer);
        if (wait > 0) timer = setTimeout(refreshIfDue, wait);
        else reloadAll();
    }

    const head = h('header', { class: 'page-head' },
        h('h1', null, title),
        updated,
        headExtras,
        h('button', { type: 'button', class: 'button', onClick: reloadAll }, 'Atualizar'),
    );

    return {
        head,
        reload,
        start() {
            started = true;
            reloadAll();
            document.addEventListener('visibilitychange', refreshIfDue);
        },
        stop() {
            started = false;
            clearTimeout(timer);
            document.removeEventListener('visibilitychange', refreshIfDue);
        },
    };
}

/** A modal sheet with a title, closed by its button, Escape or a click outside it. */
export function sheet(parent, title, subtitle, ...content) {
    const dialog = h('dialog', { class: 'sheet', 'aria-label': title },
        h('header', { class: 'card-head' },
            h('h2', null, title),
            subtitle ? h('p', { class: 'note' }, subtitle) : null,
            h('button', { type: 'button', class: 'button small close', onClick: () => dialog.close() }, 'Fechar'),
        ),
        content,
    );
    dialog.addEventListener('close', () => dialog.remove());
    // A click on the backdrop lands on the dialog itself, not on what's inside it.
    dialog.addEventListener('click', (event) => {
        if (event.target === dialog) dialog.close();
    });
    add(parent, dialog);
    dialog.showModal();
    return dialog;
}
