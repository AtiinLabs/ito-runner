import core from 'tjs:internal/core';
import internalPathHolder from 'tjs:internal/path';

import { open, makeDir, makeTempFile, remove, writeFile } from './fs.js';
import pathModule from './path.js';


// The "tjs" global of the Ito profile. It carries only what is safe to give plugin code: the
// filesystem API (every path is confined to a private directory by the native layer), the
// runtime version and the error class. No process, socket, environment, signal, stdio or
// engine control.
//

const tjs = Object.create(null);

const exports = [
    'Error',
    'chmod',
    'copyFile',
    'lstat',
    'makeTempDir',
    'readDir',
    'readFile',
    'realPath',
    'rename',
    'stat',
    'utime',
    'version'
];

for (const key of exports) {
    const descriptor = Object.getOwnPropertyDescriptor(core, key);

    if (descriptor) {
        Object.defineProperty(tjs, key, descriptor);
    }
}

tjs.args = Object.freeze([]);

for (const [ name, value ] of Object.entries({ open, makeDir, makeTempFile, remove, writeFile })) {
    Object.defineProperty(tjs, name, {
        enumerable: true,
        configurable: false,
        writable: false,
        value
    });
}

// Internal stuff needed by the runtime.
Object.assign(internalPathHolder, pathModule);

// tjs global.
Object.defineProperty(globalThis, 'tjs', {
    enumerable: true,
    configurable: false,
    writable: false,
    value: Object.freeze(tjs)
});
