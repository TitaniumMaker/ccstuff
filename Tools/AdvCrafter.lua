-- Advanced crafting/routing manager with input/output per row, peripheral list with item view and search.

local CONFIG_FILE = "route.cfg"

local cfg = {
    interval = 1,
    scale = 0.5,
    rows = {},
    peripherals = {},
}

if fs.exists(CONFIG_FILE) then
    local file = fs.open(CONFIG_FILE, "r")
    if file then
        local data = file.readAll()
        file.close()

        local ok, saved = pcall(textutils.unserialise, data)
        if ok and type(saved) == "table" and type(saved.rows) == "table" then
            cfg = saved
        end
    end
end

cfg.peripherals = type(cfg.peripherals) == "table" and cfg.peripherals or {}
cfg.interval = math.max(0.1, tonumber(cfg.interval) or 1)
cfg.scale = math.max(0.5, math.min(5, tonumber(cfg.scale) or 1))

local function newRow()
    return {
        name = "Transfer " .. (#cfg.rows + 1),
        enabled = true,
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
    row.inputs = type(row.inputs) == "table" and row.inputs or {}
    row.outputs = type(row.outputs) == "table" and row.outputs or {}
    row.links = type(row.links) == "table" and row.links or {}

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

local monitor = peripheral.find("monitor")
local screen = monitor or term.current()

if monitor then
    pcall(monitor.setText, cfg.)
end

local page = "overview"
local activeRow = 1
local selected = nil
local addSide = "inputs"
local peripheralSearch = ""
local itemSearch = ""
local inspectedPeripheral = nil
local offsets = {
    overview = 0,
    inputs = 0,
    outputs = 0,
    picker = 0,
    peripherals = 0,
    items = 0,
}

local paused = false
local running = true
local lastMoved = 0
local lastError = ""
local buttons = {}
local searchResults = {}
local movedByRow = {}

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

local function getMeta(name)
    cfg.peripherals[name] = cfg.peripherals[name] or {}
    return cfg.peripherals[name]
end

local function peripheralLabel(name)
    local meta = cfg.peripherals[name]
    if meta and type(meta.customName) == "string" and meta.customName ~= "" then
        return meta.customName
    end
    return name
end

local function peripheralColor(name)
    local meta = cfg.peripherals[name]
    if meta then
        for _, choice in ipairs(colorOptions) do
            if meta.color == choice[2] then
                return choice[2]
            end
        end
    end
    return colors.gray
end

local function isInventory(name)
    if type(name) ~= "string" or not peripheral.isPresent(name) then
        return false
    end

    local available = {}
    for _, method in ipairs(peripheral.getMethods(name) or {}) do
        available[method] = true
    end

    return available.list
        and (available.pushItems or available.pullItems)
end

local function parseSlots(value)
    local text = tostring(value or ""):gsub("%s+", "")

    if text == "" or text == "0" then
        return {any = true, set = {}, list = {}}
    end

    if text:sub(1, 1) == ","
        or text:sub(-1) == ","
        or text:find(",,", 1, true) then
        return nil, "Empty slot in list."
    end

    local set, list = {}, {}

    for part in text:gmatch("[^,]+") do
        local first, last = part:match("^(%d+)%-(%d+)$")

        if first then
            first, last = tonumber(first), tonumber(last)
        elseif part:match("^%d+$") then
            first = tonumber(part)
            last = first
        else
            return nil, "Use 0, 10, 1,2,3, or 1-5,10."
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

local function setText(x, y, value, foreground, maxWidth)
    local width, height = screen.getSize()
    if x < 1 or x > width or y < 1 or y > height then
        return
    end

    screen.setCursorPos(x, y)
    screen.setBackgroundColor(colors.black)
    screen.setTextColor(foreground or colors.white)
    screen.write(tostring(value):sub(
        1, math.min(maxWidth or width, width - x + 1)
    ))
end

local function addButton(x, y, width, label, action, background)
    local screenWidth, screenHeight = screen.getSize()
    width = math.min(width, screenWidth - x + 1)

    if x < 1 or width < 1 or y < 1 or y > screenHeight then
        return
    end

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
    screen.write((label .. string.rep(" ", width)):sub(1, width))

    buttons[#buttons + 1] = {
        x = x,
        y = y,
        width = width,
        action = action,
    }
end

local function editText(title, initial, callback)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)

    print(title)
    print("Type a value and press Enter.")

    callback(read(nil, nil, nil, tostring(initial or "")))
    saveConfig()
end

local function editSlots(title, initial, callback)
    editText(title, initial, function(value)
        local parsed, err = parseSlots(value)
        if not parsed then
            lastError = err
        else
            callback(value:gsub("%s+", ""))
            lastError = ""
        end
    end)
end

local function drawSlider(x, y, height, total, visible, key)
    local maximum = math.max(0, total - visible)
    offsets[key] = math.max(0, math.min(maximum, offsets[key] or 0))

    if height < 1 then
        return
    end

    local thumb = maximum == 0 and 0
        or math.floor(offsets[key] / maximum * (height - 1) + 0.5)

    for line = 0, height - 1 do
        local selectedLine = line

        addButton(x, y + line, 1, line == thumb and "#" or "|", function()
            offsets[key] = maximum == 0 and 0
                or math.floor(
                    selectedLine / math.max(1, height - 1) * maximum + 0.5
                )
        end, line == thumb and colors.green or colors.gray)
    end
end

local function findInventories()
    local result = {}

    for _, name in ipairs(peripheral.getNames()) do
        if isInventory(name)
            and (peripheralLabel(name) .. " " .. name):lower()
                :find(peripheralSearch:lower(), 1, true) then
            result[#result + 1] = name
        end
    end

    table.sort(result, function(a, b)
        local left = peripheralLabel(a):lower()
        local right = peripheralLabel(b):lower()
        if left == right then
            return a < b
        end
        return left < right
    end)

    return result
end

-- Searches the selected inventory, or all inventories if none is selected.
local function scanItems()
    searchResults = {}

    local targets
    if inspectedPeripheral then
        targets = {inspectedPeripheral}
    else
        targets = {}
        for _, name in ipairs(peripheral.getNames()) do
            if isInventory(name) then
                targets[#targets + 1] = name
            end
        end
    end

    for _, name in ipairs(targets) do
        if isInventory(name) then
            local ok, contents = pcall(peripheral.call, name, "list")

            if ok and type(contents) == "table" then
                for slot, stack in pairs(contents) do
                    local itemName = tostring(stack.name or "unknown")
                    local displayName = itemName

                    local detailOK, detail = pcall(
                        peripheral.call, name, "getItemDetail", slot
                    )
                    if detailOK and type(detail) == "table" then
                        displayName = detail.displayName or itemName
                    end

                    local searchable = (
                        displayName .. " " .. itemName .. " " .. tostring(slot)
                    ):lower()

                    if searchable:find(itemSearch:lower(), 1, true) then
                        searchResults[#searchResults + 1] = {
                            peripheral = name,
                            slot = slot,
                            itemName = itemName,
                            displayName = displayName,
                            count = stack.count or 0,
                        }
                    end
                end
            end
        end
    end

    table.sort(searchResults, function(a, b)
        local left = peripheralLabel(a.peripheral):lower()
        local right = peripheralLabel(b.peripheral):lower()

        if left ~= right then
            return left < right
        end
        if a.displayName ~= b.displayName then
            return a.displayName < b.displayName
        end
        return a.slot < b.slot
    end)
end

local function addPeripheral(side, name)
    if not isInventory(name) then
        lastError = "That inventory is unavailable."
        return false
    end

    local entry = {name = name}

    if side == "inputs" then
        entry.slotsText = "0"
        entry.count = 64
    end

    local list = currentRow()[side]
    list[#list + 1] = entry
    lastError = ""
    saveConfig()
    return true
end

local function removeSelectedPeripheral()
    if not selected then
        lastError = "Select an input or output name first."
        return
    end

    local row = currentRow()
    local side = selected.side
    local index = selected.index

    if not row[side] or not row[side][index] then
        selected = nil
        return
    end

    table.remove(row[side], index)

    local linkKey = side == "inputs" and "i" or "o"
    for i = #row.links, 1, -1 do
        local link = row.links[i]
        if link[linkKey] == index then
            table.remove(row.links, i)
        elseif link[linkKey] > index then
            link[linkKey] = link[linkKey] - 1
        end
    end

    selected = nil
    saveConfig()
end

local function deleteRow()
    if #cfg.rows <= 1 then
        lastError = "Keep at least one row."
        return
    end

    table.remove(cfg.rows, activeRow)
    activeRow = math.min(activeRow, #cfg.rows)
    selected = nil
    page = "overview"
    saveConfig()
end

local function chooseEndpoint(side, index)
    if selected and selected.side ~= side then
        local inputIndex = side == "inputs" and index or selected.index
        local outputIndex = side == "outputs" and index or selected.index
        local existing

        for i, link in ipairs(currentRow().links) do
            if link.i == inputIndex and link.o == outputIndex then
                existing = i
                break
            end
        end

        if existing then
            table.remove(currentRow().links, existing)
        else
            currentRow().links[#currentRow().links + 1] = {
                i = inputIndex,
                o = outputIndex,
                outSlotsText = "0",
            }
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

    setText(1, 1, "ROUTE / INVENTORY MANAGER", colors.lime, width - 10)

    addButton(width - 8, 1, 9, paused and "RESUME" or "PAUSE", function()
        paused = not paused
    end)

    addButton(1, 3, 8, "ROUTES", function()
        selected = nil
        page = "overview"
    end)

    addButton(10, 3, 12, "PERIPHERALS", function()
        page = "peripherals"
        scanItems()
    end)

    addButton(23, 3, 10, "SETTINGS", function()
        page = "settings"
    end)
end

local function drawOverview()
    local width, height = screen.getSize()
    local visible = math.max(1, math.floor((height - 10) / 3))

    setText(1, 6, "ALL ROUTES / click a row to view details", colors.lime)
    drawSlider(width, 7, height - 10, #cfg.rows, visible, "overview")

    for position = 1, visible do
        local index = position + offsets.overview
        local row = cfg.rows[index]

        if row then
            local y = 7 + (position - 1) * 3

            addButton(1, y, width - 2, index .. ". " .. row.name, function()
                activeRow = index
                selected = nil
                offsets.inputs = 0
                offsets.outputs = 0
                page = "details"
            end, row.enabled and colors.green or colors.gray)

            setText(1, y + 1,
                (row.enabled and "ON" or "OFF")
                .. " | " .. #row.inputs .. " inputs"
                .. " | " .. #row.outputs .. " outputs"
                .. " | " .. #row.links .. " connections"
                .. " | moved " .. (movedByRow[index] or 0),
                colors.lightGray, width - 2)
        end
    end

    addButton(1, height - 2, 12, "+ NEW ROW", function()
        cfg.rows[#cfg.rows + 1] = newRow()
        saveConfig()
    end, colors.green)
end

local function drawDetails()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 10
    local visibleInputs = math.max(1, math.floor(capacity / 3))

    addButton(1, 4, half - 1, currentRow().name, function()
        editText("Route name", currentRow().name, function(value)
            if value ~= "" then currentRow().name = value end
        end)
    end)

    addButton(half + 1, 4, 12,
        currentRow().enabled and "ROW ON" or "ROW OFF", function()
            currentRow().enabled = not currentRow().enabled
            saveConfig()
        end, currentRow().enabled and colors.green or colors.gray)

    setText(1, 6, "INPUTS / source slots", colors.lime, half - 2)
    setText(half + 1, 6, "OUTPUTS / connection slots", colors.orange, width - half - 2)

    drawSlider(half - 1, 7, capacity,
        #currentRow().inputs, visibleInputs, "inputs")

    for position = 1, visibleInputs do
        local index = position + offsets.inputs
        local input = currentRow().inputs[index]

        if input then
            local y = 7 + (position - 1) * 3
            local isSelected = selected
                and selected.side == "inputs"
                and selected.index == index

            addButton(1, y, half - 3,
                index .. ". " .. peripheralLabel(input.name),
                function() chooseEndpoint("inputs", index) end,
                isSelected and colors.green or peripheralColor(input.name))

            addButton(1, y + 1, half - 3,
                "SOURCE SLOTS [" .. inputSlotText(input) .. "]",
                function()
                    editSlots("Input slots: 0, 10, 1,2,3, 1-5",
                        inputSlotText(input), function(value)
                            input.slotsText = value
                        end)
                end)

            addButton(1, y + 2, half - 3,
                "ITEM LIMIT " .. (input.count or 64),
                function()
                    editText("Maximum items per cycle", input.count or 64,
                        function(value)
                            local number = tonumber(value)
                            if number and number >= 1 then
                                input.count = math.floor(number)
                            else
                                lastError = "Limit must be at least 1."
                            end
                        end)
                end)
        end
    end

    local lines = {}

    for outputIndex, output in ipairs(currentRow().outputs) do
        local oi = outputIndex
        lines[#lines + 1] = {
            label = oi .. ". " .. peripheralLabel(output.name),
            color = peripheralColor(output.name),
            endpoint = oi,
            action = function() chooseEndpoint("outputs", oi) end,
        }

        local connections = 0
        for _, link in ipairs(currentRow().links) do
            local input = currentRow().inputs[link.i]

            if link.o == oi and input then
                connections = connections + 1
                local thisLink = link

                lines[#lines + 1] = {
                    label = "IN " .. link.i
                        .. " -> DEST SLOTS [" .. link.outSlotsText .. "]",
                    color = colors.blue,
                    action = function()
                        editSlots("Destination slots for this connection",
                            thisLink.outSlotsText, function(value)
                                thisLink.outSlotsText = value
                            end)
                    end,
                }

                lines[#lines + 1] = {
                    label = "  " .. peripheralLabel(input.name)
                        .. " / source [" .. inputSlotText(input) .. "]",
                }
            end
        end

        if connections == 0 then
            lines[#lines + 1] = {label = "  No inputs connected"}
        end
    end

    drawSlider(width, 7, capacity, #lines, capacity, "outputs")

    for position = 1, capacity do
        local line = lines[position + offsets.outputs]

        if line then
            if line.action then
                local highlighted = line.endpoint and selected
                    and selected.side == "outputs"
                    and selected.index == line.endpoint

                addButton(half + 1, 6 + position, width - half - 2,
                    line.label, line.action,
                    highlighted and colors.green or line.color)
            else
                setText(half + 1, 6 + position, line.label,
                    colors.lightGray, width - half - 2)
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
    addButton(43, height - 2, 9, "ALL ROUTES", function()
        selected = nil
        page = "overview"
    end)
end

-- This is only the input/output peripheral picker.
-- It does not show an item list.
local function drawPicker()
    local width, height = screen.getSize()
    local visible = math.max(1, height - 11)
    local names = {}

    for _, name in ipairs(peripheral.getNames()) do
        if isInventory(name)
            and (peripheralLabel(name) .. " " .. name):lower()
                :find(peripheralSearch:lower(), 1, true) then
            names[#names + 1] = name
        end
    end

    table.sort(names)

    setText(1, 6, "SELECT INVENTORY FOR " .. addSide:upper(), colors.lime)

    addButton(1, 7, 8, "CANCEL", function()
        page = "details"
    end, colors.red)

    addButton(10, 7, width - 11,
        "SEARCH: " .. peripheralSearch, function()
            editText("Search peripheral names", peripheralSearch, function(value)
                peripheralSearch = value
                offsets.picker = 0
            end)
        end)

    drawSlider(width, 8, visible, #names, visible, "picker")

    for position = 1, visible do
        local name = names[position + offsets.picker]

        if name then
            addButton(1, 7 + position, width - 2,
                peripheralLabel(name) .. " [" .. name .. "]",
                function()
                    local entry = {name = name}
                    if addSide == "inputs" then
                        entry.slotsText = "0"
                        entry.count = 64
                    end

                    local list = currentRow()[addSide]
                    list[#list + 1] = entry
                    saveConfig()
                    page = "details"
                end, peripheralColor(name))
        end
    end

    if #names == 0 then
        setText(1, 9, "No matching inventories.", colors.orange)
    end

    setText(1, height - 2,
        "Click an inventory to add it. Item inspection is not shown here.",
        colors.lightGray)
end

local function drawItemSearch()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 13
    local visiblePeripherals = math.max(1, capacity)
    local visibleItems = math.max(1, math.floor(capacity / 2))

    addButton(1, 6, half - 2,
        "PERIPHERAL FILTER: " .. peripheralSearch, function()
            editText("Filter peripheral names", peripheralSearch, function(value)
                peripheralSearch = value
                offsets.peripherals = 0
            end)
        end)

    addButton(half + 1, 6, width - half - 2,
        "ITEM SEARCH: " .. itemSearch, function()
            editText("Search item name, ID, or slot", itemSearch, function(value)
                itemSearch = value
                offsets.items = 0
                scanItems()
            end)
        end)

    addButton(1, 7, half - 2, "ALL INVENTORIES", function()
        inspectedPeripheral = nil
        offsets.items = 0
        scanItems()
    end, not inspectedPeripheral and colors.green or colors.gray)

    setText(half + 1, 7,
        inspectedPeripheral and peripheralLabel(inspectedPeripheral)
            or "SEARCHING ALL INVENTORIES",
        colors.orange, width - half - 2)

    local names = {}
    for _, name in ipairs(peripheral.getNames()) do
        if isInventory(name)
            and (peripheralLabel(name) .. " " .. name):lower()
                :find(peripheralSearch:lower(), 1, true) then
            names[#names + 1] = name
        end
    end
    table.sort(names)

    drawSlider(half - 1, 8, capacity,
        #names, visiblePeripherals, "peripherals")

    for position = 1, visiblePeripherals do
        local name = names[position + offsets.peripherals]

        if name then
            addButton(1, 7 + position, half - 3,
                peripheralLabel(name), function()
                    inspectedPeripheral = name
                    offsets.items = 0
                    scanItems()
                end,
                inspectedPeripheral == name
                    and colors.green or peripheralColor(name))
        end
    end

    drawSlider(width, 8, capacity,
        #searchResults, visibleItems, "items")

    for position = 1, visibleItems do
        local result = searchResults[position + offsets.items]

        if result then
            local y = 8 + (position - 1) * 2
            addButton(half + 1, y, width - half - 2,
                "[" .. result.slot .. "] " .. result.count
                    .. "x " .. result.displayName,
                function()
                    inspectedPeripheral = result.peripheral
                    scanItems()
                end, peripheralColor(result.peripheral))

            setText(half + 1, y + 1,
                "  " .. peripheralLabel(result.peripheral),
                colors.lightGray, width - half - 2)
        end
    end

    if #searchResults == 0 then
        setText(half + 1, 8, "No matching items.", colors.lightGray,
            width - half - 2)
    end

    addButton(1, height - 4, 10, "SET NAME", function()
        if not inspectedPeripheral then
            lastError = "Select a peripheral first."
            return
        end

        editText("Custom name (blank resets to peripheral ID)",
            peripheralLabel(inspectedPeripheral), function(value)
                getMeta(inspectedPeripheral).customName = value
            end)
    end)

    addButton(12, height - 4, 10, "SET COLOR", function()
        if inspectedPeripheral then
            page = "colors"
        else
            lastError = "Select a peripheral first."
        end
    end)

    addButton(23, height - 4, 9, "REFRESH", scanItems)

    setText(1, height - 2,
        "No peripheral selected: searches all inventories. Name appears under each result.",
        colors.lightGray)
end

local function drawColors()
    local width, height = screen.getSize()
    setText(1, 6,
        "CHOOSE COLOR FOR " .. peripheralLabel(inspectedPeripheral),
        colors.lime)

    for index, choice in ipairs(colorOptions) do
        local column = (index - 1) % 4
        local line = math.floor((index - 1) / 4)
        local selectedChoice = choice

        addButton(1 + column * math.floor(width / 4),
            8 + line * 2, math.floor(width / 4) - 1,
            choice[1], function()
                getMeta(inspectedPeripheral).color = selectedChoice[2]
                saveConfig()
                page = "peripherals"
            end, choice[2])
    end

    addButton(1, height - 2, 8, "BACK", function()
        page = "peripherals"
    end)
end

local function drawSettings()
    local _, height = screen.getSize()

    addButton(1, 7, 25, "INTERVAL: " .. cfg.interval, function()
        editText("Transfer interval in seconds", cfg.interval, function(value)
            cfg.interval = math.max(0.1, tonumber(value) or cfg.interval)
        end)
    end)

    addButton(1, 9, 12, " -", function()
        cfg. = math.max(0.5, cfg.scale - 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    addButton(14, 9, 12, "SCALE +", function()
        cfg.scale = math.min(5, cfg.scale + 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    setText(1, 12, "Slot formats: 0, 10, 1,2,3, 1-5,10", colors.lightGray)

    addButton(1, height - 2, 14, "SAVE AND EXIT", function()
        running = false
    end)
end

local function draw()
    buttons = {}
    screen.setBackgroundColor(colors.black)
    screen.clear()

    local width, height = screen.getSize()

    if width < 49 or height < 20 then
        setText(1, 1, "Monitor needs at least 49 x 20 characters.", colors.orange)
        addButton(1, 3, 22, "SET SCALE TO 0.5", function()
            cfg.scale = 0.5
            if monitor then pcall(monitor.setTextScale, 0.5) end
            saveConfig()
        end)
        return
    end

    drawHeader()

    if page == "overview" then
        drawOverview()
    elseif page == "details" then
        drawDetails()
    elseif page == "picker" then
        drawPicker()
    elseif page == "peripherals" then
        drawItemSearch()
    elseif page == "colors" then
        drawColors()
    elseif page == "settings" then
        drawSettings()
    end

    local footer = lastError
    if footer == "" then
        footer = (paused and "PAUSED" or "RUNNING")
            .. " | moved " .. lastMoved
    end

    setText(1, height, footer,
        lastError ~= "" and colors.orange or colors.lime)
end

local function transferCycle()
    lastMoved = 0
    movedByRow = {}

    if paused then return end

    for rowIndex, route in ipairs(cfg.rows) do
        movedByRow[rowIndex] = 0

        if route.enabled then
            for inputIndex, input in ipairs(route.inputs) do
                local source, sourceError = parseSlots(inputSlotText(input))

                if not source then
                    lastError = "Invalid input slots: " .. sourceError
                elseif not isInventory(input.name) then
                    lastError = "Missing input: " .. peripheralLabel(input.name)
                else
                    local ok, contents = pcall(
                        peripheral.call, input.name, "list"
                    )

                    if not ok or type(contents) ~= "table" then
                        lastError = "Cannot read input: " .. peripheralLabel(input.name)
                    else
                        local sourceSlots = {}

                        for slot in pairs(contents) do
                            if source.any or source.set[slot] then
                                sourceSlots[#sourceSlots + 1] = slot
                            end
                        end
                        table.sort(sourceSlots)

                        local remaining = math.max(
                            1, math.floor(tonumber(input.count) or 64)
                        )

                        for _, link in ipairs(route.links) do
                            if link.i == inputIndex and remaining > 0 then
                                local output = route.outputs[link.o]
                                local destination, destinationError =
                                    parseSlots(link.outSlotsText)

                                if not destination then
                                    lastError = "Invalid output slots: "
                                        .. destinationError
                                elseif not output or not isInventory(output.name) then
                                    lastError = "Missing output inventory."
                                elseif output.name == input.name then
                                    lastError = "Input and output must differ."
                                else
                                    local targetSlots = destination.any
                                        and {false} or destination.list

                                    for _, sourceSlot in ipairs(sourceSlots) do
                                        if remaining <= 0 then break end

                                        for _, targetSlot in ipairs(targetSlots) do
                                            if remaining <= 0 then break end

                                            -- pushItems(toName, fromSlot, limit, toSlot)
                                            local pushOK, pushed = pcall(
                                                peripheral.call,
                                                input.name,
                                                "pushItems",
                                                output.name,
                                                sourceSlot,
                                                remaining,
                                                targetSlot or nil
                                            )

                                            local amount = pushOK
                                                and (tonumber(pushed) or 0) or 0

                                            if amount <= 0 then
                                                -- pullItems(fromName, fromSlot, limit, toSlot)
                                                local pullOK, pulled = pcall(
                                                    peripheral.call,
                                                    output.name,
                                                    "pullItems",
                                                    input.name,
                                                    sourceSlot,
                                                    remaining,
                                                    targetSlot or nil
                                                )

                                                if pullOK then
                                                    amount = tonumber(pulled) or 0
                                                elseif not pushOK then
                                                    lastError = "Transfer failed: "
                                                        .. tostring(pulled)
                                                end
                                            end

                                            remaining = remaining - amount
                                            lastMoved = lastMoved + amount
                                            movedByRow[rowIndex] =
                                                movedByRow[rowIndex] + amount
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
    for _, button in ipairs(buttons) do
        if y == button.y
            and x >= button.x
            and x < button.x + button.width then
            lastError = ""
            button.action()
            return
        end
    end
end

local function main()
    saveConfig()
    scanItems()
    draw()

    local timer = os.startTimer(cfg.interval)
    local scanTimer = os.startTimer(5)

    while running do
        local event, a, b, c = os.pullEvent()

        if event == "timer" and a == timer then
            transferCycle()
            timer = os.startTimer(math.max(0.1, cfg.interval))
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

            if page == "overview" then
                key = "overview"
            elseif page == "picker" then
                key = "picker"
            elseif page == "details" then
                key = b <= math.floor(width / 2) and "inputs" or "outputs"
            elseif page == "peripherals" then
                key = b <= math.floor(width / 2) and "peripherals" or "items"
            end

            if key then
                offsets[key] = math.max(0, offsets[key] + a)
                draw()
            end

        elseif event == "peripheral"
            or event == "peripheral_detach"
            or event == "monitor_resize"
            or event == "term_resize" then
            if page == "peripherals" then
                scanItems()
            end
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
    screen.write("Route manager saved. Run route to start again.")
else
    screen.write("Route manager stopped: " .. tostring(err))
end
