// node engine/collections.mjs [path to Harbor's src folder]
// Writes Harbor/Resources/engine/collections.json: the title lists behind the desktop's Collections screens.
import { readFileSync, writeFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const lib = join(process.argv[2] ?? join(here, "../../src"), "lib");

function list(file, name) {
  const js = stripTypeScriptTypes(readFileSync(join(lib, file), "utf8"));
  const m = js.match(new RegExp(`const ${name}\\s*=\\s*(\\[[\\s\\S]*?^\\]);`, "m"));
  if (!m) throw new Error(`${file} has no list ${name}`);
  return new Function("t", `return ${m[1]}`)((s) => s).map((c) => ({
    id: c.id,
    name: c.name,
    subtitle: c.subtitle ?? "",
    award: c.award === true || /award|prize|nobel|booker|pulitzer/i.test(c.name),
    titles: c.titles.map((x) => x.title ?? x),
  }));
}
const out = {
  manga: list("manga/collections.ts", "MANGA_COLLECTIONS"),
  ebook: list("ebook/collections.ts", "EBOOK_AWARD_COLLECTIONS"),
};
writeFileSync(join(here, "../Harbor/Resources/engine/collections.json"), JSON.stringify(out, null, 1) + "\n");
console.log(out.manga.length, out.ebook.length);
