-- Opposing waveform pan automation for two selected audio items
-- Enhanced counterpart to sinePanReaper.lua

local shapes = {
    sine = function(p)
        return math.sin(2 * math.pi * p)
    end,

    triangle = function(p)
        if p < 0.25 then
            return 4 * p
        elseif p < 0.75 then
            return 2 - 4 * p
        end
        return 4 * p - 4
    end,

    saw = function(p)
        return 2 * p - 1
    end,

    square = function(p)
        if p < 0.5 then
            return 1
        end
        return -1
    end,
}

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

if reaper.CountSelectedMediaItems(0) ~= 2 then
    reaper.MB("Select exactly two items.", "Error", 0)
    return
end

local ok, response = reaper.GetUserInputs(
    "Waveform Pan Automation", 3,
    "Shape [sine/triangle/saw/square],Cycle seconds,Width 0-1",
    "sine,20,0.8"
)
if not ok then return end

local fields = {}
for value in response:gmatch("[^,]+") do
    fields[#fields + 1] = trim(value)
end

if #fields ~= 3 then
    reaper.MB("Enter shape, cycle, and width, separated by commas.", "Error", 0)
    return
end

local shapeName = fields[1]:lower()
local shape = shapes[shapeName]
local cycle = tonumber(fields[2])
local width = tonumber(fields[3])

if not shape then
    reaper.MB("Unknown shape. Use sine, triangle, saw, or square.", "Error", 0)
    return
end
if not cycle or cycle <= 0 then
    reaper.MB("Cycle must be a positive number of seconds.", "Error", 0)
    return
end
if not width or width < 0 or width > 1 then
    reaper.MB("Width must be between 0 and 1.", "Error", 0)
    return
end

reaper.Undo_BeginBlock()

for i = 0, 1 do
    local item = reaper.GetSelectedMediaItem(0, i)
    local take = reaper.GetActiveTake(item)

    if take then
        local env = reaper.GetTakeEnvelopeByName(take, "Pan")

        if env then
            local length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
            local interval = math.min(0.1, cycle / 64)
            local steps = math.ceil(length / interval)

            if steps > 5000 then
                steps = 5000
                interval = length / steps
            end

            local times = {}
            for j = 0, steps do
                times[#times + 1] = math.min(j * interval, length)
            end

            -- Extra points keep square/saw jumps from turning into long ramps.
            if shapeName == "square" or shapeName == "saw" then
                local cycles = math.ceil(length / cycle)
                for k = 0, cycles do
                    local boundary = k * cycle
                    if boundary > 0 and boundary < length then
                        times[#times + 1] = math.max(0, boundary - 0.000001)
                        times[#times + 1] = math.min(length, boundary + 0.000001)
                    end
                    if shapeName == "square" then
                        local half = (k + 0.5) * cycle
                        if half > 0 and half < length then
                            times[#times + 1] = math.max(0, half - 0.000001)
                            times[#times + 1] = math.min(length, half + 0.000001)
                        end
                    end
                end
            end

            table.sort(times)
            reaper.DeleteEnvelopePointRange(env, 0, length + 0.000001)

            for _, t in ipairs(times) do
                local phase = (t / cycle) % 1
                local pan = shape(phase) * width
                if i == 1 then
                    pan = -pan
                end
                reaper.InsertEnvelopePoint(env, t, pan, 0, 0, false, true)
            end

            reaper.Envelope_SortPoints(env)
        end
    end
end

reaper.UpdateArrange()
reaper.Undo_EndBlock("Opposing " .. shapeName .. " Pan Automation", -1)
