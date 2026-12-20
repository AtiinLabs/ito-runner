import core from 'tjs:internal/core';

// The runtime has no network stack of its own. This class keeps the surface that fetch and
// XMLHttpRequest were written against (callbacks, headers, abort, streaming request bodies) and
// implements it over a single host function: `core.hostFetch` hands a complete request to the host,
// which applies its own admission, cookie, pacing and redirect policy and answers once with the
// complete response. Redirects are therefore followed (or refused) by the host, never here.
// Cookies are the host's business too: `setEnableCookies` and `setAllowInsecure` are accepted for
// compatibility and have no effect.

const kRedirect = { follow: 0, manual: 1, error: 2 };

const kFailure = [ null, 'NETWORK_ERROR', 'TIMED_OUT', 'ABORTED', 'REFUSED', 'TOO_LARGE' ];

const encoder = new TextEncoder();

function toBytes(data) {
    if (data === null || data === undefined) {
        return null;
    }

    if (typeof data === 'string') {
        return encoder.encode(data);
    }

    if (data instanceof Uint8Array) {
        return data;
    }

    if (ArrayBuffer.isView(data)) {
        return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    }

    return new Uint8Array(data);
}

class HttpClient {
    #redirectMode = 'follow';
    #headers = [];
    #id = 0;
    #done = false;
    #streaming = false;
    #chunks = [];
    #method = '';
    #url = '';

    get onstatus() {
        return this._onstatus ?? null;
    }

    set onstatus(v) {
        this._onstatus = v;
    }

    get onurl() {
        return this._onurl ?? null;
    }

    set onurl(v) {
        this._onurl = v;
    }

    get onheader() {
        return this._onheader ?? null;
    }

    set onheader(v) {
        this._onheader = v;
    }

    get onheadersend() {
        return this._onheadersend ?? null;
    }

    set onheadersend(v) {
        this._onheadersend = v;
    }

    get ondata() {
        return this._ondata ?? null;
    }

    set ondata(v) {
        this._ondata = v;
    }

    get oncomplete() {
        return this._oncomplete ?? null;
    }

    set oncomplete(v) {
        this._oncomplete = v;
    }

    get ondrain() {
        return this._ondrain ?? null;
    }

    set ondrain(v) {
        this._ondrain = v;
    }

    get timeout() {
        return this._timeout ?? 0;
    }

    set timeout(v) {
        this._timeout = v;
    }

    get streaming() {
        return this.#streaming;
    }

    set streaming(v) {
        this.#streaming = !!v;
    }

    get redirectMode() {
        return this.#redirectMode;
    }

    set redirectMode(v) {
        if (v === 'follow' || v === 'error' || v === 'manual') {
            this.#redirectMode = v;
        }
    }

    setRequestHeader(name, value) {
        this.#headers.push([ String(name), String(value) ]);
    }

    setEnableCookies(_enable) {}

    setAllowInsecure(_allow) {}

    // A streaming request body is collected chunk by chunk (the host takes whole bodies only) and
    // sent when the producer signals the end with null.
    sendData(data) {
        if (this.#done) {
            return;
        }

        if (data === null) {
            const total = this.#chunks.reduce((n, c) => n + c.byteLength, 0);
            const body = new Uint8Array(total);
            let offset = 0;

            for (const chunk of this.#chunks) {
                body.set(chunk, offset);
                offset += chunk.byteLength;
            }

            this.#chunks = [];
            this.#dispatch(body);

            return;
        }

        this.#chunks.push(toBytes(data));
        queueMicrotask(() => this._ondrain?.());
    }

    abort() {
        if (this.#done) {
            return;
        }

        this.#done = true;

        if (this.#id) {
            core.hostFetchAbort(this.#id);
        }

        queueMicrotask(() => this._oncomplete?.('ABORTED'));
    }

    open(method, url, body) {
        this.#method = method;
        this.#url = url;

        if (this.#streaming) {
            queueMicrotask(() => this._ondrain?.());

            return;
        }

        this.#dispatch(toBytes(body));
    }

    #fail(error, reason) {
        if (this.#done) {
            return;
        }

        this.#done = true;
        queueMicrotask(() => this._oncomplete?.(error, reason));
    }

    #dispatch(body) {
        const mode = this.#redirectMode;

        try {
            this.#id = core.hostFetch(
                this.#method,
                this.#url,
                this.#headers,
                body,
                kRedirect[mode],
                this._timeout > 0 ? this._timeout : 0,
                0,
                (failure, status, finalUrl, headers, buffer) => this.#settle(mode, failure, status, finalUrl, headers, buffer));
        } catch (_e) {
            this.#fail('NETWORK_ERROR', 'request refused');
        }
    }

    #settle(mode, failure, status, finalUrl, headers, buffer) {
        if (this.#done) {
            return;
        }

        if (failure !== 0) {
            this.#fail(kFailure[failure] ?? 'NETWORK_ERROR');

            return;
        }

        if (mode === 'error' && status >= 300 && status < 400) {
            this.#fail('REDIRECT_ERROR');

            return;
        }

        this.#done = true;

        this._onstatus?.(status);
        this._onurl?.(finalUrl);

        for (const [ name, value ] of headers) {
            this._onheader?.(name, value);
        }

        this._onheadersend?.();

        if (buffer.byteLength > 0) {
            this._ondata?.(buffer);
        }

        this._oncomplete?.();
    }
}

export { HttpClient };
