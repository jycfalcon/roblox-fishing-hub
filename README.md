# Battle Isle Farm (Heavyweight Fishing)

A small farming script for Battlefield Isle: fish picker (fight or skip), TP to spawn / fish spot / saved spot, auto boss (Enzo, Long Diaohai), Sell all, and auto-sell at 800 fish.

## Run it
In your executor:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/jycfalcon/roblox-fishing-hub/main/battle_isle_loader.lua"))()
```

A login window opens. Paste the key you were given and press Enter; the farm panel then opens by itself.

## Keys
- One key works for one player at a time. If someone else is using it you will see "key is in use by another player".
- A key frees up about 3 minutes after the panel is closed.
- The key is tied to the Roblox account that uses it: the loader sends your Roblox name and user ID to the key server.

## Notes
- The script keeps its files in a `bifarm` folder in your executor's workspace.
- `fishing_hub.lua` in this repo is an older, separate script and is not part of this.
- Using scripts in Roblox can get an account banned. That risk is yours.
