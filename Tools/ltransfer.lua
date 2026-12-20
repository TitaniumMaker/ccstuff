-- Transfers fluid from right side to left side with: ltransfer.lua [count] [fluidname]

local args = { ... }
local count = tonumber(args[1])
local fluidName = args[2]

if not count or not fluidName then
    print("Usage: transfer <count> <fluidName>")
    return
end

local source = peripheral.wrap("right")
local destination = peripheral.wrap("left")

if not source or not destination then
    print("Could not find a fluid tank on the right or left.")
    return
end

local moved = source.pushFluid("left", count, fluidName)
print("Transferred " .. moved .. " mB of " .. fluidName)
