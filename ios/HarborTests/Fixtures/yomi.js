class DefaultExtension extends MProvider {
  async items() {
    const res = await new Client().get(this.source.baseUrl + "/list.html", {});
    return new Document(res.body).select(".item").map((el) => ({
      name: el.selectFirst("a").text, link: el.selectFirst("a").getHref, imageUrl: this.source.baseUrl + el.selectFirst("img").getSrc,
    }));
  }
  async getPopular(page) { return { list: page === 1 ? await this.items() : [], hasNextPage: false }; }
  async search(query) { return { list: (await this.items()).filter((m) => m.name.includes(query)), hasNextPage: false }; }
  async getDetail(url) {
    const doc = new Document((await new Client().get(this.source.baseUrl + url)).body);
    return { name: doc.selectFirst("h1").text, description: doc.selectFirst(".story").text,
      chapters: doc.select(".chapter").map((el) => ({ name: el.text, url: el.getHref })) };
  }
  async getPageList(url) {
    const doc = new Document((await new Client().get(this.source.baseUrl + url)).body);
    return doc.select("img").map((el) => this.source.baseUrl + el.getSrc);
  }
}
