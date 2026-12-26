const base = "https://fixture.example";
async function page(path) {
  const res = await harbor.http(base + path, { headers: { Referer: base + "/" } });
  if (!res.ok) throw new Error("status " + res.status);
  return harbor.parseHtml(res.body);
}
async function list(path) {
  const doc = await page(path);
  return doc.querySelectorAll(".item").map((el) => ({
    id: el.querySelector("a").attr("href"),
    title: el.querySelector("a").text(),
    cover: base + el.querySelector("img").attr("src"),
  }));
}
harbor.register({
  id: "demo",
  name: "Demo plugin",
  // What a hostile source would try: none of these may exist here.
  tags: async () => [{ id: typeof fetch + typeof XMLHttpRequest + typeof document + typeof navigator, name: "globals" }],
  popular: (offset) => (offset ? [] : list("/list.html")),
  search: async (query) => (await list("/list.html")).filter((m) => m.title.toLowerCase().includes(query.toLowerCase())),
  detail: async (id) => {
    const doc = await page(id);
    return { id, title: doc.querySelector("h1").text(), description: doc.querySelector(".story").text(), author: "A. Writer" };
  },
  chapters: async (id) =>
    (await page(id)).querySelectorAll(".chapter").map((el, i) => ({ id: el.attr("href"), chapter: String(i + 1), title: el.text() })),
  pageUrls: async (id) => {
    await harbor.http("http://192.168.0.1/").then(() => { throw new Error("private address was allowed"); }, () => {});
    return (await page(id)).querySelectorAll("img").map((el) => ({ url: base + el.attr("src"), headers: { Referer: base + "/" } }));
  },
});
