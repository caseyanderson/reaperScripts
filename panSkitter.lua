-- Semi-random side-to-side panning for short, unpaired sounds

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function writePan(item, pan)
    local take = reaper.GetActiveTake(item)
    if not take then return end

    local env = reaper.GetTakeEnvelopeByName(take, "Pan")
    if env then
        -- Clear any existing pan automation so the single value actually wins.
        reaper.DeleteEnvelopePointRange(env, -1, 1e9)
        reaper.InsertEnvelopePoint(env, 0, pan, 0, 0, false, true)
        reaper.Envelope_SortPoints(env)
    else
        reaper.SetMediaItemTakeInfo_Value(take, "D_PAN", pan)
    end
end

local selectedCount = reaper.CountSelectedMediaItems(0)
if selectedCount < 1 then
    reaper.MB("Select at least one item.", "Error", 0)
    return
end

local ok, response = reaper.GetUserInputs(
    "Skitter Pan", 3,
    "Min impulses,Max impulses,Width 0-1",
    "2,5,0.8"
)
if not ok then return end

local fields = {}
for value in response:gmatch("[^,]+") do
    fields[#fields + 1] = trim(value)
end

if #fields ~= 3 then
    reaper.MB("Enter min impulses, max impulses, and width.", "Error", 0)
    return
end

local minImpulses = tonumber(fields[1])
local maxImpulses = tonumber(fields[2])
local width = tonumber(fields[3])

if not minImpulses or minImpulses < 1 or minImpulses % 1 ~= 0 then
    reaper.MB("Minimum impulses must be a whole number of at least 1.", "Error", 0)
    return
end
if not maxImpulses or maxImpulses < minImpulses or maxImpulses % 1 ~= 0 then
    reaper.MB("Maximum impulses must be a whole number >= minimum.", "Error", 0)
    return
end
if not width or width < 0 or width > 1 then
    reaper.MB("Width must be between 0 and 1.", "Error", 0)
    return
end

local items = {}
for i = 0, selectedCount - 1 do
    local item = reaper.GetSelectedMediaItem(0, i)
    if reaper.GetActiveTake(item) then
        items[#items + 1] = {
            item = item,
            pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
        }
    end
end

if #items == 0 then
    reaper.MB("No selected items have an active take.", "Error", 0)
    return
end

table.sort(items, function(a, b) return a.pos < b.pos end)

-- Fresh pattern each run; no seed field.
math.randomseed(math.floor(reaper.time_precise() * 1000))

reaper.Undo_BeginBlock()

local side = (math.random(0, 1) == 0) and -1 or 1
local remaining = math.random(minImpulses, maxImpulses)

for _, entry in ipairs(items) do
    if remaining <= 0 then
        side = -side
        remaining = math.random(minImpulses, maxImpulses)
    end

    writePan(entry.item, side * width)
    remaining = remaining - 1
end

reaper.UpdateArrange()
reaper.Undo_EndBlock("Skitter Pan Assignment", -1)
