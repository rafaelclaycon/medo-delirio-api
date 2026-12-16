// Talks to the API. The login is a cookie the browser sends by itself and that scripts
// can't read, so there's no password or token anywhere in this code.

export class ApiError extends Error {
    constructor(status, message) {
        super(message);
        this.status = status;
    }
}

/** The session ended (or never started). `main.js` listens for it and shows the login. */
export const SIGNED_OUT = 'admin:signed-out';

async function request(method, path, body) {
    try {
        return await fetch(`/api/${path}`, {
            method,
            headers: body ? { 'Content-Type': 'application/json' } : {},
            body: body ? JSON.stringify(body) : undefined,
            credentials: 'same-origin',
            cache: 'no-store',
        });
    } catch {
        throw new ApiError(0, 'Não foi possível falar com o servidor.');
    }
}

function loginMessage(response) {
    switch (response.status) {
    case 401:
        return 'Senha incorreta.';
    case 429: {
        const seconds = Number(response.headers.get('Retry-After')) || 900;
        const minutes = Math.max(1, Math.ceil(seconds / 60));
        return `Muitas senhas erradas. Tente de novo em ${minutes} ${minutes === 1 ? 'minuto' : 'minutos'}.`;
    }
    case 503:
        return 'O login pela web está desligado neste servidor (ADMIN_WEB_PASSWORD não está definida).';
    default:
        return `O servidor respondeu ${response.status}.`;
    }
}

export const api = {
    async hasSession() {
        const response = await request('GET', 'v4/admin/session');
        if (response.status === 204) return true;
        if (response.status === 401) return false;
        throw new ApiError(response.status, `O servidor respondeu ${response.status}.`);
    },

    async logIn(password) {
        const response = await request('POST', 'v4/admin/session', { password });
        if (response.status !== 204) throw new ApiError(response.status, loginMessage(response));
    },

    async logOut() {
        await request('DELETE', 'v4/admin/session');
    },

    /** GETs JSON from an admin route, e.g. `api.get('v4/unique-users')`. */
    async get(path) {
        const response = await request('GET', path);
        // Admin routes answer a missing or expired login with 403.
        if (response.status === 401 || response.status === 403) {
            window.dispatchEvent(new CustomEvent(SIGNED_OUT));
            throw new ApiError(response.status, 'Sua sessão terminou.');
        }
        if (!response.ok) throw new ApiError(response.status, `O servidor respondeu ${response.status}.`);
        return response.json();
    },

    /** JSON from this site outside the API, like `/transcripts/v1/manifest.json`. */
    async getFile(path) {
        let response;
        try {
            response = await fetch(path, { credentials: 'omit', headers: { Accept: 'application/json' } });
        } catch {
            throw new ApiError(0, 'Sem conexão com o servidor.');
        }
        if (!response.ok) throw new ApiError(response.status, `O servidor respondeu ${response.status}.`);
        return response.json();
    },
};
