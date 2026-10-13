/** Minimal HTTP client on top of fetch: conditional GET, JSON POST with bearer token / extra headers, optional insecure TLS. */
import { Agent } from 'undici';

export interface HttpRes {
  status: number;
  body: string;
  etag: string;
  lastMod: string;
  err: string;
}

const UA = 'SignalGrid/0.1 (+node)';
/** Browser identities for feed requests (some sites answer 403 to unknown agents); one is picked at random per request. */
export const BROWSER_UAS = [
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36 Edg/125.0.0.0',
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:126.0) Gecko/20100101 Firefox/126.0',
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15',
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
  'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36',
  'Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0',
];
const randomUa = (): string => BROWSER_UAS[Math.floor(Math.random() * BROWSER_UAS.length)]!;
let insecureAgent: Agent | null = null;

function dispatcherFor(insecure: boolean): object | undefined {
  if (!insecure) return undefined;
  insecureAgent ??= new Agent({ connect: { rejectUnauthorized: false } });
  return insecureAgent;
}

/** Decode with the encoding the XML prolog (or the charset header) names; UTF-8 otherwise. */
export function decodeBody(buf: Uint8Array, contentType = ''): string {
  const head = Buffer.from(buf.subarray(0, 200)).toString('latin1').toLowerCase();
  const cs = /charset=([\w-]+)/.exec(contentType.toLowerCase())?.[1] ?? /encoding=["']([\w-]+)/.exec(head)?.[1] ?? '';
  let label = 'utf-8';
  if (cs && cs !== 'utf-8' && cs !== 'utf8') label = cs === 'iso-8859-1' ? 'windows-1252' : cs;
  try {
    return new TextDecoder(label).decode(buf);
  } catch {
    return new TextDecoder('utf-8').decode(buf);
  }
}

const MAX_BODY = 10 * 1024 * 1024;

/** Read a response body, giving up (null) once it exceeds `max` bytes. */
async function readCapped(r: Response, max: number): Promise<Uint8Array | null> {
  if (Number(r.headers.get('content-length') ?? 0) > max) { void r.body?.cancel(); return null; }
  if (!r.body) return new Uint8Array(0);
  const chunks: Uint8Array[] = [];
  let n = 0;
  for await (const c of r.body as unknown as AsyncIterable<Uint8Array>) {
    n += c.length;
    if (n > max) { void r.body.cancel(); return null; }
    chunks.push(c);
  }
  return chunks.length === 1 ? chunks[0]! : new Uint8Array(Buffer.concat(chunks));
}

function errText(e: unknown): string {
  const err = e as { name?: string; message?: string; cause?: { code?: string; message?: string } };
  if (err?.name === 'TimeoutError' || err?.name === 'AbortError') return 'timeout';
  return err?.cause?.code ?? err?.cause?.message ?? err?.message ?? 'request failed';
}

export async function httpGet(url: string, etag = '', lastMod = '', timeoutMs = 20000): Promise<HttpRes> {
  const res: HttpRes = { status: 0, body: '', etag: '', lastMod: '', err: '' };
  try {
    const headers: Record<string, string> = {
      'user-agent': randomUa(),
      accept: 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
    };
    if (etag) headers['if-none-match'] = etag;
    if (lastMod) headers['if-modified-since'] = lastMod;
    const r = await fetch(url, { headers, redirect: 'follow', signal: AbortSignal.timeout(timeoutMs) });
    res.status = r.status;
    res.etag = r.headers.get('etag') ?? '';
    res.lastMod = r.headers.get('last-modified') ?? '';
    if (r.status === 304) return res;
    if (r.status >= 400) { res.err = 'HTTP ' + r.status; return res; }
    const buf = await readCapped(r, MAX_BODY);
    if (!buf) { res.err = 'response too large'; return res; }
    res.body = decodeBody(buf, r.headers.get('content-type') ?? '');
  } catch (e) {
    res.err = errText(e);
  }
  return res;
}

export async function httpPostJson(
  url: string, bearer: string, body: string, insecure = false, timeoutMs = 20000,
  headers: [string, string][] = [],
): Promise<HttpRes> {
  const res: HttpRes = { status: 0, body: '', etag: '', lastMod: '', err: '' };
  try {
    const h: Record<string, string> = { 'content-type': 'application/json', 'user-agent': UA };
    if (bearer) h.authorization = 'Bearer ' + bearer;
    for (const [k, v] of headers) h[k] = v;
    const init: RequestInit & { dispatcher?: object } = {
      method: 'POST', headers: h, body, signal: AbortSignal.timeout(timeoutMs),
    };
    const d = dispatcherFor(insecure);
    if (d) init.dispatcher = d;
    const r = await fetch(url, init);
    res.status = r.status;
    res.body = await r.text();
  } catch (e) {
    res.err = errText(e);
    if (/CERT|SELF_SIGNED|UNABLE_TO_VERIFY/i.test(res.err)) res.err = 'certificate not trusted';
  }
  return res;
}
