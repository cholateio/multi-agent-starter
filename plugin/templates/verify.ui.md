
## UI structure check (example)

A screenshot diff says "different"; it does not say "one level too many". When a change adds
items next to an existing one, pin the structure down. Adapt this and add it to `[verify.slow]`
in `kit.toml` (`e2e = "npx playwright test"`):

```ts
import { expect, test } from "@playwright/test";

const REFERENCE = "[an item that already existed]";
const ADDED = ["[new item 1]", "[new item 2]"];

test("new items are siblings of the reference item and add no structure", async ({ page }) => {
  await page.goto(process.env.PAGE_URL ?? "http://localhost:3000/");
  const nav = page.getByRole("navigation");
  const ref = nav.getByRole("listitem").filter({ hasText: REFERENCE });
  for (const label of ADDED) {
    const item = nav.getByRole("listitem").filter({ hasText: label });
    await expect(item).toHaveCount(1);
    expect(
      await item.evaluate((el, r) => el.parentElement === (r as Element).parentElement, await ref.elementHandle()),
      `${label} has the same parent as ${REFERENCE}`,
    ).toBe(true);
  }
  await expect(nav.getByRole("heading")).toHaveCount(0); // the number of headings before the change
  await expect(nav.getByRole("list")).toHaveCount(1);
});
```

Conventions for UI changes: `docs/ui/conventions.md`.
