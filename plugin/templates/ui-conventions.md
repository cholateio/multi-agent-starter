# UI conventions

<!-- Read before adding or rearranging UI. Keep it short: what exists, what to copy, what not to do. -->

## Components that already exist

| Component | File | Use it for |
|---|---|---|
| [SidebarItem] | [src/components/SidebarItem.tsx] | [one entry in the sidebar] |

## Reference items

When a request says "like X" or "same level as X", copy X's parent, component and data source.

- [Sidebar entries: copy "Alpha" in src/components/Sidebar.tsx]

## Names for places

So "the thing in the left sidebar" means one thing.

| Name | Where |
|---|---|
| [sidebar] | [left column, src/components/Sidebar.tsx] |

## Structure markers

Project components that create structure. Mirror them in `kit.toml` `[structure] markers`
so `kit delta` counts them.

- [`<SidebarGroup`]

## Do not

- Add a group, heading, layout container, component file, page or route that the request did not name. Ask first.
- [A project rule, e.g. "No inline colors; use the tokens in src/styles/tokens.css."]
