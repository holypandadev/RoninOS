# RoninHub: About this System

Status: approved 2026-12-22.

A page, last under This PC in the sidebar: the RoninOS logo centred on top, then two cards.

- **Software:** RoninOS version, Kernel version, Hyprland version, Graphics platform.
- **Hardware:** Processor, RAM, GPU, Manufacturer, Product name, System version.

Nothing else on it.

## Approaches

1. **A reader of its own in `src/core/systeminfo` (chosen).** Plain functions turn what the PC answered
   into rows, so real answers from several machines are the tests; graphics cards go through the same
   `parseLspci` as Drivers. Read in the background each time the page opens.
2. More properties on `Hub`: it already does too much, and it reads the graphics cards once at start.
3. Calling fastfetch: one more dependency, and its output isn't made to be parsed.

## What each case shows

| Case | Shown |
|---|---|
| Filler from boards sold alone ("To Be Filled By O.E.M.", "System Product Name", "Default string"), or nothing | "Not available", in grey |
| Several graphics cards | One per line |
| Virtual machine | What it says of itself ("QEMU") |
| Hyprland doesn't answer | The installed version and "(not running)"; "Not available" when there is none |
| RAM | The size sold (32 GB for 31.3 readable); the real figure when it is more than 7% below one |
| Long names, narrow window | Wrap to another line, never cut |
| Company endings ("Co., Ltd.", "Inc.") and clock speeds | Left out |

`hyprctl` and `Hyprland` get 2 seconds each and `lspci` 3, off the window's thread.

With this entry and Disks the sidebar's pages no longer fit the lowest window (560 px) at their full
height; the Disks change makes the rows lower there.
