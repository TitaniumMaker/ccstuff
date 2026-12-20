-- Advanced crafting/routing manager with input/output per row, peripheral list with item view and search.

local CONFIG_FILE = "route.cfg"
local cfg = { interval = 1, scale = 1, rows = {} }

if fs.exists(CONFIG_FILE) then
    local file = fs.open(CONFIG_FILE, "r")
    if file then
        local contents = file.readAll()
        file.close()
        local ok, saved = pcall(textutils.unserialise, contents)
        if ok and type(saved) == "table"
            and type(saved.rows) == "table" then
            cfg = saved
        end
    end
end

local function newRow()
    return {
        name = "Transfer " .. (#cfg.rows + 1),
        enabled = true,
        inputs = {},
        outputs = {},
        links = {},
    }
end

if #cfg.rows == 0 then cfg.rows[1] = newRow() end

cfg.interval = math.max(0.1, tonumber(cfg.interval) or 1)
cfg.scale = math.max(0.5, math.min(5, tonumber(cfg.scale) or 1))

for _, row in ipairs(cfg.rows) do
    row.name = row.name or "Transfer"
    row.enabled = row.enabled ~= false
    row.inputs = row.inputs or {}
    row.outputs = row.outputs or {}
    row.links = row.links or {}

    for _, link in ipairs(row.links) do
        link.outSlotsText = link.outSlotsText
            or tostring(link.outSlot or 0)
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

if monitor then pcall(monitor.setTextScale, cfg.scale) end

local activeRow = 1
local page = "routes"
local selected = nil
local sideToAdd = "inputs"
local peripheralSearch = ""
local itemSearch = ""
local inspectedPeripheral = nil
local selectedItemSlot = nil

local inputOffset = 0
local outputOffset = 0
local peripheralOffset = 0
local itemOffset = 0

local paused = false
local running = true
local lastMoved = 0
local lastError = ""
local buttons = {}
local itemCache = {}
local itemCacheError = nil

local function currentRow()
    return cfg.rows[activeRow]
end

local function parseSlotSelection(value)
    local text = tostring(value or ""):gsub("%s+", "")

    if text == "" or text == "0" then
        return { any = true, slots = {}, list = {} }
    end

    if text:sub(1, 1) == ","
        or text:sub(-1) == ","
        or text:find(",,", 1, true) then
        return nil, "Empty slot in list."
    end

    local slots, list = {}, {}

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

        if first < 1 or last < first then
            return nil, "Invalid range. Use 0 alone for any slot."
        end

        if last - first > 4096 then
            return nil, "Range exceeds 4097 slots."
        end

        for slot = first, last do
            if not slots[slot] then
                slots[slot] = true
                list[#list + 1] = slot
            end
        end
    end

    table.sort(list)
    return { any = false, slots = slots, list = list }
end

local function inputSlotText(input)
    return input.slotsText or tostring(input.slot or 0)
end

local function isInventory(name)
    if not name or not peripheral.isPresent(name) then
        return false
    end

    local found = {}
    for _, method in ipairs(peripheral.getMethods(name) or {}) do
        found[method] = true
    end

    return found.list and found.pushItems
end

local function writeAt(x, y, label, color, limit)
    local width, height = screen.getSize()

    if x < 1 or x > width or y < 1 or y > height then return end

    screen.setCursorPos(x, y)
    screen.setBackgroundColor(colors.black)
    screen.setTextColor(color or colors.white)
    screen.write(tostring(label):sub(
        1, math.min(limit or width, width - x + 1)
    ))
end

local function addButton(x, y, width, label, action, background)
    local screenWidth, height = screen.getSize()
    width = math.min(width, screenWidth - x + 1)

    if x < 1 or width < 1 or y < 1 or y > height then return end

    screen.setCursorPos(x, y)
    screen.setTextColor(colors.white)
    screen.setBackgroundColor(background or colors.gray)
    screen.write((label .. string.rep(" ", width)):sub(1, width))

    buttons[#buttons + 1] = {
        x = x, y = y, width = width, action = action,
    }
end

local function editText(title, value, callback)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)

    print(title)
    print("Use the computer keyboard. Press Enter to confirm.")

    callback(read(nil, nil, nil, tostring(value or "")))
    saveConfig()
end

local function editSlots(title, value, callback)
    editText(title, value, function(newValue)
        local selection, err = parseSlotSelection(newValue)

        if selection then
            callback(newValue:gsub("%s+", ""))
            lastError = ""
        else
            lastError = err
        end
    end)
end

-- Click any point on the scrollbar to jump to that position.
local function drawSlider(x, y, height, total, visible, offset, setter)
    local maximum = math.max(0, total - visible)
    offset = math.min(maximum, math.max(0, offset))

    if height < 1 then return offset end

    local thumb = maximum == 0 and 0
        or math.floor(offset / maximum * (height - 1) + 0.5)

    for line = 0, height - 1 do
        local position = line

        addButton(x, y + line, 1, line == thumb and "#" or "|",
            function()
                setter(maximum == 0 and 0
                    or math.floor(
                        position / math.max(1, height - 1)
                        * maximum + 0.5
                    ))
            end,
            line == thumb and colors.green or colors.gray
        )
    end

    return offset
end

local function findInventories()
    local result = {}

    for _, name in ipairs(peripheral.getNames()) do
        if isInventory(name)
            and name:lower():find(peripheralSearch:lower(), 1, true) then
            result[#result + 1] = name
        end
    end

    table.sort(result)
    return result
end

local function refreshItems()
    itemCache = {}
    itemCacheError = nil

    if not inspectedPeripheral then return end

    if not isInventory(inspectedPeripheral) then
        itemCacheError = "Inventory unavailable."
        return
    end

    local ok, contents = pcall(
        peripheral.call, inspectedPeripheral, "list"
    )

    if not ok or type(contents) ~= "table" then
        itemCacheError = "Could not read inventory."
        return
    end

    for slot, item in pairs(contents) do
        local displayName = tostring(item.name or "Unknown item")
        local detailOK, detail = pcall(
            peripheral.call, inspectedPeripheral, "getItemDetail", slot
        )

        if detailOK and type(detail) == "table" then
            displayName = detail.displayName or displayName
        end

        itemCache[#itemCache + 1] = {
            slot = slot,
            name = item.name or "",
            displayName = displayName,
            count = item.count or 0,
        }
    end

    table.sort(itemCache, function(a, b)
        return a.slot < b.slot
    end)
end

local function filteredItems()
    local result = {}

    for _, item in ipairs(itemCache) do
        local searchable = (
            item.displayName .. " " .. item.name
            .. " " .. tostring(item.slot)
        ):lower()

        if searchable:find(itemSearch:lower(), 1, true) then
            result[#result + 1] = item
        end
    end

    return result
end

local function addPeripheral(which, name)
    if not isInventory(name) then
        lastError = "Inventory unavailable."
        return false
    end

    local entry = { name = name }

    if which == "inputs" then
        entry.slotsText = "0"
        entry.slot = 0
        entry.count = 64
    end

    local list = currentRow()[which]
    list[#list + 1] = entry
    selected = nil
    lastError = ""
    saveConfig()
    return true
end

local function removeSelectedPeripheral()
    if not selected then
        lastError = "Select a row input or output name first."
        return
    end

    local row = currentRow()
    local side, index = selected.side, selected.index

    if not row[side] or not row[side][index] then
        selected = nil
        lastError = "Selection no longer exists."
        return
    end

    table.remove(row[side], index)
    local key = side == "inputs" and "i" or "o"

    for linkIndex = #row.links, 1, -1 do
        local link = row.links[linkIndex]

        if link[key] == index then
            table.remove(row.links, linkIndex)
        elseif link[key] > index then
            link[key] = link[key] - 1
        end
    end

    selected = nil
    lastError = ""
    saveConfig()
end

local function toggleLink(side, index)
    if selected and selected.side ~= side then
        local inputIndex = side == "inputs" and index or selected.index
        local outputIndex = side == "outputs" and index or selected.index
        local row = currentRow()
        local existing = nil

        for linkIndex, link in ipairs(row.links) do
            if link.i == inputIndex and link.o == outputIndex then
                existing = linkIndex
                break
            end
        end

        if existing then
            table.remove(row.links, existing)
        else
            row.links[#row.links + 1] = {
                i = inputIndex,
                o = outputIndex,
                outSlotsText = "0",
            }
        end

        selected = nil
        saveConfig()
    elseif selected and selected.side == side
        and selected.index == index then
        selected = nil
    else
        selected = { side = side, index = index }
    end
end

local function changeRow(index)
    activeRow = index
    selected = nil
    inputOffset, outputOffset = 0, 0
end

local function deleteRow()
    if #cfg.rows == 1 then
        lastError = "Keep at least one row."
        return
    end

    table.remove(cfg.rows, activeRow)
    changeRow(math.min(activeRow, #cfg.rows))
    saveConfig()
end

local function openPicker(side)
    sideToAdd = side
    page = "picker"
    peripheralOffset = 0
    lastError = ""
end

local function drawHeader()
    local width = screen.getSize()

    writeAt(1, 1, "ROUTE / " .. currentRow().name, colors.lime, width - 10)

    addButton(width - 8, 1, 9, paused and "RESUME" or "PAUSE",
        function() paused = not paused end)

    addButton(1, 3, 5, "< ROW", function()
        changeRow(activeRow == 1 and #cfg.rows or activeRow - 1)
    end)

    addButton(7, 3, 5, "ROW >", function()
        changeRow(activeRow % #cfg.rows + 1)
    end)

    addButton(13, 3, 6, "+ ROW", function()
        cfg.rows[#cfg.rows + 1] = newRow()
        changeRow(#cfg.rows)
        saveConfig()
    end)

    addButton(20, 3, 6, "ROUTES", function()
        page = "routes"
    end)

    addButton(27, 3, 11, "PERIPHERALS", function()
        page = "peripherals"
        peripheralOffset, itemOffset = 0, 0
        refreshItems()
    end)

    addButton(39, 3, 8, "SETTINGS", function()
        page = "settings"
    end)

    addButton(1, 4, math.floor(width / 2) - 1, currentRow().name,
        function()
            editText("Row name", currentRow().name, function(value)
                if value ~= "" then currentRow().name = value end
            end)
        end)

    addButton(math.floor(width / 2) + 1, 4, 10,
        currentRow().enabled and "ROW ON" or "ROW OFF",
        function()
            currentRow().enabled = not currentRow().enabled
            saveConfig()
        end,
        currentRow().enabled and colors.green or colors.gray)
end

local function drawRoutes()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 10

    writeAt(1, 6, "INPUT / SOURCE SLOTS", colors.lime, half - 2)
    writeAt(half + 1, 6, "OUTPUT / ROUTE SLOTS", colors.orange, width - half - 2)

    local visibleInputs = math.max(1, math.floor(capacity / 3))

    inputOffset = drawSlider(
        half - 1, 7, capacity,
        #currentRow().inputs, visibleInputs, inputOffset,
        function(value) inputOffset = value end
    )

    for position = 1, visibleInputs do
        local index = position + inputOffset
        local input = currentRow().inputs[index]

        if input then
            local y = 7 + (position - 1) * 3
            local chosen = selected and selected.side == "inputs"
                and selected.index == index

            addButton(1, y, half - 3, index .. ". " .. input.name,
                function() toggleLink("inputs", index) end,
                chosen and colors.green or colors.gray)

            addButton(1, y + 1, half - 3,
                "IN SLOTS [" .. inputSlotText(input) .. "]",
                function()
                    editSlots(
                        "Input source slots: 0, 10, 1,2,3, 1-5",
                        inputSlotText(input),
                        function(value) input.slotsText = value end
                    )
                end)

            addButton(1, y + 2, half - 3,
                "COUNT " .. (input.count or 64),
                function()
                    editText("Items per input per cycle",
                        input.count or 64, function(value)
                            local number = tonumber(value)
                            if number and number >= 1 then
                                input.count = math.floor(number)
                                lastError = ""
                            else
                                lastError = "Count must be at least 1."
                            end
                        end)
                end)
        end
    end

    local lines = {}

    for index, output in ipairs(currentRow().outputs) do
        local outputIndex = index

        lines[#lines + 1] = {
            label = outputIndex .. ". " .. output.name,
            kind = "output",
            index = outputIndex,
            action = function()
                toggleLink("outputs", outputIndex)
            end,
        }

        local connectionCount = 0

        for _, link in ipairs(currentRow().links) do
            local input = currentRow().inputs[link.i]

            if link.o == outputIndex and input then
                connectionCount = connectionCount + 1
                local connection = link

                lines[#lines + 1] = {
                    label = "IN " .. link.i .. " OUT SLOTS ["
                        .. link.outSlotsText .. "]",
                    kind = "route",
                    action = function()
                        editSlots(
                            "Destination slots for THIS connection",
                            connection.outSlotsText,
                            function(value)
                                connection.outSlotsText = value
                            end
                        )
                    end,
                }

                lines[#lines + 1] = {
                    label = "  " .. input.name
                        .. " IN [" .. inputSlotText(input) .. "]",
                    kind = "text",
                }
            end
        end

        if connectionCount == 0 then
            lines[#lines + 1] = {
                label = "  No inputs connected",
                kind = "text",
            }
        end
    end

    outputOffset = drawSlider(
        width, 7, capacity, #lines, capacity, outputOffset,
        function(value) outputOffset = value end
    )

    for position = 1, capacity do
        local line = lines[position + outputOffset]

        if line then
            if line.action then
                local chosen = line.kind == "output" and selected
                    and selected.side == "outputs"
                    and selected.index == line.index

                addButton(
                    half + 1, 6 + position, width - half - 2,
                    line.label, line.action,
                    chosen and colors.green
                        or (line.kind == "route" and colors.blue or colors.gray)
                )
            else
                writeAt(
                    half + 1, 6 + position,
                    line.label, colors.lightGray, width - half - 2
                )
            end
        end
    end

    addButton(1, height - 2, 8, "+ INPUT",
        function() openPicker("inputs") end, colors.green)

    addButton(10, height - 2, 9, "+ OUTPUT",
        function() openPicker("outputs") end, colors.orange)

    addButton(20, height - 2, 10, "DELETE ROW", deleteRow, colors.red)
    addButton(31, height - 2, 8, "REMOVE", removeSelectedPeripheral, colors.red)
end

local function drawPicker()
    local width, height = screen.getSize()

    writeAt(1, 6, "SELECT INVENTORY FOR " .. sideToAdd:upper(), colors.lime)

    addButton(1, 7, 8, "CANCEL",
        function() page = "routes" end, colors.red)

    addButton(10, 7, width - 11,
        "SEARCH: " .. (peripheralSearch == "" and "(all)" or peripheralSearch),
        function()
            editText("Peripheral search", peripheralSearch, function(value)
                peripheralSearch = value
                peripheralOffset = 0
            end)
        end)

    local names = findInventories()
    local capacity = height - 11

    peripheralOffset = drawSlider(
        width, 8, capacity, #names, capacity, peripheralOffset,
        function(value) peripheralOffset = value end
    )

    for position = 1, capacity do
        local name = names[position + peripheralOffset]

        if name then
            addButton(1, 7 + position, width - 2, name, function()
                if addPeripheral(sideToAdd, name) then
                    page = "routes"
                end
            end)
        end
    end

    if #names == 0 then
        writeAt(1, 9, "No matching inventory peripherals.", colors.orange)
    end

    writeAt(1, height - 2,
        "Click inventory to add it immediately.", colors.lightGray)

    -- No item list is drawn in picker mode.
end

local function drawPeripherals()
    local width, height = screen.getSize()
    local half = math.floor(width / 2)
    local capacity = height - 12

    addButton(1, 6, half - 2,
        "PERIPHERAL SEARCH: " .. peripheralSearch,
        function()
            editText("Peripheral search", peripheralSearch, function(value)
                peripheralSearch = value
                peripheralOffset = 0
            end)
        end)

    addButton(half + 1, 6, width - half - 2,
        "ITEM SEARCH: " .. itemSearch,
        function()
            editText("Search item name, ID, or slot", itemSearch, function(value)
                itemSearch = value
                itemOffset = 0
            end)
        end)

    writeAt(1, 7, "CLICK INVENTORY TO INSPECT", colors.lime, half - 2)
    writeAt(half + 1, 7,
        inspectedPeripheral or "Select an inventory",
        colors.orange, width - half - 2)

    local names = findInventories()

    peripheralOffset = drawSlider(
        half - 1, 8, capacity, #names, capacity, peripheralOffset,
        function(value) peripheralOffset = value end
    )

    for position = 1, capacity do
        local name = names[position + peripheralOffset]

        if name then
            addButton(1, 7 + position, half - 3, name,
                function()
                    inspectedPeripheral = name
                    selectedItemSlot = nil
                    itemOffset = 0
                    refreshItems()
                end,
                inspectedPeripheral == name and colors.green or colors.gray)
        end
    end

    if #names == 0 then
        writeAt(1, 9, "No matching inventories.", colors.orange, half - 3)
    end

    local items = filteredItems()

    itemOffset = drawSlider(
        width, 8, capacity, #items, capacity, itemOffset,
        function(value) itemOffset = value end
    )

    for position = 1, capacity do
        local item = items[position + itemOffset]

        if item then
            addButton(
                half + 1, 7 + position, width - half - 2,
                "[" .. item.slot .. "] "
                    .. item.count .. "x " .. item.displayName,
                function()
                    if selectedItemSlot == item.slot then
                        selectedItemSlot = nil
                    else
                        selectedItemSlot = item.slot
                    end
                end,
                selectedItemSlot == item.slot and colors.green or colors.gray
            )
        end
    end

    if inspectedPeripheral and #items == 0 then
        writeAt(half + 1, 9,
            itemCacheError or "Empty / no matching items.",
            colors.lightGray, width - half - 2)
    end

    addButton(1, height - 3, 9, "REFRESH", refreshItems)

    addButton(11, height - 3, 12, "CLEAR SEARCH", function()
        itemSearch = ""
        itemOffset = 0
    end)

    writeAt(half + 1, height - 3,
        "Selected slot: " .. tostring(selectedItemSlot or "none"),
        colors.lime, width - half - 2)

    writeAt(1, height - 2,
        "Inspect only. Add inventories using + INPUT / + OUTPUT.",
        colors.lightGray)
end

local function drawSettings()
    local _, height = screen.getSize()

    writeAt(1, 6, "RUNTIME SETTINGS", colors.lime)

    addButton(1, 8, 12, "INTERVAL -", function()
        cfg.interval = math.max(0.1, cfg.interval - 0.1)
        saveConfig()
    end)

    addButton(14, 8, 12, "INTERVAL +", function()
        cfg.interval = cfg.interval + 0.1
        saveConfig()
    end)

    writeAt(1, 9,
        string.format("Transfer interval: %.1f seconds", cfg.interval),
        colors.lime)

    addButton(1, 11, 12, "SCALE -", function()
        cfg.scale = math.max(0.5, cfg.scale - 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    addButton(14, 11, 12, "SCALE +", function()
        cfg.scale = math.min(5, cfg.scale + 0.5)
        if monitor then pcall(monitor.setTextScale, cfg.scale) end
        saveConfig()
    end)

    writeAt(1, 12, "Monitor scale: " .. cfg.scale, colors.lime)

    addButton(1, height - 2, 10, "DELETE ROW", deleteRow, colors.red)
    addButton(12, height - 2, 8, "REMOVE", removeSelectedPeripheral, colors.red)

    addButton(21, height - 2, 14, "SAVE AND EXIT", function()
        running = false
    end)
end

local function draw()
    buttons = {}
    screen.setBackgroundColor(colors.black)
    screen.clear()

    local width, height = screen.getSize()

    if width < 47 or height < 18 then
        writeAt(1, 1, "ROUTE needs at least 47 x 18.", colors.orange)

        addButton(1, 3, 22, "MONITOR SCALE 0.5", function()
            cfg.scale = 0.5
            if monitor then pcall(monitor.setTextScale, 0.5) end
            saveConfig()
        end)

        addButton(1, 5, 14, "SAVE AND EXIT", function()
            running = false
        end)
        return
    end

    drawHeader()

    if page == "routes" then
        drawRoutes()
    elseif page == "picker" then
        drawPicker()
    elseif page == "peripherals" then
        drawPeripherals()
    elseif page == "settings" then
        drawSettings()
    end

    local status = lastError

    if status == "" then
        status = (paused and "PAUSED" or "RUNNING")
            .. " | moved " .. lastMoved
            .. " | " .. #currentRow().links .. " links"

        if selected then
            status = status .. " | selected "
                .. selected.side .. " " .. selected.index
        end
    end

    writeAt(1, height, status,
        lastError ~= "" and colors.orange or colors.lime)
end

local function transferCycle()
    lastMoved = 0
    if paused then return end

    for _, row in ipairs(cfg.rows) do
        if row.enabled then
            for inputIndex, input in ipairs(row.inputs) do
                local selection, err = parseSlotSelection(inputSlotText(input))

                if not selection then
                    lastError = "Invalid input slots: " .. err
                elseif not isInventory(input.name) then
                    lastError = "Missing input: " .. tostring(input.name)
                else
                    local ok, items = pcall(
                        peripheral.call, input.name, "list"
                    )

                    if not ok or type(items) ~= "table" then
                        lastError = "Cannot read input: " .. input.name
                    else
                        local sourceSlots = {}

                        for slot in pairs(items) do
                            if selection.any or selection.slots[slot] then
                                sourceSlots[#sourceSlots + 1] = slot
                            end
                        end

                        table.sort(sourceSlots)

                        local remaining = math.max(
                            1, math.floor(tonumber(input.count) or 64)
                        )

                        for _, link in ipairs(row.links) do
                            if link.i == inputIndex and remaining > 0 then
                                local output = row.outputs[link.o]
                                local destination, problem =
                                    parseSlotSelection(link.outSlotsText)

                                if not destination then
                                    lastError = "Invalid output slots: " .. problem
                                elseif not output or not isInventory(output.name) then
                                    lastError = "Missing output inventory."
                                elseif output.name == input.name then
                                    lastError = "Input and output cannot be the same inventory."
                                else
                                    local targets = destination.any
                                        and { false } or destination.list

                                    for _, sourceSlot in ipairs(sourceSlots) do
                                        if remaining <= 0 then break end

                                        for _, target in ipairs(targets) do
                                            if remaining <= 0 then break end

                                            local success, amount = pcall(
                                                peripheral.call,
                                                input.name,
                                                "pushItems",
                                                output.name,
                                                sourceSlot,
                                                remaining,
                                                target or nil
                                            )

                                            if success then
                                                amount = tonumber(amount) or 0
                                                remaining = remaining - amount
                                                lastMoved = lastMoved + amount
                                            else
                                                lastError = "Transfer failed: " .. output.name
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

local function handleTouch(x, y)
    for _, button in ipairs(buttons) do
        if y == button.y and x >= button.x
            and x < button.x + button.width then
            lastError = ""
            button.action()
            return
        end
    end
end

local function main()
    saveConfig()
    draw()

    local timer = os.startTimer(cfg.interval)

    while running do
        local event, a, b, c = os.pullEvent()

        if event == "timer" and a == timer then
            transferCycle()
            if page == "peripherals" then refreshItems() end
            timer = os.startTimer(math.max(0.1, cfg.interval))
            draw()

        elseif event == "monitor_touch" and monitor then
            if a == peripheral.getName(monitor) then
                handleTouch(b, c)
                draw()
            end

        elseif event == "mouse_click" and not monitor then
            handleTouch(b, c)
            draw()

        elseif event == "mouse_scroll" and not monitor then
            local width = screen.getSize()

            if page == "picker" then
                peripheralOffset = math.max(0, peripheralOffset + a)
            elseif page == "peripherals" then
                if b <= math.floor(width / 2) then
                    peripheralOffset = math.max(0, peripheralOffset + a)
                else
                    itemOffset = math.max(0, itemOffset + a)
                end
            elseif page == "routes" then
                if b <= math.floor(width / 2) then
                    inputOffset = math.max(0, inputOffset + a)
                else
                    outputOffset = math.max(0, outputOffset + a)
                end
            end

            draw()

        elseif event == "peripheral"
            or event == "peripheral_detach"
            or event == "monitor_resize"
            or event == "term_resize" then
            if page == "peripherals" then refreshItems() end
            draw()
        end
    end
end

local ok, errorMessage = pcall(main)
saveConfig()

screen.setBackgroundColor(colors.black)
screen.setTextColor(colors.white)
screen.clear()
screen.setCursorPos(1, 1)

if ok then
    screen.write("Route manager saved. Run route to start again.")
else
    screen.write("Route manager stopped: " .. tostring(errorMessage))
end
