-- Advanced crafting/routing manager with advanced search options, per row cycle support and custom names/colors.

local CONFIG_FILE = "route.cfg"
local MAX_LOG_ENTRIES = 100

local cfg = {
    interval = 1,
    scale = 1,
    paused = false,
    rows = {},
    peripherals = {},
    customItemNames = {},
    log = {},
}

if fs.exists(CONFIG_FILE) then
    local file = fs.open(CONFIG_FILE, "r")
    if file then
        local contents = file.readAll()
        file.close()

        local ok, saved = pcall(textutils.unserialise, contents)
        if ok and type(saved) == "table" then
            if type(saved.rows) == "table" then cfg.rows = saved.rows end
            if type(saved.peripherals) == "table" then cfg.peripherals = saved.peripherals end
            if type(saved.customItemNames) == "table" then cfg.customItemNames = saved.customItemNames end
            if type(saved.log) == "table" then cfg.log = saved.log end
            if saved.interval then cfg.interval = tonumber(saved.interval) or 1 end
            if saved.scale then cfg.scale = tonumber(saved.scale) or 1 end
            if saved.paused ~= nil then cfg.paused = (saved.paused == true) end
        end
    end
end

cfg.interval = math.max(0.1, tonumber(cfg.interval) or 1)
cfg.scale = math.max(0.5, math.min(5, tonumber(cfg.scale) or 1))
cfg.peripherals = type(cfg.peripherals) == "table" and cfg.peripherals or {}
cfg.customItemNames = type(cfg.customItemNames) == "table" and cfg.customItemNames or {}
cfg.log = type(cfg.log) == "table" and cfg.log or {}

local function newRow()
    return {
        name = "Transfer " .. (#cfg.rows + 1),
        enabled = true,
        interval = 1.0,
        inputs = {},
        outputs = {},
        links = {},
    }
end

if #cfg.rows == 0 then
    cfg.rows[1] = newRow()
end

for _, row in ipairs(cfg.rows) do
    row.name = row.name or "Transfer"
    row.enabled = row.enabled ~= false
    row.interval = math.max(0.1, tonumber(row.interval) or cfg.interval or 1.0)
    row.inputs = type(row.inputs) == "table" and row.inputs or {}
    row.outputs = type(row.outputs) == "table" and row.outputs or {}
    row.links = type(row.links) == "table" and row.links or {}

    for _, input in ipairs(row.inputs) do
        input.name = input.name or ""
        input.slotsText = input.slotsText or tostring(input.slot or 0)
        input.count = tonumber(input.count) or 64
        input.filterKey = input.filterKey or nil
        input.filterName = input.filterName or nil
    end

    for _, output in ipairs(row.outputs) do
        output.name = output.name or ""
        output.filterKey = output.filterKey or nil
        output.filterName = output.filterName or nil
    end

    for _, link in ipairs(row.links) do
        link.outSlotsText = link.outSlotsText or tostring(link.outSlot or 0)
    end
end

local function saveConfig()
    local file = fs.open(CONFIG_FILE, "w")
    if file then
        file.write(textutils.serialize(cfg))
        file.close()
    end
end

local function logEvent(kind, message)
    table.insert(cfg.log, 1, {
        time = os.date("%H:%M:%S"),
        kind = tostring(kind),
        message = tostring(message),
    })

    while #cfg.log > MAX_LOG_ENTRIES do
        table.remove(cfg.log)
    end

    saveConfig()
end

local monitor = peripheral.find("monitor")
local screen = monitor or term.current()

if monitor then
    pcall(monitor.setTextScale, cfg.scale)
end

local page = "overview"
local activeRow = 1
local selected = nil
local addSide = "inputs"

local peripheralSearch = ""
local itemSearch = ""
local filterSearch = ""
local inspectedPeripheral = nil
local inspectedItemKey = nil

-- State for picking item filters
local filterTargetSide = nil
local filterTargetIndex = nil

local offsets = {
    overview = 0,
    inputs = 0,
    outputs = 0,
    picker = 0,
    peripherals = 0,
    items = 0,
    log = 0,
    filterPicker = 0,
}

local running = true
local lastMoved = 0
local lastError = ""
local buttons = {}
local itemResults = {}
local filterPickerResults = {}
local movedByRow = {}
local lastRowExecTime = {}
local lastDiagnosticWarning = ""

local colorOptions = {
    {"white", colors.white},
    {"orange", colors.orange},
    {"magenta", colors.magenta},
    {"lightBlue", colors.lightBlue},
    {"yellow", colors.yellow},
    {"lime", colors.lime},
    {"pink", colors.pink},
    {"gray", colors.gray},
    {"lightGray", colors.lightGray},
    {"cyan", colors.cyan},
    {"purple", colors.purple},
    {"blue", colors.blue},
    {"brown", colors.brown},
    {"green", colors.green},
    {"red", colors.red},
    {"black", colors.black},
}

local function currentRow()
    return cfg.rows[activeRow]
end

local function getPeripheralSettings(name)
    cfg.peripherals[name] = cfg.peripherals[name] or {}
    return cfg.peripherals[name]
end

local function peripheralLabel(name)
    local settings = cfg.peripherals[name]
    if settings and type(settings.customName) == "string" and settings.customName ~= "" then
        return settings.customName
    end
    return name
end

local function peripheralColor(name)
    local settings = cfg.peripherals[name]
    if settings then
        for _, option in ipairs(colorOptions) do
            if settings.color == option[2] then
                return option[2]
            end
        end
    end
    return colors.gray
end

local function isInventory(name)
    if type(name) ~= "string" or not peripheral.isPresent(name) then
        return false
    end
    local m = {}
    for _, method in ipairs(peripheral.getMethods(name) or {}) do
        m[method] = true
    end
    return (m.list and (m.pushItems or m.pullItems)) or (m.tanks and (m.pushFluid or m.pullFluid))
end

-- Generates a unique, reproducible identity key for item variants based on damage, nbt, and tags
local function getItemIdentityKey(name, detail)
    local base = tostring(name or "unknown")
    local damage = (detail and detail.damage) and tostring(detail.damage) or "0"
    local nbt = (detail and detail.nbt) and tostring(detail.nbt) or ""
    return base .. "#D" .. damage .. "#N" .. nbt
end

local function parseSlots(value)
    local text = tostring(value or ""):gsub("%s+", "")

    if text == "" or text == "0" then
        return {any = true, set = {}, list = {}}
    end

    if text:sub(1, 1) == "," or text:sub(-1) == "," or text:find(",,", 1, true) then
        return nil, "Empty slot in list."
    end

    local set = {}
    local list = {}

    for part in text:gmatch("[^,]+") do
        local first, last = part:match("^(%d+)%-(%d+)$")

        if first then
            first = tonumber(first)
            last = tonumber(last)
        elseif part:match("^%d+$") then
            first = tonumber(part)
            last = first
        else
            return nil, "Use 0, 10, 1,2,3 or 1-5,10."
        end

        if first < 1 or last < first or last - first > 4096 then
            return nil, "Invalid slot range."
        end

        for slot = first, last do
            if not set[slot] then
                set[slot] = true
                list[#list + 1] = slot
            end
        end
    end

    table.sort(list)
    return {any = false, set = set, list = list}
end

local function inputSlotText(input)
    return input.slotsText or tostring(input.slot or 0)
end

local function drawText(x, y, value, foreground, maxWidth)
    local width, height = screen.getSize()
    if x < 1 or x > width or y < 1 or y > height then return end

    screen.setCursorPos(x, y)
    screen.setBackgroundColor(colors.black)
    screen.setTextColor(foreground or colors.white)

    local available = math.min(maxWidth or width, width - x + 1)
    screen.write(tostring(value):sub(1, available))
end

local function addButton(x, y, width, label, action, background)
    local screenWidth, screenHeight = screen.getSize()
    width = math.min(width, screenWidth - x + 1)

    if x < 1 or width < 1 or y < 1 or y > screenHeight then return end

    local bg = background or colors.gray
    local bright = bg == colors.white
        or bg == colors.yellow
        or bg == colors.lime
        or bg == colors.lightGray
        or bg == colors.lightBlue
        or bg == colors.pink

    screen.setCursorPos(x, y)
    screen.setBackgroundColor(bg)
    screen.setTextColor(bright and colors.black or colors.white)
    screen.write((tostring(label) .. string.rep(" ", width)):sub(1, width))

    buttons[#buttons + 1] = {
        x = x,
        y = y,
        width = width,
        action = action,
    }
end

local function editText(title, initialValue, callback)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)

    print(title)
    print("Type a value and press Enter.")

    callback(read(nil, nil, nil, tostring(initialValue or "")))
    saveConfig()
end

local function editSlots(title, initialValue, callback)
    editText(title, initialValue, function(value)
        local parsed, err = parseSlots(value)
        if parsed then
            callback(value:gsub("%s+", ""))
            lastError = ""
        else
            lastError = err
            logEvent("ERROR", err)
        end
    end)
end

local function drawSlider(x, y, height, total, visible, key)
    if height < 1 then return end

    local maximum = math.max(0, total - visible)
    offsets[key] = math.max(0, math.min(maximum, offsets[key] or 0))

    local thumb = maximum == 0 and 0
        or math.floor(offsets[key] / maximum * (height - 1) + 0.5)

    for line = 0, height - 1 do
        local selectedLine = line
        addButton(x, y + line, 1, line == thumb and "#" or "|", function()
            offsets[key] = maximum == 0 and 0
                or math.floor(selectedLine / math.max(1, height - 1) * maximum + 0.5)
        end, line == thumb and colors.green or colors.gray)
    end
end

local function findInventories()
    local result = {}
    for _, name in ipairs(peripheral.getNames()) do
        local searchable = (peripheralLabel(name) .. " " .. name):lower()
        if isInventory(name) and searchable:find(peripheralSearch:lower(), 1, true) then
            result[#result + 1] = name
        end
    end

    table.sort(result, function(a, b)
        local aLabel = peripheralLabel(a):lower()
        local bLabel = peripheralLabel(b):lower()
        if aLabel == bLabel then return a < b end
        return aLabel < bLabel
    end)

    return result
end

-- Comprehensive item and variant scanner with numbering (Item #1, Item #2)
local function scanItems()
    itemResults = {}
    local targets = {}

    if inspectedPeripheral then
        targets[1] = inspectedPeripheral
    else
        for _, name in ipairs(peripheral.getNames()) do
            if isInventory(name) then targets[#targets + 1] = name end
        end
    end

    -- Map to keep track of variant index numbers per base item name
    local baseVariantCounter = {}
    local variantIndexMap = {}

    for _, name in ipairs(targets) do
        if isInventory(name) then
            local ok, contents = pcall(peripheral.call, name, "list")
            if ok and type(contents) == "table" then
                for slot, stack in pairs(contents) do
                    local itemName = tostring(stack.name or "unknown")
                    local displayName = itemName

                    local detailOK, detail = pcall(peripheral.call, name, "getItemDetail", slot)
                    if detailOK and type(detail) == "table" then
                        displayName = detail.displayName or itemName
                    else
                        detail = {}
                    end

                    local identityKey = getItemIdentityKey(itemName, detail)
                    if not variantIndexMap[identityKey] then
                        baseVariantCounter[itemName] = (baseVariantCounter[itemName] or 0) + 1
                        variantIndexMap[identityKey] = baseVariantCounter[itemName]
                    end

                    local variantNum = variantIndexMap[identityKey]
                    local variantTitle = displayName .. " #" .. variantNum
                    if cfg.customItemNames[identityKey] and cfg.customItemNames[identityKey] ~= "" then
                        variantTitle = cfg.customItemNames[identityKey] .. " (" .. displayName .. " #" .. variantNum .. ")"
                    end

                    local searchable = (variantTitle .. " " .. itemName .. " " .. tostring(slot)):lower()
                    if searchable:find(itemSearch:lower(), 1, true) then
                        itemResults[#itemResults + 1] = {
                            peripheral = name,
                            slot = slot,
                            itemName = itemName,
                            displayName = variantTitle,
                            identityKey = identityKey,
                            count = stack.count or 0,
                            isFluid = false,
                        }
                    end
                end
            end

            -- Fluid scanning
            local tankOk, tanks = pcall(peripheral.call, name, "tanks")
            if tankOk and type(tanks) == "table" then
                for tankIdx, tank in pairs(tanks) do
                    if tank and tank.amount and tank.amount > 0 then
                        local fName = tostring(tank.name or "fluid")
                        local identityKey = "fluid:" .. fName
                        local displayTitle = fName .. " (Fluid)"
                        if cfg.customItemNames[identityKey] and cfg.customItemNames[identityKey] ~= "" then
                            displayTitle = cfg.customItemNames[identityKey] .. " (Fluid: " .. fName .. ")"
                        end

                        local searchable = (displayTitle .. " " .. fName .. " " .. tostring(tankIdx)):lower()
                        if searchable:find(itemSearch:lower(), 1, true) then
                            itemResults[#itemResults + 1] = {
                                peripheral = name,
                                slot = tankIdx,
                                itemName = fName,
                                displayName = displayTitle,
                                identityKey = identityKey,
                                count = tank.amount or 0,
                                isFluid = true,
                            }
                        end
                    end
                end
            end
        end
    end

    table.sort(itemResults, function(a, b)
        local aLabel = peripheralLabel(a.peripheral):lower()
        local bLabel = peripheralLabel(b.peripheral):lower()
        if aLabel ~= bLabel then return aLabel < bLabel end
        if a.displayName ~= b.displayName then return a.displayName < b.displayName end
        return a.slot < b.slot
    end)
end

local function scanForFilterPicker()
    filterPickerResults = {}
    local seen = {}
    local baseVariantCounter = {}
    local variantIndexMap = {}

    for _, name in ipairs(peripheral.getNames()) do
        if isInventory(name) then
            local ok, contents = pcall(peripheral.call, name, "list")
            if ok and type(contents) == "table" then
                for slot, stack in pairs(contents) do
                    local itemName = tostring(stack.name or "unknown")
                    local displayName = itemName
                    local detailOK, detail = pcall(peripheral.call, name, "getItemDetail", slot)
                    if detailOK and type(detail) == "table" then
                        displayName = detail.displayName or itemName
                    else
                        detail = {}
                    end

                    local identityKey = getItemIdentityKey(itemName, detail)
                    if not variantIndexMap[identityKey] then
                        baseVariantCounter[itemName] = (baseVariantCounter[itemName] or 0) + 1
                        variantIndexMap[identityKey] = baseVariantCounter[itemName]
                    end

                    if not seen[identityKey] then
                        seen[identityKey] = true
                        local variantNum = variantIndexMap[identityKey]
                        local title = displayName .. " #" .. variantNum
                        if cfg.customItemNames[identityKey] and cfg.customItemNames[identityKey] ~= "" then
                            title = cfg.customItemNames[identityKey] .. " (" .. displayName .. " #" .. variantNum .. ")"
                        end

                        if (title .. " " .. itemName):lower():find(filterSearch:lower(), 1, true) then
                            filterPickerResults[#filterPickerResults + 1] = {
                                identityKey = identityKey,
                                name = title,
                                rawName = itemName,
                            }
                        end
                    end
                end
            end
        end
    end

    table.sort(filterPickerResults, function(a, b)
        return a.name < b.name
    end)
end

local function addPeripheralToRow(side, name)
    if not isInventory(name) then
        lastError = "Peripheral unreachable or invalid."
        logEvent("ERROR", "Cannot add " .. tostring(name) .. ": not an inventory.")
        return false
    end

    local entry = {name = name}
    if side == "inputs" then
        entry.slotsText = "0"
        entry.count = 64
        entry.filterKey = nil
        entry.filterName = nil
    else
        entry.filterKey = nil
        entry.filterName = nil
    end

    local entries = currentRow()[side]
    entries[#entries + 1] = entry

    lastError = ""
    saveConfig()
    logEvent("INFO", "Added " .. side .. ": " .. peripheralLabel(name))
    return true
end

local function removeSelectedPeripheral()
    if not selected then
        lastError = "Select an input or output name first."
        return
    end

    local route = currentRow()
    local side = selected.side
    local index = selected.index

    if not route[side] or not route[side][index] then
        selected = nil
        return
    end

    local removedName = route[side][index].name
    table.remove(route[side], index)

    local linkKey = side == "inputs" and "i" or "o"
    for i = #route.links, 1, -1 do
        local link = route.links[i]
        if link[linkKey] == index then
            table.remove(route.links, i)
        elseif link[linkKey] > index then
            link[linkKey] = link[linkKey] - 1
        end
    end

    selected = nil
    saveConfig()
    logEvent("INFO", "Removed " .. side .. ": " .. peripheralLabel(removedName))
end

local function deleteRow()
    if #cfg.rows <= 1 then
        lastError = "Keep at least one row."
        return
    end

    local removedName = currentRow().name
    table.remove(cfg.rows, activeRow)
    activeRow = math.min(activeRow, #cfg.rows)
    selected = nil
    page = "overview"
    saveConfig()
    logEvent("INFO", "Deleted route: " .. removedName)
end

local function chooseEndpoint(side, index)
    if selected and selected.side ~= side then
        local inputIndex = side == "inputs" and index or selected.index
        local outputIndex = side == "outputs" and index or selected.index
        local found = nil

        for i, link in ipairs(currentRow().links) do
            if link.i == inputIndex and link.o == outputIndex then
                found = i
                break
            end
        end

        if found then
            table.remove(currentRow().links, found)
            logEvent("INFO", "Removed link: IN " .. inputIndex .. " <-> OUT " .. outputIndex)
        else
            currentRow().links[#currentRow().links + 1] = {
                i = inputIndex,
                o = outputIndex,
                outSlotsText = "0",
            }
            logEvent("INFO", "Linked: IN " .. inputIndex .. " -> OUT " .. outputIndex)
        end

        selected = nil
        saveConfig()
    elseif selected and selected.side == side and selected.index == index then
        selected = nil
    else
        selected = {side = side, index = index}
    end
end

local function drawHeader()
    local width = screen.getSize()

    drawText(1, 1, "ROUTE MANAGER", colors.lime, width - 12)

    local pauseLabel = cfg.paused and "[RESUME]" or "[PAUSE]"
    local pauseBg = cfg.paused and colors.red or colors.green
    addButton(width - 9, 1, 10, pauseLabel, function()
        cfg.paused = not cfg.paused
        saveConfig()
        logEvent("INFO", cfg.paused and "System PAUSED." or "System RESUMED.")
    end, pauseBg)

    addButton(1, 3, 8, "ROUTES", function()
        page = "overview"
        selected = nil
    end, page == "overview" and colors.blue or colors.gray)

    addButton(10, 3, 12, "PERIPHERALS", function()
        page = "peripherals"
        scanItems()
    end, page == "peripherals" and colors.blue or colors.gray)

    addButton(23, 3, 6, "LOG", function()
        page = "log"
    end, page == "log" and colors.blue or colors.gray)

    addButton(30, 3, 10, "SETTINGS", function()
        page = "settings"
    end, page == "settings" and colors.blue or colors.gray)
end

local function drawOverview()
    local width, height = screen.getSize()
    local visible = math.max(1, math.floor((height - 10) / 3))

    drawText(1, 6, "ALL ROUTES / Click row to open configuration", colors.lime)
    drawSlider(width, 7, height - 10, #cfg.rows, visible, "overview")

    for position = 1, visible do
        local index = position + offsets.overview
        local route = cfg.rows[index]

        if route then
            local y = 7 + (position - 1) * 3

            addButton(1, y, width - 2, index .. ". " .. route.name, function()
                activeRow = index
                selected = nil
                offsets.inputs = 0
                offsets.outputs = 0
                page = "details"
            end, route.enabled and colors.green or colors.gray)

            drawText(
                1,
                y + 1,
                (route.enabled and "ACTIVE" or "DISABLED")
                    .. " | " .. (route.interval or 1.0) .. "s interval"
                    .. " | " .. #route.inputs .. " In | " .. #route.outputs .. " Out"
                    .. " | " .. #route.links .. " Links"
                    .. " | Cycle moved: " .. (movedByRow[index] or 0),
                colors.lightGray,
                width - 2
            )
        end
    end

    addButton(1, height - 2, 12, "+ NEW ROUTE", function()
        cfg.rows[#cfg.rows + 1] = newRow()
        saveConfig()
        logEvent("INFO", "Created route: " .. cfg.rows[#cfg.rows].name)
    end, colors.green)
end

local function drawDetails()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 10
    local visibleInputs = math.max(1, math.floor(capacity / 4))

    addButton(1, 4, half - 14, currentRow().name, function()
        editText("Route Name", currentRow().name, function(value)
            if value ~= "" then
                currentRow().name = value
                logEvent("INFO", "Renamed route to " .. value)
            end
        end)
    end)

    addButton(half - 12, 4, 12, "TIME: " .. (currentRow().interval or 1.0) .. "s", function()
        editText("Route interval in seconds", currentRow().interval or 1.0, function(value)
            local n = tonumber(value)
            if n and n >= 0.1 then
                currentRow().interval = n
                saveConfig()
                logEvent("INFO", "Set route " .. currentRow().name .. " interval to " .. n .. "s")
            else
                lastError = "Interval must be >= 0.1s"
            end
        end)
    end, colors.cyan)

    addButton(half + 1, 4, 12,
        currentRow().enabled and "ROUTE ON" or "ROUTE OFF", function()
            currentRow().enabled = not currentRow().enabled
            saveConfig()
            logEvent("INFO", "Route " .. currentRow().name .. (currentRow().enabled and " enabled." or " disabled."))
        end, currentRow().enabled and colors.green or colors.gray)

    drawText(1, 6, "INPUTS (Source)", colors.lime, half - 2)
    drawText(half + 1, 6, "OUTPUTS (Destination)", colors.orange, width - half - 2)

    drawSlider(half - 1, 7, capacity, #currentRow().inputs, visibleInputs, "inputs")

    for position = 1, visibleInputs do
        local index = position + offsets.inputs
        local input = currentRow().inputs[index]

        if input then
            local y = 7 + (position - 1) * 4
            local highlighted = selected and selected.side == "inputs" and selected.index == index

            addButton(1, y, half - 3,
                index .. ". " .. peripheralLabel(input.name),
                function() chooseEndpoint("inputs", index) end,
                highlighted and colors.yellow or peripheralColor(input.name))

            addButton(1, y + 1, half - 3,
                "SLOTS: [" .. inputSlotText(input) .. "]",
                function()
                    editSlots("Input source slots: 0 for all, or 1,2,3 or 1-5",
                        inputSlotText(input), function(value)
                            input.slotsText = value
                            logEvent("INFO", "Slots for " .. peripheralLabel(input.name) .. " = " .. value)
                        end)
                end)

            addButton(1, y + 2, half - 3,
                "LIMIT: " .. (input.count or 64),
                function()
                    editText("Items limit per cycle", input.count or 64, function(value)
                        local n = tonumber(value)
                        if n and n >= 1 then
                            input.count = math.floor(n)
                        else
                            lastError = "Limit must be at least 1."
                        end
                    end)
                end)

            local filterLabel = input.filterName and ("FILTER: " .. input.filterName) or "FILTER: [All Items]"
            addButton(1, y + 3, half - 3, filterLabel, function()
                filterTargetSide = "inputs"
                filterTargetIndex = index
                filterSearch = ""
                offsets.filterPicker = 0
                scanForFilterPicker()
                page = "filterPicker"
            end, input.filterKey and colors.magenta or colors.gray)
        end
    end

    local lines = {}
    for outputIndex, output in ipairs(currentRow().outputs) do
        local oi = outputIndex
        lines[#lines + 1] = {
            label = oi .. ". " .. peripheralLabel(output.name),
            color = peripheralColor(output.name),
            outputIndex = oi,
            action = function() chooseEndpoint("outputs", oi) end,
        }

        local fText = output.filterName and ("  FILTER: " .. output.filterName) or "  FILTER: [All Items]"
        lines[#lines + 1] = {
            label = fText,
            color = output.filterKey and colors.magenta or colors.gray,
            action = function()
                filterTargetSide = "outputs"
                filterTargetIndex = oi
                filterSearch = ""
                offsets.filterPicker = 0
                scanForFilterPicker()
                page = "filterPicker"
            end,
        }

        local count = 0
        for _, link in ipairs(currentRow().links) do
            local input = currentRow().inputs[link.i]
            if link.o == oi and input then
                count = count + 1
                local thisLink = link
                lines[#lines + 1] = {
                    label = "  <- IN " .. link.i .. " [" .. inputSlotText(input) .. "] -> TO SLOT [" .. link.outSlotsText .. "]",
                    color = colors.blue,
                    action = function()
                        editSlots("Destination slot (0 for any):",
                            thisLink.outSlotsText, function(value)
                                thisLink.outSlotsText = value
                                logEvent("INFO", "Dest slot set to " .. value)
                            end)
                    end,
                }
            end
        end

        if count == 0 then
            lines[#lines + 1] = {label = "  (No input linked to this output)"}
        end
    end

    drawSlider(width, 7, capacity, #lines, capacity, "outputs")

    for position = 1, capacity do
        local line = lines[position + offsets.outputs]
        if line then
            if line.action then
                local highlighted = line.outputIndex and selected and selected.side == "outputs" and selected.index == line.outputIndex
                addButton(half + 1, 6 + position, width - half - 2, line.label, line.action,
                    highlighted and colors.yellow or line.color)
            else
                drawText(half + 1, 6 + position, line.label, colors.lightGray, width - half - 2)
            end
        end
    end

    addButton(1, height - 2, 9, "+ INPUT", function()
        addSide = "inputs"
        page = "picker"
        offsets.picker = 0
    end, colors.green)

    addButton(11, height - 2, 10, "+ OUTPUT", function()
        addSide = "outputs"
        page = "picker"
        offsets.picker = 0
    end, colors.orange)

    addButton(22, height - 2, 11, "DELETE ROW", deleteRow, colors.red)
    addButton(34, height - 2, 8, "REMOVE", removeSelectedPeripheral, colors.red)
    addButton(43, height - 2, 9, "ALL ROWS", function()
        selected = nil
        page = "overview"
    end)
end

local function drawPicker()
    local width, height = screen.getSize()
    local visible = math.max(1, height - 11)
    local inventories = findInventories()

    drawText(1, 6, "ADD TO " .. addSide:upper() .. ": Click peripheral", colors.lime)

    addButton(1, 7, 8, "CANCEL", function() page = "details" end, colors.red)
    addButton(10, 7, width - 11, "SEARCH: " .. (peripheralSearch == "" and "(all)" or peripheralSearch), function()
        editText("Filter peripherals", peripheralSearch, function(value)
            peripheralSearch = value
            offsets.picker = 0
        end)
    end)

    drawSlider(width, 8, visible, #inventories, visible, "picker")

    for position = 1, visible do
        local name = inventories[position + offsets.picker]
        if name then
            addButton(1, 7 + position, width - 2,
                peripheralLabel(name) .. "  [" .. name .. "]",
                function()
                    if addPeripheralToRow(addSide, name) then
                        page = "details"
                    end
                end, peripheralColor(name))
        end
    end

    if #inventories == 0 then
        drawText(1, 9, "No reachable inventory or tank peripherals found.", colors.orange)
    end
end

-- Filter Selection Screen
local function drawFilterPicker()
    local width, height = screen.getSize()
    local visible = math.max(1, height - 11)

    drawText(1, 6, "SELECT ITEM FILTER (" .. tostring(filterTargetSide):upper() .. ")", colors.lime)

    addButton(1, 7, 8, "CANCEL", function() page = "details" end, colors.red)
    addButton(10, 7, 10, "[CLEAR]", function()
        if filterTargetSide and filterTargetIndex then
            local entry = currentRow()[filterTargetSide][filterTargetIndex]
            if entry then
                entry.filterKey = nil
                entry.filterName = nil
                saveConfig()
            end
        end
        page = "details"
    end, colors.orange)

    addButton(21, 7, width - 22, "SEARCH: " .. (filterSearch == "" and "(all)" or filterSearch), function()
        editText("Search filter items", filterSearch, function(val)
            filterSearch = val
            offsets.filterPicker = 0
            scanForFilterPicker()
        end)
    end)

    drawSlider(width, 8, visible, #filterPickerResults, visible, "filterPicker")

    for position = 1, visible do
        local item = filterPickerResults[position + offsets.filterPicker]
        if item then
            addButton(1, 7 + position, width - 2, item.name, function()
                if filterTargetSide and filterTargetIndex then
                    local entry = currentRow()[filterTargetSide][filterTargetIndex]
                    if entry then
                        entry.filterKey = item.identityKey
                        entry.filterName = item.name
                        saveConfig()
                    end
                end
                page = "details"
            end, colors.gray)
        end
    end

    if #filterPickerResults == 0 then
        drawText(1, 9, "No items found across network inventories.", colors.orange)
    end
end

local function drawPeripherals()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 13
    local visibleItems = math.max(1, math.floor(capacity / 2))

    addButton(1, 6, half - 2, "FILTER PERIPHERAL: " .. peripheralSearch, function()
        editText("Filter peripheral", peripheralSearch, function(val)
            peripheralSearch = val
            offsets.peripherals = 0
        end)
    end)

    addButton(half + 1, 6, width - half - 2, "SEARCH ITEM: " .. itemSearch, function()
        editText("Item name or variant", itemSearch, function(val)
            itemSearch = val
            offsets.items = 0
            scanItems()
        end)
    end)

    addButton(1, 7, half - 2, "ALL INVENTORIES", function()
        inspectedPeripheral = nil
        offsets.items = 0
        scanItems()
    end, inspectedPeripheral == nil and colors.green or colors.gray)

    drawText(half + 1, 7, inspectedPeripheral and peripheralLabel(inspectedPeripheral) or "SEARCHING ALL INVENTORIES", colors.orange, width - half - 2)

    local inventories = findInventories()
    drawSlider(half - 1, 8, capacity, #inventories, capacity, "peripherals")

    for position = 1, capacity do
        local name = inventories[position + offsets.peripherals]
        if name then
            addButton(1, 7 + position, half - 3, peripheralLabel(name), function()
                inspectedPeripheral = name
                offsets.items = 0
                scanItems()
            end, name == inspectedPeripheral and colors.green or peripheralColor(name))
        end
    end

    drawSlider(width, 8, capacity, #itemResults, visibleItems, "items")

    for position = 1, visibleItems do
        local result = itemResults[position + offsets.items]
        if result then
            local y = 8 + (position - 1) * 2
            local countText = result.isFluid and (result.count .. "mB ") or (result.count .. "x ")
            addButton(half + 1, y, width - half - 2,
                "[" .. result.slot .. "] " .. countText .. result.displayName,
                function()
                    inspectedPeripheral = result.peripheral
                    inspectedItemKey = result.identityKey
                    scanItems()
                end, (inspectedItemKey == result.identityKey) and colors.yellow or peripheralColor(result.peripheral))

            drawText(half + 1, y + 1, "  in " .. peripheralLabel(result.peripheral), colors.lightGray, width - half - 2)
        end
    end

    if #itemResults == 0 then
        drawText(half + 1, 8, "No items match current filter.", colors.lightGray, width - half - 2)
    end

    addButton(1, height - 4, 10, "SET NAME", function()
        if not inspectedPeripheral then
            lastError = "Select a peripheral first."
            return
        end
        editText("Custom display name for " .. inspectedPeripheral, peripheralLabel(inspectedPeripheral), function(val)
            getPeripheralSettings(inspectedPeripheral).customName = val
            logEvent("INFO", "Assigned name: " .. inspectedPeripheral .. " = " .. val)
        end)
    end)

    addButton(12, height - 4, 12, "ITEM NAME", function()
        if not inspectedItemKey then
            lastError = "Click an item in the right list first."
            return
        end
        editText("Custom name for this variant (blank resets):", cfg.customItemNames[inspectedItemKey] or "", function(val)
            if val and val:gsub("%s+", "") ~= "" then
                cfg.customItemNames[inspectedItemKey] = val
            else
                cfg.customItemNames[inspectedItemKey] = nil
            end
            saveConfig()
            scanItems()
        end)
    end, colors.magenta)

    addButton(25, height - 4, 10, "SET COLOR", function()
        if inspectedPeripheral then page = "colors" else lastError = "Select a peripheral first." end
    end)

    addButton(36, height - 4, 9, "REFRESH", scanItems)
end

local function drawColors()
    local width, height = screen.getSize()
    drawText(1, 6, "COLOR FOR " .. peripheralLabel(inspectedPeripheral), colors.lime)

    for index, option in ipairs(colorOptions) do
        local column = (index - 1) % 4
        local line = math.floor((index - 1) / 4)
        local selectedOption = option

        addButton(1 + column * math.floor(width / 4), 8 + line * 2, math.floor(width / 4) - 1, option[1], function()
            getPeripheralSettings(inspectedPeripheral).color = selectedOption[2]
            saveConfig()
            page = "peripherals"
        end, option[2])
    end

    addButton(1, height - 2, 8, "BACK", function() page = "peripherals" end)
end

local function drawLog()
    local width, height = screen.getSize()
    local visible = math.max(1, height - 10)
    local maximum = math.max(0, #cfg.log - visible)

    offsets.log = math.max(0, math.min(maximum, offsets.log or 0))

    drawText(1, 6, "LOG & ACTIVITY (" .. #cfg.log .. " entries)", colors.lime)

    addButton(1, 7, 12, "CLEAR LOG", function()
        cfg.log = {}
        offsets.log = 0
        saveConfig()
    end, colors.red)

    local thumb = maximum == 0 and 0 or math.floor(offsets.log / maximum * math.max(0, visible - 1) + 0.5)

    for line = 0, visible - 1 do
        local selectedLine = line
        addButton(width, 8 + line, 1, line == thumb and "#" or "|", function()
            offsets.log = maximum == 0 and 0 or math.floor(selectedLine / math.max(1, visible - 1) * maximum + 0.5)
        end, line == thumb and colors.green or colors.gray)
    end

    for line = 1, visible do
        local entry = cfg.log[line + offsets.log]
        if entry then
            local color = colors.lightGray
            if entry.kind == "MOVE" then color = colors.lime
            elseif entry.kind == "ERROR" then color = colors.red
            elseif entry.kind == "WARN" then color = colors.orange
            elseif entry.kind == "DIAG" then color = colors.yellow end

            drawText(1, 7 + line, "[" .. entry.time .. "] " .. entry.kind .. ": " .. entry.message, color, width - 2)
        end
    end

    if #cfg.log == 0 then
        drawText(1, 9, "Log is empty. Cycles will log events here.", colors.lightGray)
    end
end

local function drawSettings()
    local _, height = screen.getSize()
    addButton(1, 7, 25, "DEFAULT TIME: " .. cfg.interval .. "s", function()
        editText("Default interval (seconds)", cfg.interval, function(val)
            local n = tonumber(val)
            if n and n >= 0.1 then cfg.interval = n; saveConfig() end
        end)
    end)

    addButton(1, 9, 12, "SCALE -", function()
        cfg.scale = math.max(0.5, cfg.scale - 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    addButton(14, 9, 12, "SCALE +", function()
        cfg.scale = math.min(5, cfg.scale + 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    drawText(1, 12, "Slots notation: 0 (all), or 1,2,3 or 1-5,10", colors.lightGray)
    addButton(1, height - 2, 14, "SAVE & EXIT", function() running = false end)
end

local function draw()
    buttons = {}
    screen.setBackgroundColor(colors.black)
    screen.clear()

    local width, height = screen.getSize()
    if width < 47 or height < 18 then
        drawText(1, 1, "Screen resolution too small.", colors.orange)
        addButton(1, 3, 20, "SCALE 0.5", function()
            cfg.scale = 0.5
            if monitor then pcall(monitor.setTextScale, 0.5) end
            saveConfig()
        end)
        return
    end

    drawHeader()

    if page == "overview" then drawOverview()
    elseif page == "details" then drawDetails()
    elseif page == "picker" then drawPicker()
    elseif page == "filterPicker" then drawFilterPicker()
    elseif page == "peripherals" then drawPeripherals()
    elseif page == "colors" then drawColors()
    elseif page == "log" then drawLog()
    elseif page == "settings" then drawSettings() end

    local footer = lastError
    if footer == "" then
        footer = (cfg.paused and "STATUS: PAUSED" or "STATUS: RUNNING") .. " | Last cycle moved: " .. lastMoved
    end
    drawText(1, height, footer, lastError ~= "" and colors.orange or (cfg.paused and colors.red or colors.lime))
end

-- Guaranteed transfer function without explicit nil parameters
local function transferItems(inputName, outputName, fromSlot, count, toSlot)
    local pushed = 0
    local pushOK = false

    if toSlot then
        pushOK, pushed = pcall(peripheral.call, inputName, "pushItems", outputName, fromSlot, count, toSlot)
    else
        pushOK, pushed = pcall(peripheral.call, inputName, "pushItems", outputName, fromSlot, count)
    end

    if pushOK and tonumber(pushed) and tonumber(pushed) > 0 then
        return tonumber(pushed), nil
    end

    local pulled = 0
    local pullOK = false

    if toSlot then
        pullOK, pulled = pcall(peripheral.call, outputName, "pullItems", inputName, fromSlot, count, toSlot)
    else
        pullOK, pulled = pcall(peripheral.call, outputName, "pullItems", inputName, fromSlot, count)
    end

    if pullOK and tonumber(pulled) and tonumber(pulled) > 0 then
        return tonumber(pulled), nil
    end

    local err = "push: " .. tostring(pushed) .. " | pull: " .. tostring(pulled)
    return 0, err
end

local function transferFluids(inputName, outputName, limit, fluidName)
    local pushOK, pushed = pcall(peripheral.call, inputName, "pushFluid", outputName, limit, fluidName)
    if pushOK and tonumber(pushed) and tonumber(pushed) > 0 then
        return tonumber(pushed)
    end

    local pullOK, pulled = pcall(peripheral.call, outputName, "pullFluid", inputName, limit, fluidName)
    if pullOK and tonumber(pulled) and tonumber(pulled) > 0 then
        return tonumber(pulled)
    end

    return 0
end

local function transferCycle()
    lastMoved = 0
    movedByRow = {}

    if cfg.paused then return end

    local now = os.epoch("utc") / 1000

    for rowIndex, route in ipairs(cfg.rows) do
        movedByRow[rowIndex] = 0

        -- Check per-row cycle interval timer
        local rowInterval = math.max(0.1, tonumber(route.interval) or cfg.interval or 1.0)
        local lastTime = lastRowExecTime[rowIndex] or 0

        if route.enabled and (now - lastTime >= rowInterval) then
            lastRowExecTime[rowIndex] = now

            if #route.inputs > 0 and #route.outputs > 0 and #route.links == 0 then
                local warning = "Route " .. route.name .. " has inputs & outputs, but no LINK."
                if lastDiagnosticWarning ~= warning then
                    logEvent("WARN", warning)
                    lastDiagnosticWarning = warning
                end
            end

            for inputIndex, input in ipairs(route.inputs) do
                local sourceSelection, sourceError = parseSlots(inputSlotText(input))

                if not sourceSelection then
                    lastError = "Source slots error: " .. tostring(sourceError)
                elseif not peripheral.isPresent(input.name) then
                    lastError = "Missing input: " .. peripheralLabel(input.name)
                else
                    local remaining = math.max(1, math.floor(tonumber(input.count) or 64))

                    -- 1. ITEM TRANSFER EXECUTION
                    local listOK, contents = pcall(peripheral.call, input.name, "list")
                    if listOK and type(contents) == "table" then
                        local validSourceSlots = {}

                        local function slotMatchesFilter(slotNumber, stack)
                            if not input.filterKey then return true end
                            local detailOK, detail = pcall(peripheral.call, input.name, "getItemDetail", slotNumber)
                            local key = getItemIdentityKey(stack.name, detailOK and detail or nil)
                            return key == input.filterKey
                        end

                        if sourceSelection.any then
                            for slot, stack in pairs(contents) do
                                if stack and (tonumber(stack.count) or 0) > 0 then
                                    if slotMatchesFilter(slot, stack) then
                                        validSourceSlots[#validSourceSlots + 1] = slot
                                    end
                                end
                            end
                        else
                            for _, slot in ipairs(sourceSelection.list) do
                                local stack = contents[slot]
                                if stack and (tonumber(stack.count) or 0) > 0 then
                                    if slotMatchesFilter(slot, stack) then
                                        validSourceSlots[#validSourceSlots + 1] = slot
                                    end
                                end
                            end
                        end
                        table.sort(validSourceSlots)

                        for _, link in ipairs(route.links) do
                            if link.i == inputIndex and remaining > 0 then
                                local output = route.outputs[link.o]
                                local destSelection, destError = parseSlots(link.outSlotsText or "0")

                                if not destSelection then
                                    lastError = "Dest slots error: " .. tostring(destError)
                                elseif not output or not peripheral.isPresent(output.name) then
                                    lastError = "Missing output"
                                elseif output.name == input.name then
                                    lastError = "Source & destination are identical"
                                else
                                    local targets = destSelection.any and { false } or destSelection.list

                                    for _, sourceSlot in ipairs(validSourceSlots) do
                                        if remaining <= 0 then break end

                                        -- Check output filter restriction
                                        local canTransferToOutput = true
                                        if output.filterKey then
                                            local stack = contents[sourceSlot]
                                            local detailOK, detail = pcall(peripheral.call, input.name, "getItemDetail", sourceSlot)
                                            local itemKey = getItemIdentityKey(stack and stack.name, detailOK and detail or nil)
                                            if itemKey ~= output.filterKey then
                                                canTransferToOutput = false
                                            end
                                        end

                                        if canTransferToOutput then
                                            for _, target in ipairs(targets) do
                                                if remaining <= 0 then break end

                                                local targetSlot = (target ~= false) and target or nil
                                                local amount, failErr = transferItems(
                                                    input.name,
                                                    output.name,
                                                    sourceSlot,
                                                    remaining,
                                                    targetSlot
                                                )

                                                if amount > 0 then
                                                    remaining = remaining - amount
                                                    lastMoved = lastMoved + amount
                                                    movedByRow[rowIndex] = (movedByRow[rowIndex] or 0) + amount
                                                    lastError = ""
                                                    logEvent("MOVE", amount .. "x from " .. peripheralLabel(input.name) .. " (slot " .. sourceSlot .. ") -> " .. peripheralLabel(output.name) .. (targetSlot and (" (slot " .. targetSlot .. ")") or ""))
                                                elseif failErr and not destSelection.any then
                                                    logEvent("DIAG", "Target slot " .. tostring(targetSlot) .. " full/blocked: " .. failErr)
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                    -- 2. FLUID TRANSFER EXECUTION
                    local tankOk, tanks = pcall(peripheral.call, input.name, "tanks")
                    if tankOk and type(tanks) == "table" and remaining > 0 then
                        for tankIdx, fluid in pairs(tanks) do
                            if remaining <= 0 then break end
                            if fluid and fluid.amount and fluid.amount > 0 then
                                if sourceSelection.any or sourceSelection.set[tankIdx] then
                                    for _, link in ipairs(route.links) do
                                        if link.i == inputIndex and remaining > 0 then
                                            local output = route.outputs[link.o]
                                            if output and output.name ~= input.name and peripheral.isPresent(output.name) then
                                                local fluidMoved = transferFluids(
                                                    input.name,
                                                    output.name,
                                                    remaining,
                                                    fluid.name
                                                )

                                                if fluidMoved > 0 then
                                                    remaining = remaining - fluidMoved
                                                    lastMoved = lastMoved + fluidMoved
                                                    movedByRow[rowIndex] = (movedByRow[rowIndex] or 0) + fluidMoved
                                                    lastError = ""
                                                    logEvent("MOVE", fluidMoved .. "mB " .. tostring(fluid.name) .. " -> " .. peripheralLabel(output.name))
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                end
            end
        end
    end
end

local function handleClick(x, y)
    for _, b in ipairs(buttons) do
        if y == b.y and x >= b.x and x < b.x + b.width then
            lastError = ""
            b.action()
            return
        end
    end
end

local function main()
    saveConfig()
    scanItems()
    draw()

    local timer = os.startTimer(0.2)
    local scanTimer = os.startTimer(5)

    while running do
        local event, a, b, c = os.pullEvent()

        if event == "timer" and a == timer then
            transferCycle()
            timer = os.startTimer(0.2)
            draw()

        elseif event == "timer" and a == scanTimer then
            if page == "peripherals" then
                scanItems()
                draw()
            end
            scanTimer = os.startTimer(5)

        elseif event == "monitor_touch" and monitor then
            if a == peripheral.getName(monitor) then
                handleClick(b, c)
                draw()
            end

        elseif event == "mouse_click" and not monitor then
            handleClick(b, c)
            draw()

        elseif event == "mouse_scroll" and not monitor then
            local width = screen.getSize()
            local key
            if page == "overview" then key = "overview"
            elseif page == "picker" then key = "picker"
            elseif page == "filterPicker" then key = "filterPicker"
            elseif page == "details" then key = b <= math.floor(width / 2) and "inputs" or "outputs"
            elseif page == "peripherals" then key = b <= math.floor(width / 2) and "peripherals" or "items"
            elseif page == "log" then key = "log" end

            if key then
                offsets[key] = math.max(0, offsets[key] + a)
                draw()
            end

        elseif event == "peripheral" or event == "peripheral_detach" or event == "monitor_resize" or event == "term_resize" then
            if page == "peripherals" then scanItems() end
            draw()
        end
    end
end

local ok, err = pcall(main)
saveConfig()

screen.setBackgroundColor(colors.black)
screen.setTextColor(colors.white)
screen.clear()
screen.setCursorPos(1, 1)

if ok then
    screen.write("Route manager saved.")
else
    local msg = tostring(err)
    logEvent("ERROR", "Crash: " .. msg)
    screen.write("Stopped: " .. msg)
end
