// The web admin's entry point: shows the login or the admin, and switches between them.

import { api, SIGNED_OUT } from './api.js';
import { h, put } from './dom.js';
import { overviewPage } from './overview.js';

// The server already refuses to be framed (AdminPageHeadersMiddleware). This covers a
// server in front of it that drops the header.
if (window.top !== window.self) {
    throw new Error('The admin does not run inside a frame.');
}

/** Every screen of the admin. A new one only needs an entry here. */
const SCREENS = [
    { id: 'overview', section: 'Estatísticas', title: 'Visão Geral', page: overviewPage },
];

const root = document.getElementById('app');
/** The page on screen: `{ el, destroy() }`. */
let currentPage = null;

function leavePage() {
    currentPage?.destroy();
    currentPage = null;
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
            showAdmin();
        } catch (failure) {
            error.textContent = failure.message;
            button.disabled = false;
            password.select();
        }
    });

    put(root, h('main', { class: 'login' }, form));
    password.focus();
}

function showAdmin() {
    leavePage();
    const screen = SCREENS[0];

    const nav = h('nav', { class: 'nav', 'aria-label': 'Telas' },
        SCREENS.map((item) => h('a', {
            href: `#${item.id}`,
            class: 'nav-link',
            'aria-current': item === screen ? 'page' : null,
        }, item.title)),
    );
    const signOut = h('button', {
        type: 'button', class: 'button',
        onClick: async () => {
            await api.logOut().catch(() => {});
            showLogin();
        },
    }, 'Sair');

    currentPage = screen.page();
    put(root,
        h('header', { class: 'topbar' },
            // The name is hidden on a phone, so the link carries it.
            h('a', { class: 'brand', href: '#overview', 'aria-label': 'Medo e Delírio · Admin' },
                h('img', { src: '/images/favicon.png', alt: '', width: 28, height: 28 }),
                h('span', null, 'Medo e Delírio · Admin'),
            ),
            nav,
            signOut,
        ),
        currentPage.el,
    );
}

// Any admin route answering "not logged in" lands here, whichever page asked.
window.addEventListener(SIGNED_OUT, () => {
    if (currentPage) showLogin('Sua sessão terminou. Entre de novo.');
});

try {
    (await api.hasSession()) ? showAdmin() : showLogin();
} catch (failure) {
    showLogin(failure.message);
}
