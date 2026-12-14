# DESIGN.md

How Mew looks and behaves on screen, for whoever builds or changes its UI.
[AGENTS.md](AGENTS.md) covers how to build the code; this file covers what the result looks like.

| Source | Role |
| --- | --- |
| This file | Mew's own rules, and the only place a departure from Apple's guidelines is allowed |
| [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) (HIG) | Followed everywhere this file is silent |
| Branch [`feat/menu-bar-panel-prototype`](https://github.com/JoJoJotarou/Mew/tree/feat/menu-bar-panel-prototype) | The prototype these rules came from, never merged; see how a rule looks there, but this file wins where they differ |

The section order follows the [DESIGN.md format](https://github.com/google-labs-code/design.md/blob/main/docs/spec.md);
values sit in tables instead of YAML tokens, because macOS colors change with the appearance and
the person's accent color, which CSS-style tokens cannot express. The code holding them is
`Sources/DesignSystem/`; change a value in both places in one change.

## Overview

Mew is a menu-bar client for the mihomo proxy core. Its panel reads like a native macOS menu
(rows of icon and label, shortcuts at the trailing edge, submenus to the side) with one live
area on top: status, where traffic exits, speeds and a traffic chart.

1. Follow the HIG. Depart only where [Departures from the HIG](#departures-from-the-hig) says so.
2. Don't be wordy. Default to a glyph, badge or mark and put the words in the tooltip and
   accessibility label; use a short word only where it clearly reads better than a glyph and
   fits; never a sentence where a word will do.
3. Show only what is true now. Hide what does not exist in this mode (global mode has no groups,
   direct mode no nodes); dim what exists but is unavailable for the moment (core stopped).
4. Show each fact once. Don't repeat the mode in the hero, because the mode control shows it.
5. Respect the person's settings: accent color, light or dark, Reduce Motion, Reduce Transparency,
   Increase Contrast, Differentiate Without Color, scroll-bar visibility.
6. Stay fast. Measure list and chart work before and after a change, because a panel that
   stutters feels broken.

## Surfaces

| Surface | Holds | Look |
| --- | --- | --- |
| Panel, from the status item | status, system proxy, TUN, outbound mode, subscription, proxy groups, actions | custom drawn, this file |
| Flyout, beside the panel | one list opened from a panel row: subscriptions, groups and their nodes, Core actions | same chrome as the panel |
| Main window | what changes often: the Subscriptions page, which manages subscriptions (add, edit, remove, order, update interval) while the panel's flyout only switches the current one and updates; connections, rules, logs, later statistics | fully native |
| Settings window | set-once preferences: ports, core status and logs, launch at login, chart style, node-search threshold, TUN, updates | standard `Settings` scene with `Form` |

- Put each item in one surface only, because two homes drift apart.
- Subscriptions: the flyout only switches and updates; "Manage Subscriptions…" opens the
  main window's Subscriptions page, the one place that adds, edits, removes and orders them.
- Open the main window from a glyph button at the hero's top trailing corner (tooltip
  "Open Main Window"); open Settings from the bottom row "Settings… ⌘,". Opening either closes
  the panel.
- Open the main window when Mew is launched again while it runs (Finder, Spotlight), because
  the HIG says "Avoid relying on the presence of menu bar extras": a crowded menu bar can hide it.
- Close the panel and its flyout like a menu: on a click outside, Esc, another app becoming
  active, a Space change, and a display change.
- Keep the panel's controls in their active look while its flyout has focus, because the two are
  one menu.
- Show the Dock icon while the main window or Settings is open, and hide it when both close,
  because an `LSUIElement` app's covered window is otherwise unreachable.
- Build the main window from `NavigationSplitView` (full-height sidebar), the system toolbar and
  `Table`. Don't add custom backgrounds or restyle the title bar or toolbar, because the system
  styles them and a custom look drifts from every other Mac app. Mew's colors appear only inside
  table cells.
- Title the main window after the page it shows (Subscriptions, Connections, Rules, Logs), not "Mew"; give
  toolbar items symbols with tooltips; let log text be selected and copied.
- Offer Appearance in Settings as System, Light and Dark, defaulting to System, and apply it to
  every window, the panel and its flyouts at once (see [Departures](#departures-from-the-hig)).

## Colors

- Use the system accent (`Color.accentColor`) for selection, primary actions, and the normal
  subscription quota ring. Don't set a brand color or `.tint`, because the HIG says the app's
  accent applies only while the person's accent is Multicolor; keep the `AccentColor` asset empty.
- Use system colors wherever one fits the role (table below), because they are vibrant on the
  material and adapt to Increase Contrast by themselves.
- Use Mew's palette only for the roles it names. Define each color once, as a dynamic `NSColor`
  in code with all four variants, because `swift test` does not compile asset catalogs and a
  copied palette drifts.
- Give each palette color one hue (OKLCH) in all four variants, because a color that shifts
  between light and dark (orange turning brick red) no longer reads as the same state.
- Hold every palette color to 3:1 on the panel material (`#ECECEC` light, `#323232` dark), and
  its Increase Contrast variants to the HIG's text table: 4.5:1 up to 17 pt, 3:1 at 18 pt or bold.
- That split is the HIG's own fallback: "If your app doesn’t provide this minimum contrast by
  default, ensure it at least provides a higher contrast color scheme when the system setting
  Increase Contrast is turned on." ([Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility))
- Put white text on an accent fill, like macOS's own selected controls, and switch to `#1D1D1F`
  when white falls below 3:1 on the person's accent (yellow, orange, green).
- Color the ↑ and ↓ glyphs and chart marks with upload and download, never the numbers; numbers
  stay in a label color.
- Never let color alone carry a state: a delay shows its number, a warning has a glyph or words,
  a selection has a mark and an accessibility trait, upload and download differ by direction.
- Color DIRECT and REJECT (good, critical) only where they are a traffic outcome, as in
  connections and rules; in a list of choices they are names like any other.

| System color | Role |
| --- | --- |
| `labelColor`, `secondaryLabelColor`, `tertiaryLabelColor` | text, by emphasis |
| `separatorColor` | dividers and the panel's border |
| `tertiarySystemFill` | hovered row, segmented track, unlit chart dots |
| `secondarySystemFill` | pressed row, a row whose flyout is open |

| Palette | Light | Dark | Light, Increase Contrast | Dark, Increase Contrast | Used for |
| --- | --- | --- | --- | --- | --- |
| download | `#2F6FEB` | `#4C8DFF` | `#2463DE` | `#5799FF` | ↓ glyph, download chart marks |
| upload | `#DD5F21` | `#E8692E` | `#BD4100` | `#F4743A` | ↑ glyph, upload chart marks |
| good | `#059B2F` | `#3FB950` | `#017B23` | `#61D86E` | delay under 150 ms, the running dot, DIRECT as an outcome |
| fair | `#A87F04` | `#E3B341` | `#866404` | `#E9B948` | delay 150–299 ms |
| warning | `#CB6D00` | `#F2913F` | `#A25501` | `#FFAE5F` | delay 300–599 ms, a plan near its end or quota |
| critical | `#F24541` | `#FF6B61` | `#CF1C22` | `#FFAA9C` | delay 600 ms or more, timeout, REJECT as an outcome, failures, the stopped dot |
| on-warning, on-critical | `#FFFFFF` | `#351802`, `#3A0A07` | `#FFFFFF` | same as dark | text on a warning or critical fill |
| hero secondary | black 62% | white 68% | `labelColor` | `labelColor` | secondary hero text over the chart |

## Typography

- Use the system font only. Use monospaced digits wherever a number ticks, so it never shifts.
- Show units smaller and dimmer than their numbers: a speed reads as number 13 pt, unit 11 pt.
- Don't go below 10 pt, the HIG's macOS minimum, map labels and drawn glyphs included.
- In the main window and Settings, use the system text styles, not the sizes below.
- Add a role here before using a new size.

| Role | Size and weight |
| --- | --- |
| Hero title (where traffic exits) | 22 semibold |
| Hero alert title (core stopped, port in use) | 19 semibold |
| Hero status line | 12 medium |
| Hero speed | 13 medium, monospaced digits; unit 11 regular; arrow 10 bold |
| Row title, row icon | 13 regular; emphasis 13 medium |
| Segmented control | 12 regular; the selected segment 12 semibold |
| Inline button | 12 medium |
| Detail, delay | 12 regular; delay with monospaced digits |
| Caption | 11 regular |
| Badge | 11 semibold, monospaced digits |
| Small mark (chevron, group-type letter, icon button glyph) | 10–11 semibold |

## Layout

| Measure | Value |
| --- | --- |
| Panel width | 360 pt |
| Flyout width | 320 pt, 6 pt from the panel |
| Panel and flyout height cap | 80% of the screen's visible height, 8 pt from its edges |
| Gutter (row leading and trailing padding) | 16 pt |
| Row height | 28 pt one line, 44 pt two lines (18 + 2 + 14) |
| Row highlight | 6 pt in from the panel edge |
| Section spacing | 8 pt above a header and below a section's last row |
| Hero height | 164 pt in every mode and chart style |
| Row columns | icon 20, spacing 8, delay 46 (right-aligned), accessory 12 |
| Icon button | 20 × 20 pt |
| Segmented control | 168 × 24 pt |
| Search field | 26 pt high |
| Status dot | 7 pt |

- Lay out every list row as icon | title … value | delay | accessory between the gutters, so
  columns line up across rows.
- Never leave an empty leading column. If no row in a list has an icon, start names at the gutter.
- Keep the hero, the controls and the bottom menu at a fixed height; only the middle grows,
  shrinks or scrolls.
- Inset every divider 16 pt from both side edges; never draw one full-bleed.
- Open a flyout to the right of the panel, and to the left only when the right lacks room, with
  its first row level with the row that opened it.
- Truncate a name at its tail, and a host, path or chain in its middle, because their ends carry
  the port, the file and the exit.
- Show a missing value as "—" in tertiary color, never as a blank.

## Elevation & Depth

- Back the panel and every flyout with the system window-background material:
  `NSVisualEffectView` with `.windowBackground`, behind-window blending, always active. Draw
  nothing over it; the system adapts it to light, dark, Reduce Transparency and Increase Contrast.
- Give the panel and every flyout one chrome: that material, a 0.5 pt `separatorColor` border,
  and a shadow about as tight as a system menu's. Don't use a large soft shadow, because it makes
  the panel float apart from the menu bar.
- Draw everything on one surface. Don't use cards, because they split a menu into boxes.

## Shapes

Use continuous (squircle) corners everywhere, from this scale only:

| Shape | Radius |
| --- | --- |
| Panel, flyout | 22 pt |
| Row highlight, segmented track, search field, inline button | 8 pt |
| Icon button wash | 6 pt |
| 16 pt badge | 4 pt |
| A shape inside another | the outer radius minus the inset |

| Badge | Look |
| --- | --- |
| Status (update version, plan alert) | a capsule filled at full opacity with the status color (accent, warning, critical), its text in that color's on-color; interactive states use a subtle label-colored overlay so contrast stays above the palette floor |
| Group type | one letter (S/U/F/L) on a 16 pt square in `secondarySystemFill`; inverted (label-colored square) when the group is pinned to one node |

## Motion & Micro-interaction

- Animate every expand and collapse with one curve: smooth, 0.25 s, no bounce, because an
  overshoot is cut off at the screen's height cap.
- Never let the panel jump or show a window resize; the content animates, the window follows.
- Under Reduce Motion, cross-fade or switch instantly instead of sliding.
- Confirm a quick action in place: the row shows ✓ and "Copied" for about 0.8 s, then the panel
  closes.
- Don't fade a chart's older history, and don't blur or filter list content, because filters
  flash over the material.

## Voice & Content Strategy

Use the terms mihomo and its established clients use.

| English | 简体中文 |
| --- | --- |
| Outbound Mode: Rule / Global / Direct | 出站模式：规则 / 全局 / 直连 |
| System Proxy, TUN Mode | 系统代理, TUN 模式 |
| Subscription, Proxy Groups, Node | 订阅, 代理组, 节点 |
| DIRECT / REJECT (policies) | 直连 / 拒绝 |
| Update All, Import from Clipboard, Manage Subscriptions… | 更新全部, 从剪贴板导入, 管理订阅… |
| Close All Connections, Restart Core | 关闭所有连接, 重启内核 |
| Update GEO Database, Update Rule Providers, Update Proxy Providers | 更新 GEO 数据库, 更新规则集合, 更新代理集合 |
| Copy Terminal Proxy Command | 复制终端代理命令 |

- Show proxy group and node names exactly as the provider wrote them. Don't parse out
  multipliers, regions or flags, because providers' naming schemes differ and a parser guesses
  wrong. Only DIRECT and REJECT are translated.
- Name an exit by place, never by data center: "Websites see Hong Kong", "Exits in Tokyo".
  Label a place guessed from a node name as a guess, and say when nothing was measured.
- Put upload before download everywhere: ↑ over ↓ in the hero, ↑ then ↓ in table columns.
- Format bytes and speeds with one shared formatter, so the hero and the tables never disagree:
  binary (1024) units B, KB, MB, GB, TB and "/s", one decimal below 10 ("0 B/s", "13 KB", "1.2 MB/s").
  Keep units in English in every language; never "字节" or "/秒", because the symbols are shorter
  and every Mac user reads them.
- Use title case for buttons and row titles and sentence case for status text and tooltips, in
  English; one string key per wording.
- Add "…" to a row whose action needs more input or choices before it completes, as the HIG's
  menus page says: "Settings…", "Manage Subscriptions…", "Check for Updates…".
- Show a row's working keyboard shortcut at its trailing edge, like a menu: "Settings… ⌘,",
  "Quit Mew ⌘Q".
- Make a tooltip say what a control does or shows, not only repeat its name.
- Every string goes through `Localizable.xcstrings` with all app languages filled in.

## Components

| Component | Rule |
| --- | --- |
| Hero | Full-bleed. Status line: when healthy, the running (good) or starting (fair) dot with its state word; when running/starting with core/store/all-timed-out issues (subscription update/expiry/quota warnings stay exclusively on the Subscription row badge), a non-color severity glyph with the top issue (inline action for a single actionable issue; a `+N more` pill opening the Issues flyout when more than one issue is active); on core failure, the blocking glyph with "Error" (plus `+N more` when additional issues exist) so the alert headline below is not duplicated; when stopped, the critical dot with "Stopped" (plus an issue-count pill if issues exist), keeping panel height fixed at 164 pt; then the main-window button at the trailing corner. Title is the exit place on the left; two compact aligned lines (`↑ speed · today` over `↓ speed · today`) on the right. The chart fills the plot band and fades to about 30% under the text rows, so secondary text keeps its contrast |
| Hero, stopped or port in use | The alert title, one 12 pt line saying what to do (it may wrap to two lines), and one filled critical button such as "Open Settings" that never truncates |
| Issues flyout | Opened from the Hero status line pill (mouse or keyboard). Lists active blocking and warning issues ordered by severity, each with a non-color severity glyph, title, detail line, and optional right-aligned remediation action |
| Traffic chart | Five styles: dot matrix, curve, 90° steps, mirrored pulse, flight arc. In the four plotted styles upload grows up and download grows down; the flight arc draws routes on a map. When stopped or starting, draw a dashed zero baseline; when running and idle (0 B/s), curve and 90° steps draw a calm solid baseline with faint tinted readiness rails and right-hand live dots, mirrored pulse draws subtle resting equalizer ticks across the baseline, and dot matrix shows its resting unlit dot grid |
| Control rows | System Proxy (switch), TUN Mode (switch), then Outbound Mode (segmented control Rule / Global / Direct, exposed to VoiceOver as one picker); icon, label, control; they never highlight on hover, because they are settings, not actions. Turning System Proxy or TUN on without the helper approved opens System Settings › Login Items while keeping the menu bar panel open with an inline waiting notice and busy spinner, and completes the toggle in place once approved (or cancels cleanly if dismissed or declined) |
| Subscription row | Icon, fixed label "Subscription", then the current subscription's name · usage and ›. Opens a flyout; status shows as a badge |
| Proxy Groups row | Opens a flyout of groups; a group pushes its node list in place inside that flyout |
| Group row | Type badge at the gutter, name … state (truncates first), delay, ›. The state is the current pick (shown directly, including when the pick is another group); nothing, and no delay, for load balance |
| Group's node list header | ‹ back; the name (13 medium) then the type word and, while search is hidden, the member count (12 secondary, as "Selector · 6"); glyph actions: unpin (pinned groups only), sort order, test all. Below it a search row whose placeholder carries the count, hidden below a member count set in Settings (default 10) |
| Global node list header | One row: search, sort order, test all; no back and no title, because it is the top level |
| Node row | One line: name, delay. The current pick (or pinned node in an automatic group, even if timed out) has a 3 × 14 pt accent bar inside the row's highlight, centered between the highlight's edge and the name. Clicking the already-pinned node in a URLTest/Fallback group unpins it to resume Auto (the header unpin button remains available too). Protocol and UDP show in the tooltip |
| Node order | Referenced groups and DIRECT/REJECT first, a hairline, then nodes; sorting applies below the hairline only |
| Subscription flyout row | Line 1: name … a thin accent check when current, ↻ on hover. Line 2: 16 pt usage ring in a 22 pt rail (system accent color normally; warning/critical colors when traffic is low), quota, expiry (or "No expiry" when a plan carries quota without an expiration date) … last update. A plan near or past its end colors its date and labels it explicitly ("Expires" / "Expired") without adding a triangle icon; little traffic left overrides the ring with warning or critical and says so in its tooltip and accessibility value |
| Bottom menu | Copy Terminal Proxy Command, Core ›, then Check for Updates… (version badge when one is out), Settings… ⌘,, then Quit Mew ⌘Q |
| Divider | A hairline inset to the gutters |
| Scroll area | The scroll knob without a track and without edge fades, in whichever scroller style the person chose in System Settings |

- Reuse a component before writing a new one; extend it when a variant is needed.
- Grade delays with the palette's good, fair, warning and critical steps (see [Colors](#colors)).
- Dim a disabled control to 50% opacity, the same everywhere.

## Accessibility

- Give every glyph-only control an accessibility label; its tooltip says what it does.
- Expose custom controls as what they act like: rows as buttons, a row that opens a flyout with
  a hint and an expanded value, the current pick as selected, a group's type and pinned state in
  its label, the usage ring and charts as values in words.
- Make the panel and flyouts work from the keyboard alone: ↑ and ↓ move, Return activates, →
  opens a flyout (or steps a focused segmented control), ← goes back (or steps back), Space triggers
  a focused row's secondary hover action (delay test, subscription update), and Esc goes back and
  then closes.
- Show an action that appears on hover (test delay, update) on the keyboard-focused row too, and
  offer it as a VoiceOver action.
- Use `secondarySystemFill` for the 6 pt icon-button hover wash across header, status and inline
  action buttons.

## Departures from the HIG

| Mew does | HIG says | Why |
| --- | --- | --- |
| Opens a custom panel from the status item | "Display a menu — not a popover — when people click your menu bar extra. Unless the app functionality you want to expose is too complex for a menu, avoid presenting it in a popover." ([The menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)) | A live chart, segmented control, search and per-row actions are more than a menu holds; the panel keeps a menu's rows, shortcuts and keyboard behavior |
| Opens flyouts beside the panel, and pushes a group's nodes inside its flyout | "Never show a cascade or hierarchy of popovers, in which one emerges from another." ([Popovers](https://developer.apple.com/design/human-interface-guidelines/popovers)); submenus: "it’s generally best to restrict them to a single level" ([Menus](https://developer.apple.com/design/human-interface-guidelines/menus)) | Flyouts are the panel's submenus and behave like them: one at a time, beside their row, right first. The node list replaces the group list inside the same flyout, so only one flyout is ever open |
| Draws its own palette on the material, with upload in the orange family of warning and download near the blue accent | "Regardless of the material you choose, use vibrant colors on top of it." ([Materials](https://developer.apple.com/design/human-interface-guidelines/materials)); "Avoid using the same color to mean different things." ([Color](https://developer.apple.com/design/human-interface-guidelines/color)) | In light mode systemGreen, systemYellow and systemOrange sit below 2:1 on the material, too faint for text or thin marks. Upload and download color only arrows and chart marks, warning only delays and alerts (including low-quota usage rings), and the accent only selection and normal usage rings, so no element mixes them; blue down and orange up is the common traffic pairing |
| Offers its own Appearance setting (System, Light, Dark) | "Avoid offering an app-specific appearance setting. An app-specific appearance mode option creates more work for people because they have to adjust more than one setting to get the appearance they want." ([Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode)) | People expect the choice in a utility they keep open beside other apps. It defaults to System, so nobody has to set it twice |

Add a row here, with the maintainer's approval, before departing anywhere else.

## Do's and Don'ts

Each of these was tried in the prototype and rejected; don't propose it again.

- Don't use an `NSMenu` inside the panel, because it cannot hold the panel's controls or look.
- Don't expand node or subscription lists in place in the panel, because long lists there were
  hard to use; use a flyout.
- Don't glide one reused window between flyout lists, because every swap effect tried (fade,
  blur, spring) looked worse than one window per list.
- Don't draw a scroll track or fade a list's edges, because a track frames the list and a fade
  reads as a shadow.
- Don't mark a list's current pick with an accent background or a checkmark column, because the
  fill outshouts the rows and the column leaves an empty leading column.
- Don't replace the node list's sort glyph with a word, because the maintainer preferred the
  glyph on a real Mac.
- Don't add a "⋯" drawer, update banners, or an update dot on the menu-bar icon, because each
  hides actions or nags; an update shows as a badge on its row.
- Don't put text plates or capsules behind hero text, because they box the full-bleed hero, and
  don't show stale idle statistics, because they read as live.

## Porting from the prototype

Rebuild each page on `main` from these rules, using the prototype only to see the result. Leave
behind:

- Mock data driving real views (`PrototypeData`, prototype scenarios, stub actions).
- Comparison switches: the panel material picker, hero text treatments, debug digit shortcuts,
  the Settings "Debug" section.
- Benchmark and capture hooks (`PanelBenchmark`, `FlyoutSwapCapture`, hover overrides passed
  through rows only for tests).
- Styles that lost a comparison, such as the accent-wash selection.

## Changing the look

1. Build options to compare in SwiftUI inside the app, switchable from Settings or a debug
   menu, and make them differ at a glance. Don't make HTML mockups.
2. Render them with `make test FILTER=<Name>ViewRenderTests` and check light and dark in
   `.build/renders/`.
3. The maintainer judges looks on a real Mac. Don't commit a look before they approve it.
4. Update this file in the same change that lands an approved look, and remove the losing options.
