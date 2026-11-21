// Structural assertions for "add items next to an existing one" changes.
// Copy into the project's e2e folder and adapt the three constants.
//
// What it pins down (a screenshot diff only says "different", not "one level too many"):
//   1. every new item has the same parent as the reference item
//   2. every new item is rendered by the same element as the reference item
//   3. the page gained no heading and no group around them
//
// Run:  PAGE_URL=http://localhost:3000/ npx playwright test structure.spec.ts
import { expect, test } from "@playwright/test";

const PAGE_URL = process.env.PAGE_URL ?? "http://localhost:3000/";
const REFERENCE = "Alpha"; // an item that already existed
const ADDED = ["Ann", "Ben", "Cid"]; // the items this change adds
const HEADINGS_BEFORE = Number(process.env.HEADINGS_BEFORE ?? 0); // headings inside <nav> before the change

test("new items are siblings of the reference item and add no structure", async ({ page }) => {
  await page.goto(PAGE_URL);
  const nav = page.getByRole("navigation");
  const ref = nav.getByRole("listitem").filter({ hasText: REFERENCE });
  await expect(ref).toHaveCount(1);

  for (const label of ADDED) {
    const item = nav.getByRole("listitem").filter({ hasText: label });
    await expect(item, `${label} is rendered once`).toHaveCount(1);
    const sameParent = await item.evaluate(
      (el, refEl) => el.parentElement === (refEl as Element).parentElement,
      await ref.elementHandle(),
    );
    expect(sameParent, `${label} has the same parent as ${REFERENCE}`).toBe(true);
    expect(await item.evaluate((el) => el.tagName + "." + el.className), `${label} uses the same element`).toBe(
      await ref.evaluate((el) => el.tagName + "." + el.className),
    );
  }

  await expect(nav.getByRole("heading"), "no new heading inside the navigation").toHaveCount(HEADINGS_BEFORE);
  await expect(nav.getByRole("list"), "still one list").toHaveCount(1);
});
