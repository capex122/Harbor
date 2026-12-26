// The page has no network of its own (see its content security policy). Every request goes to the app, which
// sends it with URLSession.
const native = async (kind, payload) => {
  const answer = await window.webkit.messageHandlers.harbor.postMessage({ kind, ...payload });
  if (answer && answer.error) throw new Error(answer.error);
  return answer;
};
const FINAL_URL_HEADER = "x-harbor-final-url";
const SUBTITLE_PUBLIC_NETWORK_HEADER = "x-harbor-public";

function bytesOf(base64) {
  const binary = atob(base64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}
function base64Of(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000)
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

async function safeFetch(url, init = {}) {
  if (init.signal?.aborted) throw new Error("cancelled");
  const body = init.body;
  const answer = await native("http", {
    url: assertSafeUrl(String(url)),
    method: init.method ?? "GET",
    headers: Object.fromEntries(Object.entries(init.headers ?? {}).map(([k, v]) => [k, String(v)])),
    body: body == null ? null : base64Of(typeof body === "string" ? new TextEncoder().encode(body) : body),
    follow: init.redirect !== "manual" && init.redirect !== "error",
  });
  const headers = new Headers();
  for (const [name, value] of Object.entries(answer.headers)) {
    try {
      headers.set(name, value);
    } catch {
      // A header the browser refuses is of no use to a source either.
    }
  }
  headers.set(FINAL_URL_HEADER, encodeURI(decodeURI(answer.url)));
  const empty = [101, 204, 205, 304].includes(answer.status);
  return new Response(empty ? null : bytesOf(answer.body), { status: answer.status, headers });
}
const safeFetchBytes = (url, init) => safeFetch(url, init);
const safeFetchBase64 = () => null;

const SECOND_LEVEL = /^(?:co|com|net|org|gov|edu|ac|ne|or|go|gob|web|my)$/;
function siteOf(host) {
  const parts = host.toLowerCase().replace(/\.$/, "").split(".");
  const keep = parts.length > 2 && parts.at(-1).length === 2 && SECOND_LEVEL.test(parts.at(-2)) ? 3 : 2;
  return parts.slice(-keep).join(".");
}
const sameSiteHost = (a, b) => !!a && !!b && (a === b || siteOf(a) === siteOf(b));
