// What the app calls. Every function returns JSON text. Records describe an installed source; the code of a plugin
// stays in the app until it is needed.
const MAX_SOURCE = 2 * 1024 * 1024;
const workers = new Map();

async function fetchText(url) {
  const res = await safeFetch(assertSafeUrl(url));
  if (!res.ok) throw new Error(`The address answered with an error (${res.status}).`);
  return res.text();
}

function mangayomiCode(record, source) {
  const meta = {
    id: record.id, name: record.name, lang: record.lang, baseUrl: record.baseUrl ?? "", apiUrl: record.apiUrl ?? "",
    iconUrl: record.icon, version: record.version, isNsfw: record.nsfw, pageSize: MANGA_PAGE,
  };
  return `${MANGAYOMI_PRELUDE}\nvar __harborSource = ${JSON.stringify(meta)};\n${source}\n${MANGAYOMI_EPILOGUE}`;
}

function spawn(record, source) {
  return new PluginWorker(
    { ...record, source: record.kind === "mangayomi" ? mangayomiCode(record, source) : source },
    { readyTimeoutMs: 20_000 },
  );
}

async function worker(record) {
  const key = `${record.media}:${record.id}`;
  const old = workers.get(key);
  if (old && old.hash === record.hash) return old.worker;
  old?.worker.dispose();
  const { source } = await native("code", { key });
  const fresh = { hash: record.hash, worker: spawn(record, source) };
  workers.set(key, fresh);
  return fresh.worker;
}

const FOREIGN = {
  tachiyomi:
    "This is a Tachiyomi or Mihon repository. Its sources are Android apps, so they need a Suwayomi server. Add the repository there and connect the server here.",
  paperback: "Paperback sources only work inside the Paperback app.",
  mangayomi: "None of the sources in this repository are written in JavaScript, which Harbor needs.",
  unknown: "This address holds no sources that Harbor understands.",
};

const calls = {
  /** Looks at an address or a pasted config and says what can be installed from it. */
  async browse(media, input) {
    const text = input.trim();
    const pasted = text.startsWith("{");
    const url = pasted ? "" : assertSafeUrl(/^https?:\/\//i.test(text) ? text : `https://${text}`);
    let parsed;
    try {
      parsed = JSON.parse(pasted ? text : await fetchText(url));
    } catch (e) {
      if (e instanceof SyntaxError) throw new Error("This is not a source list. The address must lead to a JSON file.");
      throw e;
    }
    const single = parsed && !Array.isArray(parsed) && parsed.baseUrl && parsed.list;
    if (single) return { name: String(parsed.name ?? ""), url, site: calls.site(media, JSON.stringify(parsed)), entries: [] };
    const rows = Array.isArray(parsed?.plugins) ? parsed.plugins : [];
    const name = typeof parsed?.name === "string" ? parsed.name : new URL(url).hostname;
    if (media === "ebook") {
      const mark = (v) => v === "ebook" || v === "novel";
      const isBooks = mark(parsed?.type) || mark(parsed?.mediaType);
      const entries = rows.map((r) => BookRepo.manifest(r, isBooks)).filter(Boolean);
      if (!entries.length)
        throw new Error(rows.length ? "This repository holds manga sources, not eBooks." : FOREIGN.unknown);
      return { name, url, entries: entries.map((e) => ({ ...e, kind: "plugin", raw: e })) };
    }
    const plugins = rows.map(MangaRepo.toManifest).filter(Boolean);
    if (plugins.length) return { name, url, entries: plugins.map((e) => ({ ...e, kind: "plugin", raw: e })) };
    const found = Mangayomi.dedupeVariants(Mangayomi.parseMangayomiIndex(parsed));
    if (found.length)
      return {
        name, url,
        entries: found.map((e) => ({
          id: Mangayomi.entryId(e, url), name: e.name, version: String(e.version), lang: e.lang, nsfw: e.isNsfw === true,
          icon: e.iconUrl, kind: "mangayomi", raw: e,
        })),
      };
    throw new Error(FOREIGN[MangaRepo.classifyForeign(parsed)?.kind ?? "unknown"]);
  },

  /** Downloads one source and starts it once, so a broken one is refused before it is saved. */
  async install(media, entry, repo) {
    const raw = entry.raw;
    const code = assertSafeUrl(new URL(entry.kind === "mangayomi" ? raw.sourceCodeUrl : raw.entry, repo).href);
    const source = await fetchText(code);
    if (source.length > MAX_SOURCE) throw new Error("This source is too large.");
    const record = {
      media, kind: entry.kind, id: entry.id, name: entry.name, version: entry.version, lang: entry.lang,
      nsfw: entry.nsfw, icon: entry.icon, repo,
    };
    if (entry.kind === "mangayomi") {
      record.baseUrl = raw.baseUrl.replace(/\/+$/, "");
      record.apiUrl = (raw.apiUrl ?? "").replace(/\/+$/, "");
    }
    const probe = spawn(record, source);
    try {
      const meta = await probe.meta();
      const has = new Set(meta.methods ?? []);
      const needed = ["popular", "search", "detail", "chapters"];
      const readable = media === "ebook" ? has.has("content") || has.has("pageUrls") : has.has("pageUrls");
      if (!needed.every((m) => has.has(m)) || !readable) throw new Error("This source lacks parts that Harbor needs.");
      record.hasTags = meta.hasTags;
    } finally {
      probe.dispose();
    }
    return { record, source };
  },

  /** A website described by selectors. */
  site(media, text) {
    if (media === "ebook") {
      const config = BookSources.parseEBookSourceConfig(text);
      return {
        media, kind: "html", id: BookSources.sourceId("html", config.baseUrl), name: config.name, version: "1", lang: "",
        nsfw: false, icon: config.iconUrl, baseUrl: config.baseUrl, config: JSON.stringify(config),
      };
    }
    const config = MangaHtml.parseHtmlConfig(text);
    if (!config) throw new Error("The config is missing a required field.");
    return {
      media, kind: "html", id: customMangaId("html", config.baseUrl), name: config.name, version: "1", lang: "", nsfw: false,
      icon: config.iconUrl, baseUrl: config.baseUrl, config: JSON.stringify(config),
    };
  },

  async run(record, method, args) {
    return record.media === "ebook" ? book(record, method, args) : manga(record, method, args);
  },

  drop(key) {
    workers.get(key)?.worker.dispose();
    workers.delete(key);
  },
};

const sites = new Map();
function site(record) {
  const key = `${record.media}:${record.id}:${record.config}`;
  if (!sites.has(key)) {
    const config = JSON.parse(record.config);
    const made =
      record.media === "ebook"
        ? Books.htmlProvider({ id: record.id, name: record.name, iconUrl: record.icon, config })
        : MangaHtml.makeHtmlProvider(record.id, config);
    sites.set(key, made);
  }
  return sites.get(key);
}

const TIMEOUT = { content: 45_000, pageUrls: 45_000 };

async function manga(record, method, args) {
  const pages = (v) => Adapter.toPages(v, record.baseUrl);
  if (record.kind === "html") {
    const value = await site(record)[method](...args);
    return method === "pageUrls" ? pages(value) : value;
  }
  const value = await (await worker(record)).call(method, args, TIMEOUT[method] ?? 30_000);
  switch (method) {
    case "popular":
    case "search":
      return Adapter.toSummaries(value);
    case "detail":
      return Adapter.toSummary(value);
    case "chapters":
      return Adapter.toChapters(value);
    case "pageUrls":
      return pages(value);
    default:
      return Adapter.toTags(value);
  }
}

async function book(record, method, args) {
  if (record.kind === "html") return site(record)[method](...args);
  const provider = { id: `plugin:${record.id}`, name: record.name };
  const host = await worker(record);
  const call = (name, list = args) => host.call(name, list, TIMEOUT[name] ?? 30_000);
  switch (method) {
    case "popular":
    case "search":
      return Books.pluginList(provider, await call(method));
    case "detail":
      return Books.pluginEBook(provider, await call(method));
    case "chapters":
      return Books.pluginChapters(await call(method));
    case "content":
      try {
        return Books.pluginContent(await call("content"));
      } catch (e) {
        if (!(e instanceof Error) || !e.message.includes("no method: content")) throw e;
        const images = Adapter.toPages(await call("pageUrls"), record.baseUrl).map((p) => p.url);
        return Books.pluginContent({ images });
      }
  }
}

window.harborCall = async (name, args) => JSON.stringify((await calls[name](...JSON.parse(args))) ?? null);
