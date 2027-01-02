import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import { PromptSelection, PromptSearch, parseTags, matchPrompts } from "../../app/javascript/lib/prompt_selection.js"

Deno.test("selection normalizes ids and ignores blanks", () => {
  const selection = new PromptSelection([1, "2", " 3 ", "", null])
  assertEquals(selection.toArray(), ["1", "2", "3"])
  assertEquals(selection.has(2), true)
  assertEquals(selection.has("4"), false)
})

Deno.test("selection keeps ids the filter hides", () => {
  const selection = new PromptSelection(["1", "2"])
  selection.set("3", true)
  selection.set("1", false)
  assertEquals(selection.hiddenIds(["3", "9"]), ["2"])
  assertEquals(selection.hiddenIds([]), ["2", "3"])
})

Deno.test("only the newest search is current", () => {
  const search = new PromptSearch()
  const older = search.begin()
  const newer = search.begin()
  assertEquals(search.isCurrent(older), false)
  assertEquals(search.isCurrent(newer), true)
  search.cancel()
  assertEquals(search.isCurrent(newer), false)
})

Deno.test("parses and matches tags, most overlap first", () => {
  assertEquals(parseTags(" Animal, noun ,,"), ["animal", "noun"])
  const prompts = [
    { id: 1, tags: "noun" },
    { id: 2, tags: "adjective" },
    { id: 3, tags: "animal, noun" }
  ]
  assertEquals(matchPrompts(prompts, ["animal", "noun"]).map(p => p.id), [3, 1])
})
