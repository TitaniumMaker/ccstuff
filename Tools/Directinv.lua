-- Transfers items from left chest to introspection module on a manipulator on right.

local chest = peripheral.wrap("left")
if not chest then
  error("No chest found on the left.")
end
 
local intro = peripheral.wrap("right")
if not intro then
  error("No introspection module found on the right.")
end
 
local inv = intro.getInventory()
if not inv then
  error("Could not get player inventory from introspection module.")
end
 
print("Watching chest... Press Ctrl+T to stop.")
 
while true do
  local chestContents = chest.list()
  local movedAny = false
 
  for chestSlot, stack in pairs(chestContents) do
    if stack and stack.count and stack.count > 0 then
      local remaining = stack.count
 
      while remaining > 0 do
        local moved = inv.pullItems("left", chestSlot, remaining)
        if not moved or moved == 0 then
          break
        end
        remaining = remaining - moved
        movedAny = true
      end
    end
  end
 
  sleep(1)
end
