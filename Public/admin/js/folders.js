// Pesquisa de Pastas: the same browsing as MedoHelper's FolderResearchView. Everyone who
// opted in to the folder research, their folders, what's in them, and how they changed.

import { api } from './api.js';
import { add, h, put } from './dom.js';
import * as fmt from './format.js';
import { empty, screen, section, source, tile } from './page.js';

/** The app's named folder colors. `FolderColorPalette` in MedoHelper. */
const FOLDER_COLORS = {
    pastelPurple: 'rgb(204 179 242)',
    pastelBrightGreen: 'rgb(173 237 173)',
    pastelGreen: 'rgb(184 224 191)',
    pastelBlue: 'rgb(179 217 250)',
    pastelBrightBlue: 'rgb(140 204 250)',
    pastelPink: 'rgb(250 191 217)',
    pastelYellow: 'rgb(252 237 166)',
    pastelOrange: 'rgb(252 204 153)',
    pastelRed: 'rgb(242 166 166)',
    pastelTeal: 'rgb(166 230 224)',
    pastelGray: 'rgb(217 217 222)',
    pastelBrown: 'rgb(204 173 148)',
};

/** A known color, or a steady made-up one for a name the table doesn't have. */
function folderColor(name) {
    if (FOLDER_COLORS[name]) return FOLDER_COLORS[name];
    let hash = 0;
    for (const char of name) hash = (hash * 31 + char.codePointAt(0)) | 0;
    return `hsl(${Math.abs(hash) % 360} 45% 80%)`;
}

const relativeFormat = new Intl.RelativeTimeFormat('pt-BR', { numeric: 'auto' });

/** "há 3 meses" */
function relative(date) {
    const seconds = (date.getTime() - Date.now()) / 1000;
    const units = [['year', 31_536_000], ['month', 2_592_000], ['week', 604_800], ['day', 86_400], ['hour', 3600], ['minute', 60]];
    for (const [unit, size] of units) {
        if (Math.abs(seconds) >= size) return relativeFormat.format(Math.round(seconds / size), unit);
    }
    return relativeFormat.format(Math.round(seconds), 'second');
}

/** "nov/2024" */
function monthYear(date) {
    const month = date.toLocaleDateString('pt-BR', { month: 'short' }).replace('.', '');
    return `${month}/${date.getFullYear()}`;
}

const SORTS = [
    { id: 'folders', label: 'Nº de pastas', compare: (a, b) => b.folderCount - a.folderCount },
    { id: 'activity', label: 'Última atividade', compare: (a, b) => (b.lastActivity ?? '').localeCompare(a.lastActivity ?? '') },
];
const ALL_DEVICES = '';

export function foldersPage() {
    let query = '';
    let sort = SORTS[0];
    let device = ALL_DEVICES;
    let latest = null;

    const sources = { research: source(() => api.get('v4/folder-research-analytics')) };

    const summary = section('Resumo', sources.research, (data, body) => {
        add(body,
            h('div', { class: 'tiles' },
                tile('Usuários', fmt.int(data.totalUsers), 'optaram pela pesquisa'),
                tile('Pastas', fmt.int(data.totalFolders)),
                tile('Conteúdos', fmt.int(data.totalContentItems), 'nas pastas'),
            ),
            chips('Nomes de pasta mais comuns', data.topFolderNames),
            chips('Emojis mais usados', data.topEmojis),
            chips('Cores mais usadas', data.topBackgroundColors, true),
        );
    }, { plain: true });

    const search = h('input', {
        type: 'search', placeholder: 'Buscar por nome de pasta ou conteúdo', 'aria-label': 'Buscar por nome de pasta ou conteúdo',
        onInput: (event) => {
            query = event.target.value.trim().toLocaleLowerCase('pt-BR');
            drawList();
        },
    });
    const sortPicker = h('select', {
        'aria-label': 'Ordenar',
        onChange: (event) => {
            sort = SORTS.find((item) => item.id === event.target.value);
            drawList();
        },
    }, SORTS.map((item) => h('option', { value: item.id }, `Ordenar: ${item.label}`)));
    const devicePicker = h('select', {
        'aria-label': 'Aparelho',
        onChange: (event) => {
            device = event.target.value;
            drawList();
        },
    }, h('option', { value: ALL_DEVICES }, 'Todos os aparelhos'));

    const listBody = h('div');
    const list = section('Pessoas', sources.research, (data, body) => {
        latest = data;
        const models = [...new Set(data.users.flatMap((user) => user.devices.map((d) => d.modelName)))].sort();
        put(devicePicker,
            h('option', { value: ALL_DEVICES }, 'Todos os aparelhos'),
            models.map((model) => h('option', { value: model }, model)),
        );
        if (models.includes(device)) devicePicker.value = device;
        else device = ALL_DEVICES;

        if (data.users.length === 0) return add(body, empty('Ninguém optou pela pesquisa de pastas ainda.'));
        add(body, h('div', { class: 'toolbar' }, search, sortPicker, devicePicker), listBody);
        drawList();
    });

    function drawList() {
        if (!latest) return;
        let users = latest.users;
        if (device !== ALL_DEVICES) users = users.filter((user) => user.devices.some((d) => d.modelName === device));
        if (query) {
            const has = (text) => text.toLocaleLowerCase('pt-BR').includes(query);
            users = users.filter((user) => user.folders.some((folder) => has(folder.name) || folder.contents.some((c) => has(c.title))));
        }
        users = [...users].sort(sort.compare);
        put(listBody,
            h('p', { class: 'note' }, `${fmt.int(users.length)} de ${fmt.int(latest.users.length)} pessoas.`),
            users.length ? h('div', { class: 'people' }, users.map(personRow)) : empty('Ninguém com pastas assim.'),
        );
    }

    const page = screen('Pesquisa de Pastas', Object.values(sources), [summary, list]);
    const el = h('main', { class: 'page' }, page.head, summary.el, list.el);
    page.start();
    return { el, destroy: page.stop };
}

function chips(title, items, swatches = false) {
    if (items.length === 0) return null;
    return h('div', { class: 'chips-row' },
        h('h4', null, title),
        h('ul', { class: 'chips' }, items.map((item) => h('li', null,
            swatches ? h('i', { class: 'swatch', vars: { '--swatch': folderColor(item.name) }, 'aria-hidden': 'true' }) : null,
            item.name,
            h('strong', null, fmt.int(item.count)),
        ))),
    );
}

/** One person, closed until clicked: their folders, then the one picked. */
function personRow(user) {
    const folders = h('div', { class: 'folder-grid' });
    const detail = h('div');
    let open = null;

    const copy = h('button', {
        type: 'button', class: 'button small', title: 'Copiar o ID completo',
        onClick: async (event) => {
            // The button sits in the summary, which would otherwise open or close the row.
            event.preventDefault();
            try {
                await navigator.clipboard.writeText(user.installId);
                copy.textContent = 'Copiado';
            } catch {
                copy.textContent = 'Não deu';
            }
            setTimeout(() => { copy.textContent = 'Copiar ID'; }, 1500);
        },
    }, 'Copiar ID');

    for (const folder of user.folders) {
        const button = h('button', {
            type: 'button', class: 'folder-tile', 'aria-pressed': 'false', vars: { '--swatch': folderColor(folder.backgroundColor) },
            onClick: () => {
                const same = open === button;
                open?.setAttribute('aria-pressed', 'false');
                open = same ? null : button;
                button.setAttribute('aria-pressed', same ? 'false' : 'true');
                put(detail, same ? null : folderDetail(folder));
            },
        },
        h('span', { class: 'folder-top' }, h('span', { class: 'folder-symbol' }, folder.symbol), h('span', { class: 'note' }, fmt.int(folder.contentCount))),
        h('span', { class: 'folder-name' }, folder.name),
        h('span', { class: 'note' }, `editada ${relative(new Date(folder.lastUpdated))}`),
        );
        add(folders, button);
    }

    return h('details', { class: 'person' },
        h('summary', null,
            h('span', { class: 'person-id' },
                h('code', { title: user.installId }, `${user.installId.slice(0, 8)}…`),
                copy,
            ),
            user.devices.length ? h('span', { class: 'note' }, user.devices.map((d) => d.modelName).join(' → ')) : null,
            h('span', { class: 'person-counts' },
                `${fmt.int(user.folderCount)} pastas · ${fmt.int(user.contentCount)} conteúdos`,
                user.lastActivity ? h('small', null, relative(new Date(user.lastActivity))) : null,
            ),
        ),
        h('div', { class: 'person-body' }, folders, detail),
    );
}

function folderDetail(folder) {
    const history = folder.history.map((iso) => new Date(iso));
    const first = history[0];
    const last = history[history.length - 1];
    const span = last && first ? last - first : 0;

    return h('div', { class: 'folder-detail' },
        h('h4', null, `${folder.symbol} ${folder.name}`),
        h('p', { class: 'note' },
            `criada ${monthYear(new Date(folder.createdAt))} · editada ${fmt.int(folder.changeCount)}x · último toque ${monthYear(new Date(folder.lastUpdated))}`),
        span > 0 ? h('div', { class: 'timeline', role: 'img', 'aria-label': `${history.length} versões guardadas entre ${monthYear(first)} e ${monthYear(last)}` },
            history.map((date) => h('i', { vars: { '--at': `${((date - first) / span) * 100}%` }, title: date.toLocaleString('pt-BR') })),
        ) : null,
        folder.contents.length === 0 ? empty('Nenhum conteúdo nesta pasta.') : h('ul', { class: 'contents' },
            folder.contents.map((content) => h('li', null,
                h('span', { class: 'content-kind' }, content.contentType === 'sound' ? 'Som' : 'Música'),
                content.title,
                content.authorName ? h('small', null, ` · ${content.authorName}`) : null,
            )),
        ),
    );
}
