// The web admin's entry point: shows the login or the admin, and switches between them.

import { api, SIGNED_OUT } from './api.js';
import { audiobooksPage } from './audiobooks.js';
import { h, put } from './dom.js';
import { featuresPage } from './features.js';
import { foldersPage } from './folders.js';
import { overviewPage } from './overview.js';

// The server already refuses to be framed (AdminPageHeadersMiddleware). This covers a
// server in front of it that drops the header.
if (window.top !== window.self) {
    throw new Error('The admin does not run inside a frame.');
}

/**
 * Every screen of the admin. A new one only needs an entry here. One with `available`
 * shows up only where that answers true, like a feature that's off on some servers.
 */
const SCREENS = [
    { id: 'overview', section: 'Estatísticas', title: 'Visão Geral', page: overviewPage },
    { id: 'features', section: 'Estatísticas', title: 'Por Funcionalidade', page: featuresPage },
    { id: 'folders', section: 'Estatísticas', title: 'Pesquisa de Pastas', page: foldersPage },
    {
        id: 'audiobooks', section: 'Conteúdo', title: 'Audiolivros', page: audiobooksPage,
        // content-hub's routes only exist where CONTENT_HUB_ENABLED is true.
        available: () => api.exists('v4/content-hub/admin/items'),
    },
];

/** The screens this server has, found out once per login. */
let screens = SCREENS;

async function availableScreens() {
    const shown = await Promise.all(SCREENS.map((item) => (item.available ? item.available().catch(() => false) : true)));
    return SCREENS.filter((_, i) => shown[i]);
}

/** The screen the address names, or the first one. */
function screenInAddress() {
    const id = window.location.hash.slice(1);
    return screens.find((item) => item.id === id) ?? screens[0];
}

const root = document.getElementById('app');
/** The page on screen: `{ el, destroy() }`. */
let currentPage = null;

function leavePage() {
    currentPage?.destroy();
    currentPage = null;
    shell = null;
}

function showLogin(message) {
    leavePage();

    const password = h('input', {
        id: 'password', name: 'password', type: 'password', required: true,
        autocomplete: 'current-password', autofocus: true,
    });
    const error = h('p', { class: 'form-error', role: 'alert' }, message);
    const button = h('button', { type: 'submit', class: 'button primary' }, 'Entrar');

    const form = h('form', { class: 'login-card' },
        h('img', { src: '/images/favicon.png', alt: '', width: 56, height: 56, class: 'login-logo' }),
        h('h1', null, 'Medo e Delírio · Admin'),
        // Password managers file the login under a name; there's only this one.
        h('input', { type: 'text', name: 'username', value: 'admin', autocomplete: 'username', readonly: true, hidden: true }),
        h('label', { for: 'password' }, 'Senha'),
        password,
        error,
        button,
    );

    form.addEventListener('submit', async (event) => {
        event.preventDefault();
        button.disabled = true;
        error.textContent = '';
        try {
            await api.logIn(password.value);
            await showAdmin();
        } catch (failure) {
            error.textContent = failure.message;
            button.disabled = false;
            password.select();
        }
    });

    put(root, h('main', { class: 'login' }, form));
    password.focus();
}

/** The bar across the top and the page under it. */
let shell = null;

async function showAdmin() {
    screens = await availableScreens();
    leavePage();

    const links = screens.map((item) => h('a', { href: `#${item.id}`, class: 'nav-link' }, item.title));
    const nav = h('nav', { class: 'nav', 'aria-label': 'Telas' }, links);
    const signOut = h('button', {
        type: 'button', class: 'button',
        onClick: async () => {
            await api.logOut().catch(() => {});
            showLogin();
        },
    }, 'Sair');
    const slot = h('div', { class: 'screen' });

    put(root,
        h('header', { class: 'topbar' },
            // The name is hidden on a phone, so the link carries it.
            h('a', { class: 'brand', href: `#${screens[0].id}`, 'aria-label': 'Medo e Delírio · Admin' },
                h('img', { src: '/images/favicon.png', alt: '', width: 28, height: 28 }),
                h('span', null, 'Medo e Delírio · Admin'),
            ),
            nav,
            signOut,
        ),
        slot,
    );
    shell = { links, slot };
    showScreen();
}

function showScreen() {
    if (!shell) return;
    const screen = screenInAddress();
    currentPage?.destroy();
    screens.forEach((item, i) => {
        if (item === screen) shell.links[i].setAttribute('aria-current', 'page');
        else shell.links[i].removeAttribute('aria-current');
    });
    // On a phone the links scroll sideways: keep the current one in sight.
    shell.links[screens.indexOf(screen)].scrollIntoView({ block: 'nearest', inline: 'nearest' });
    document.title = `${screen.title} · Medo e Delírio · Admin`;
    currentPage = screen.page();
    put(shell.slot, currentPage.el);
    window.scrollTo(0, 0);
}

window.addEventListener('hashchange', showScreen);

// Any admin route answering "not logged in" lands here, whichever page asked.
window.addEventListener(SIGNED_OUT, () => {
    if (currentPage) showLogin('Sua sessão terminou. Entre de novo.');
});

try {
    (await api.hasSession()) ? await showAdmin() : showLogin();
} catch (failure) {
    showLogin(failure.message);
}
