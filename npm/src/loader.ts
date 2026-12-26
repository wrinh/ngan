// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import type { NganInitOptions, NganWasmExports, WasmSource } from './types.js';

type CompileWithBuiltins = (
  bytes: BufferSource,
  options?: { builtins?: string[] },
) => Promise<WebAssembly.Module>;

// Each Wasm instance owns its ring, staging memory and analysis cache. Keep
// the compiled module reusable even when a caller wraps the exported methods.
const instanceFactories = new WeakMap<
  NganWasmExports['ring_reset'],
  () => NganWasmExports
>();

/** @internal */
export function createSessionExports(exports: NganWasmExports): NganWasmExports | undefined {
  return instanceFactories.get(exports.ring_reset)?.();
}

function isBufferSource(v: unknown): v is BufferSource {
  return v instanceof ArrayBuffer || ArrayBuffer.isView(v);
}

function isResponse(v: unknown): v is Response {
  return typeof Response !== 'undefined' && v instanceof Response;
}

function isNodeRuntime(): boolean {
  const g = globalThis as unknown as {
    process?: { versions?: { node?: string } };
  };
  return typeof g.process?.versions?.node === 'string';
}

async function readNodeFileBytes(pathOrUrl: string | URL): Promise<ArrayBuffer> {
  const spec = 'node:' + 'fs/promises';
  const fs = (await import(/* @vite-ignore */ spec)) as {
    readFile(p: string | URL): Promise<Uint8Array>;
  };
  const data = await fs.readFile(pathOrUrl);
  const copy = new Uint8Array(data.byteLength);
  copy.set(data);
  return copy.buffer;
}

export async function resolveWasmBytes(source?: WasmSource): Promise<BufferSource> {
  if (source === undefined) {
    const defaultUrl = new URL('./ngan.wasm', import.meta.url);
    if (defaultUrl.protocol === 'file:') {
      return readNodeFileBytes(defaultUrl);
    }
    const resp = await fetch(defaultUrl);
    if (!resp.ok) {
      throw new Error(
        `Failed to fetch ngan.wasm from ${defaultUrl.href}: ${resp.status} ${resp.statusText}`,
      );
    }
    return resp.arrayBuffer();
  }

  if (isBufferSource(source)) {
    return source;
  }

  if (isResponse(source)) {
    if (!source.ok) {
      throw new Error(
        `Failed to load ngan.wasm Response: ${source.status} ${source.statusText}`,
      );
    }
    return source.arrayBuffer();
  }

  if (source instanceof URL) {
    if (source.protocol === 'file:') {
      return readNodeFileBytes(source);
    }
    const resp = await fetch(source);
    if (!resp.ok) {
      throw new Error(
        `Failed to fetch ngan.wasm from ${source.href}: ${resp.status} ${resp.statusText}`,
      );
    }
    return resp.arrayBuffer();
  }

  if (typeof source === 'string') {
    if (source.startsWith('file://')) {
      return readNodeFileBytes(new URL(source));
    }
    const isHttpOrBrowserUrl =
      source.startsWith('http://') ||
      source.startsWith('https://') ||
      source.startsWith('blob:') ||
      source.startsWith('data:');
    if (!isHttpOrBrowserUrl && typeof fetch === 'undefined') {
      return readNodeFileBytes(source);
    }
    if (isNodeRuntime() && !isHttpOrBrowserUrl) {
      try {
        return await readNodeFileBytes(source);
      } catch {
        // Fall through to URL/fetch if not a direct filesystem path
      }
    }
    const resp = await fetch(source);
    if (!resp.ok) {
      throw new Error(
        `Failed to fetch ngan.wasm from ${source}: ${resp.status} ${resp.statusText}`,
      );
    }
    return resp.arrayBuffer();
  }

  throw new TypeError('Unsupported wasmSource provided to loadNganWasm');
}

/**
 * Resolve and compile the `ngan` WebAssembly GC module once so it can be
 * instantiated locally or cloned across a Worker Pool without recompiling.
 */
export async function compileNganWasmModule(
  source?: WasmSource,
): Promise<WebAssembly.Module> {
  if (source instanceof WebAssembly.Module) {
    return source;
  }
  const bytes = await resolveWasmBytes(source);
  const compileFn = WebAssembly.compile as unknown as CompileWithBuiltins;
  try {
    return await compileFn(bytes, { builtins: ['js-string'] });
  } catch (err) {
    throw new Error(
      'Failed to compile ngan WebAssembly GC module (requires WasmGC + js-string builtins: Chrome 130+, Firefox 134+, Safari 18.4+, or Node 22+): ' +
        String(err),
    );
  }
}

/**
 * Compile and instantiate the `ngan` WebAssembly GC module using the
 * `wasm:js-string` builtins and MoonBit string literal global imports.
 */
export async function loadNganWasm(
  options: NganInitOptions = {},
): Promise<NganWasmExports> {
  const mod = await compileNganWasmModule(options.wasmSource);

  const stringGlobals: Record<string, string> = {};
  for (const im of WebAssembly.Module.imports(mod)) {
    if (im.module === '_' && im.kind === 'global') {
      stringGlobals[im.name] = im.name;
    }
  }

  const imports = { _: stringGlobals } as unknown as WebAssembly.Imports;
  function register(instance: WebAssembly.Instance): NganWasmExports {
    const exports = instance.exports as NganWasmExports;
    if (typeof exports.ring_reset === 'function') {
      instanceFactories.set(exports.ring_reset, () =>
        register(new WebAssembly.Instance(mod, imports)));
    }
    return exports;
  }
  return register(await WebAssembly.instantiate(mod, imports));
}
