const base = "https://fixture.example";
harbor.register({
  id: "books",
  name: "Demo books",
  popular: async (offset) => (offset ? [] : [{ id: "/title-1.html", title: "The Harbor Story", authors: ["A. Writer"] }]),
  search: async (q) => [{ id: "/title-1.html", title: "Found " + q, authors: ["A. Writer"] }],
  detail: async (id) => ({ id, title: "The Harbor Story", description: "A story about a harbor.", authors: ["A. Writer"] }),
  chapters: async () => [{ title: "Volume 1", chapters: [{ id: "/chapter-1.html", title: "One" }, { id: "/chapter-2.html", title: "Two" }] }],
  content: async (id) => {
    const doc = await harbor.parseHtml((await harbor.http(base + id)).body);
    return { text: doc.querySelectorAll(".text p").map((p) => p.text()).join("\n\n") };
  },
});
