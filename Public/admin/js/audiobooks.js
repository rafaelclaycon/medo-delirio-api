// Audiolivros: adds content-hub's audiobooks and uploads their MP3s or M4As, lists them, plays
// them through the same signed URL the app gets, and deletes them. Only shown where
// content-hub is on (see `available` in main.js).

import { api } from './api.js';
import { h, put } from './dom.js';
import * as fmt from './format.js';
import { empty, screen, section, source } from './page.js';

const LIST = 'v4/content-hub/admin/items';

/** 7713.9 → "2h08min" */
function duration(seconds) {
    const minutes = Math.round(seconds / 60);
    const hours = Math.floor(minutes / 60);
    if (hours === 0) return `${minutes}min`;
    return `${hours}h${String(minutes % 60).padStart(2, '0')}min`;
}

/** 7713.9 → "2:08:34", what the duration field shows and takes. */
function clock(seconds) {
    const total = Math.round(seconds);
    const pad = (n) => String(n).padStart(2, '0');
    return `${Math.floor(total / 3600)}:${pad(Math.floor(total / 60) % 60)}:${pad(total % 60)}`;
}

/** "2:08:34", "8:34" or "514" → seconds; null for anything else. */
function parseClock(text) {
    if (!/^\d+(:\d{1,2}){0,2}$/.test(text.trim())) return null;
    return text.trim().split(':').reduce((sum, part) => sum * 60 + Number(part), 0);
}

/** 61711725 → "61,7 MB" */
function megabytes(bytes) {
    return `${(bytes / 1_000_000).toLocaleString('pt-BR', { maximumFractionDigits: 1 })} MB`;
}

/**
 * One chapter per line, its start then its title: "0:00 Parte I". Blank lines are
 * skipped. Throws with the line that doesn't read.
 */
function parseChapters(text) {
    return text.split('\n').map((line) => line.trim()).filter(Boolean).map((line, i) => {
        const match = line.match(/^(\S+)\s+(.+)$/);
        const start = match ? parseClock(match[1]) : null;
        if (start == null) throw new Error(`O capítulo da linha ${i + 1} não começa com um horário (como 0:00 ou 1:02:03).`);
        return { title: match[2], startSeconds: start };
    });
}

/** The length the browser reads from the file, before anything goes up. */
function readDuration(file) {
    return new Promise((resolve) => {
        const audio = new Audio();
        const url = URL.createObjectURL(file);
        const done = (value) => {
            URL.revokeObjectURL(url);
            resolve(value);
        };
        audio.preload = 'metadata';
        audio.addEventListener('loadedmetadata', () => done(Number.isFinite(audio.duration) ? audio.duration : null));
        audio.addEventListener('error', () => done(null));
        audio.src = url;
    });
}

/** A labeled field: `field('Título', input, 'opcional')`. */
function field(label, input, hint) {
    return h('label', { class: 'field' },
        h('span', null, label, hint ? h('small', null, ` ${hint}`) : null),
        input,
    );
}

/** A progress bar and its text, hidden until an upload starts. */
function uploadProgress() {
    const bar = h('progress', { max: 1, value: 0 });
    const text = h('span', { class: 'note' });
    const el = h('div', { class: 'upload-progress', hidden: true }, bar, text);
    return {
        el,
        show(fraction, file) {
            el.hidden = false;
            bar.value = fraction;
            text.textContent = fraction < 1
                ? `Enviando ${megabytes(file.size * fraction)} de ${megabytes(file.size)}…`
                : 'Gravando no servidor…';
        },
        hide() {
            el.hidden = true;
        },
    };
}

export function audiobooksPage() {
    const sources = { items: source(() => api.get(LIST)) };

    // MARK: New audiobook

    const file = h('input', { type: 'file', accept: 'audio/mpeg,audio/mp4,audio/x-m4a,.mp3,.m4a', required: true });
    const title = h('input', { type: 'text', required: true, autocomplete: 'off' });
    const author = h('input', { type: 'text', required: true, autocomplete: 'off' });
    const narrator = h('input', { type: 'text', autocomplete: 'off' });
    const summary = h('textarea', { rows: 3 });
    const length = h('input', { type: 'text', required: true, placeholder: '2:08:34', inputmode: 'numeric', autocomplete: 'off' });
    const chapters = h('textarea', { rows: 4, placeholder: '0:00 Parte I\n42:10 Parte II\n1:25:03 Parte III' });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const progress = uploadProgress();
    const submit = h('button', { type: 'submit', class: 'button primary' }, 'Adicionar e enviar');

    file.addEventListener('change', async () => {
        const picked = file.files[0];
        if (!picked) return;
        // The file name is a good first guess for a title nobody typed yet.
        if (!title.value) title.value = picked.name.replace(/\.(mp3|m4a)$/i, '').replace(/[_-]+/g, ' ');
        const seconds = await readDuration(picked);
        if (seconds != null) length.value = clock(seconds);
    });

    const form = h('form', { class: 'audiobook-form' },
        field('Arquivo', file, 'MP3 ou M4A'),
        h('div', { class: 'field-row' },
            field('Título', title),
            field('Autor', author),
            field('Narração', narrator, 'opcional'),
        ),
        field('Sinopse', summary, 'opcional'),
        h('div', { class: 'field-row' },
            field('Duração', length, 'lida do arquivo'),
            field('Capítulos', chapters, 'opcional, um por linha: início e título'),
        ),
        error,
        progress.el,
        h('div', { class: 'actions' }, submit),
    );

    form.addEventListener('submit', async (event) => {
        event.preventDefault();
        error.textContent = '';
        const picked = file.files[0];
        const seconds = parseClock(length.value);
        if (!seconds) {
            error.textContent = 'A duração precisa ser como 2:08:34.';
            return;
        }
        let parsedChapters;
        try {
            parsedChapters = parseChapters(chapters.value);
        } catch (failure) {
            error.textContent = failure.message;
            return;
        }

        submit.disabled = true;
        let created = null;
        try {
            created = await api.post('v4/content-hub/items', {
                title: title.value.trim(),
                author: author.value.trim(),
                narrator: narrator.value.trim() || null,
                summary: summary.value.trim() || null,
                durationSeconds: seconds,
                chapters: parsedChapters,
            });
            await api.upload(`v4/content-hub/items/${created.id}/file`, picked, (fraction) => progress.show(fraction, picked));
            form.reset();
        } catch (failure) {
            error.textContent = created
                ? `O audiolivro foi criado, mas o arquivo não subiu: ${failure.message} Ele está na lista: envie o arquivo por lá.`
                : failure.message;
        } finally {
            progress.hide();
            submit.disabled = false;
            if (created) page.reload(sources.items);
        }
    });

    const newCard = h('section', { class: 'card' },
        h('header', { class: 'card-head' },
            h('h3', null, 'Novo audiolivro'),
            h('p', { class: 'note' }, 'Cria o audiolivro e envia o arquivo. Ele só aparece para assinantes depois que o arquivo sobe.'),
        ),
        form,
    );

    // MARK: List

    const list = section('Audiolivros', sources.items, (items, body) => {
        if (items.length === 0) return put(body, empty('Nenhum audiolivro ainda.'));
        put(body, h('ul', { class: 'audiobooks' }, items.map(row)));
    });

    function row(item) {
        const player = h('div', { class: 'player' });
        const progress = uploadProgress();
        const message = h('p', { class: 'form-error', role: 'alert' });
        const picker = h('input', { type: 'file', accept: 'audio/mpeg,audio/mp4,audio/x-m4a,.mp3,.m4a', hidden: true });

        picker.addEventListener('change', async () => {
            const picked = picker.files[0];
            if (!picked) return;
            message.textContent = '';
            try {
                await api.upload(`v4/content-hub/items/${item.id}/file`, picked, (fraction) => progress.show(fraction, picked));
                page.reload(sources.items);
            } catch (failure) {
                message.textContent = failure.message;
            } finally {
                progress.hide();
                picker.value = '';
            }
        });

        async function play() {
            message.textContent = '';
            try {
                const playback = await api.get(`v4/content-hub/items/${item.id}/playback`);
                // Played from this page's own address, which the page's CSP allows,
                // whatever SERVER_BASE_URL the server puts in the URL.
                const url = new URL(playback.url, window.location.origin);
                const audio = h('audio', { controls: true, preload: 'metadata', src: url.pathname + url.search });
                put(player,
                    audio,
                    item.chapters.length ? h('ol', { class: 'chapter-list' }, item.chapters.map((chapter) => h('li', null,
                        h('button', {
                            type: 'button', class: 'link',
                            onClick: () => {
                                audio.currentTime = chapter.startSeconds;
                                audio.play();
                            },
                        }, clock(chapter.startSeconds)),
                        ` ${chapter.title}`,
                    ))) : null,
                    h('p', { class: 'note' }, `Link assinado válido até ${fmt.time(new Date(playback.expiresAt))}.`),
                );
                audio.play().catch(() => {});
            } catch (failure) {
                message.textContent = failure.message;
            }
        }

        async function remove() {
            if (!window.confirm(`Apagar "${item.title}" e o arquivo dele? Quem tiver baixado não consegue mais tocar.`)) return;
            try {
                await api.delete(`v4/content-hub/items/${item.id}`);
                page.reload(sources.items);
            } catch (failure) {
                message.textContent = failure.message;
            }
        }

        const hasFile = item.fileSizeBytes != null;
        const details = [
            item.narrator ? `narração de ${item.narrator}` : null,
            duration(item.durationSeconds),
            hasFile ? megabytes(item.fileSizeBytes) : null,
            item.chapters.length ? `${item.chapters.length} ${item.chapters.length === 1 ? 'capítulo' : 'capítulos'}` : 'sem capítulos',
        ].filter(Boolean).join(' · ');

        return h('li', { class: 'audiobook' },
            h('div', { class: 'audiobook-head' },
                h('div', { class: 'audiobook-name' },
                    h('strong', null, item.title),
                    h('span', null, item.author),
                    h('small', null, details),
                ),
                h('span', { class: `status ${hasFile ? 'ok' : 'waiting'}` }, hasFile ? 'No ar' : 'Sem arquivo'),
            ),
            item.summary ? h('p', { class: 'note' }, item.summary) : null,
            h('div', { class: 'actions' },
                hasFile ? h('button', { type: 'button', class: 'button small', onClick: play }, 'Ouvir') : null,
                h('button', { type: 'button', class: `button small${hasFile ? '' : ' primary'}`, onClick: () => picker.click() },
                    hasFile ? 'Trocar arquivo' : 'Enviar arquivo'),
                h('button', { type: 'button', class: 'button small danger', onClick: remove }, 'Apagar'),
                picker,
            ),
            progress.el,
            message,
            player,
        );
    }

    const page = screen('Audiolivros', Object.values(sources), [list]);
    const el = h('main', { class: 'page' }, page.head, newCard, list.el);
    // Loaded once rather than with page.start(): the other screens' 10-minute refresh
    // would redraw the list and stop whatever is playing. "Atualizar" still reloads it.
    list.reload();
    return { el, destroy: page.stop };
}
