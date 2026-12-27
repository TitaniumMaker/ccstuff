Here are some computercraft: tweaked 1.89.2 scripts made for tekkit 2 modpack, works on other mods.



RemoteStockroom:
- PC and monitor Touchscreen inventory manager with Custom names, Multiple sources, Request 1 and Dedicated request tab, Kits, Favorites, Wireless relays, Chat requests,
  Colored tabs, Network manager, Auto peripheral discovery, Search option, Logs and Debug.
- Items with same name but different meta or damage are displayed as item 1, item 2.
- Support for pocket PC.
- Connect relays on different locations and wirelessly syncronize all items/peripherals with main server automaticly



Tools/Directinv.lua
- Transfers items from left inventory directly to inventory.
- Bind a introspection module and right click on manipulator on right.

Tools/AdvCrafter.lua
- Transfers items from input to output with count, slots, item filter and cycle timer.
- Can be used for crafting, smelting and other automatic mass transfers.
- Peripheral view with advanced search option and custom peripheral names/colors.
- (WIP) Dedicated crafting tab with recipe list from URL, request 1x button and dedicated page when item is clicked with count, output and resourchesallhows all or only craftable.
- Custom names for liquids and items.
- Editing whil yclese cycles are running might be slow. Terminate and pause trough config if stuck. **

Tools/ltransfer.lua
- Transfers liquid from right side to left side (edit file for custom sides)
- use ltransfer.lua (amount) (liquid name).
