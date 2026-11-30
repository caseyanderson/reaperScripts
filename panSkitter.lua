-- Per-item skitter panning for unpaired audio items
-- Detects audio impulses, then writes step Pan envelopes

local project = 0
local windowSeconds = 0.005
local hopSeconds = 0.005
local transitionLeadSeconds = 0.001

local function stop(message, title)
    reaper.MB(message, title or "Skitter Pan", 0)
end

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function requestSettings()
    local ok, values = reaper.GetUserInputs(
        "Skitter Pan",
        5,
        "Min impulses,Max impulses,Width 0-1,Transient threshold %,Min impulse spacing ms",
        "2,5,0.8,20,40"
    )
    if not ok then return nil end

    local fields = {}
    for value in values:gmatch("[^,]+") do
        fields[#fields + 1] = trim(value)
    end

    if #fields ~= 5 then
        stop("Enter all five values, separated by commas.")
        return nil
    end

    local minHold = tonumber(fields[1])
    local maxHold = tonumber(fields[2])
    local width = tonumber(fields[3])
    local thresholdPercent = tonumber(fields[4])
    local minSpacingMs = tonumber(fields[5])

    if not minHold or minHold < 1 or minHold % 1 ~= 0 then
        stop("Minimum impulses must be a whole number of at least 1.")
        return nil
    end
    if not maxHold or maxHold < minHold or maxHold % 1 ~= 0 then
        stop("Maximum impulses must be a whole number >= minimum.")
        return nil
    end
    if not width or width < 0 or width > 1 then
        stop("Width must be between 0 and 1.")
        return nil
    end
    if not thresholdPercent
        or thresholdPercent <= 0
        or thresholdPercent > 100
    then
        stop("Transient threshold must be greater than 0 and at most 100.")
        return nil
    end
    if not minSpacingMs or minSpacingMs <= 0 then
        stop("Minimum impulse spacing must be greater than 0.")
        return nil
    end

    return {
        minHold = minHold,
        maxHold = maxHold,
        width = width,
        thresholdPercent = thresholdPercent,
        minSpacingSeconds = minSpacingMs / 1000,
    }
end

local function collectItems()
    local count = reaper.CountSelectedMediaItems(project)
    if count == 0 then
        stop("Select at least one audio item.")
        return nil, 0
    end

    local items = {}
    local skipped = 0

    for i = 0, count - 1 do
        local item = reaper.GetSelectedMediaItem(project, i)
        local take = reaper.GetActiveTake(item)

        if take and not reaper.TakeIsMIDI(take) then
            local env = reaper.GetTakeEnvelopeByName(take, "Pan")

            if env then
                local track = reaper.GetMediaItem_Track(item)

                items[#items + 1] = {
                    item = item,
                    take = take,
                    track = track,
                    trackNumber = reaper.GetMediaTrackInfo_Value(
                        track,
                        "IP_TRACKNUMBER"
                    ),
                    position = reaper.GetMediaItemInfo_Value(
                        item,
                        "D_POSITION"
                    ),
                    length = reaper.GetMediaItemInfo_Value(
                        item,
                        "D_LENGTH"
                    ),
                }
            else
                skipped = skipped + 1
            end
        end
    end

    if #items == 0 then
        stop("No selected items have a take Pan envelope. Enable it first.")
        return nil, skipped
    end

    return items, skipped
end

local function groupByTrack(items)
    local tracks = {}
    local order = {}

    for _, entry in ipairs(items) do
        local trackNumber = entry.trackNumber

        if not tracks[trackNumber] then
            tracks[trackNumber] = {
                number = trackNumber,
                track = entry.track,
                items = {},
                impulses = {},
            }
            order[#order + 1] = trackNumber
        end

        tracks[trackNumber].items[#tracks[trackNumber].items + 1] = entry
    end

    table.sort(order)

    local result = {}
    for _, number in ipairs(order) do
        local trackData = tracks[number]
        table.sort(
            trackData.items,
            function(a, b) return a.position < b.position end
        )
        result[#result + 1] = trackData
    end

    return result
end

local function detectImpulses(entry, settings)
    local source = reaper.GetMediaItemTake_Source(entry.take)
    if not source then
        return nil, "Could not read the take source."
    end

    local sampleRate = reaper.GetMediaSourceSampleRate(source)
    local channelCount = reaper.GetMediaSourceNumChannels(source)

    if sampleRate <= 0 or channelCount <= 0 then
        return nil, "Could not read the take format."
    end

    local length = entry.length
    if length <= 0 then return {}, nil end

    local accessor = reaper.CreateTakeAudioAccessor(entry.take)
    if not accessor then
        return nil, "Could not create an audio accessor."
    end

    local windowFrames = math.max(
        1,
        math.floor(sampleRate * windowSeconds)
    )
    local hopFrames = math.max(1, math.floor(sampleRate * hopSeconds))
    local totalFrames = math.max(1, math.floor(length * sampleRate))

    local peaks = {}
    local maxPeak = 0
    local maxPeakIndex = 1
    local frame = 0

    while frame < totalFrames do
        local framesToRead = math.min(windowFrames, totalFrames - frame)
        local buffer = reaper.new_array(framesToRead * channelCount)

        local result = reaper.GetAudioAccessorSamples(
            accessor,
            sampleRate,
            channelCount,
            frame / sampleRate,
            framesToRead,
            buffer
        )

        if result ~= 1 then
            reaper.DestroyAudioAccessor(accessor)
            return nil, "Could not read audio (result "
                .. tostring(result) .. ")."
        end

        local block = buffer.table()
        local peak = 0

        for i = 1, #block do
            local value = math.abs(block[i])
            if value > peak then peak = value end
        end

        peaks[#peaks + 1] = peak

        if peak > maxPeak then
            maxPeak = peak
            maxPeakIndex = #peaks
        end

        frame = frame + hopFrames
    end

    reaper.DestroyAudioAccessor(accessor)

    if maxPeak <= 0 then return {}, nil end

    local threshold = maxPeak * (settings.thresholdPercent / 100)
    local impulses = {}
    local wasAbove = false
    local lastImpulseTime = -math.huge

    for i, peak in ipairs(peaks) do
        local t = ((i - 1) * hopFrames) / sampleRate
        local above = peak >= threshold

        if above
            and not wasAbove
            and (t - lastImpulseTime) >= settings.minSpacingSeconds
        then
            impulses[#impulses + 1] = t
            lastImpulseTime = t
        end

        wasAbove = above
    end

    if #impulses == 0 then
        impulses[1] = ((maxPeakIndex - 1) * hopFrames) / sampleRate
    end

    return impulses, nil
end

local function buildTrackImpulses(tracks, settings)
    for _, trackData in ipairs(tracks) do
        local impulses = {}

        for _, entry in ipairs(trackData.items) do
            local times, err = detectImpulses(entry, settings)

            if not times then
                local takeName = reaper.GetTakeName(entry.take)
                if takeName == "" then takeName = "(unnamed)" end

                return false, "Track " .. trackData.number
                    .. ", item " .. takeName .. ": " .. err
            end

            entry.impulseTimes = times

            for _, t in ipairs(times) do
                impulses[#impulses + 1] = {
                    entry = entry,
                    time = t,
                    absoluteTime = entry.position + t,
                }
            end
        end

        table.sort(
            impulses,
            function(a, b) return a.absoluteTime < b.absoluteTime end
        )

        trackData.impulses = impulses
    end

    return true
end

local function generateSides(count, minHold, maxHold)
    local sides = {}
    local side = (math.random(0, 1) == 0) and -1 or 1
    local remaining = math.random(minHold, maxHold)

    for i = 1, count do
        if remaining <= 0 then
            side = -side
            remaining = math.random(minHold, maxHold)
        end

        sides[i] = side
        remaining = remaining - 1
    end

    return sides
end

local function totalImpulses(tracks)
    local total = 0
    for _, trackData in ipairs(tracks) do
        total = total + #trackData.sides
    end
    return total
end

local function countLeft(tracks)
    local left = 0
    for _, trackData in ipairs(tracks) do
        for _, side in ipairs(trackData.sides) do
            if side < 0 then left = left + 1 end
        end
    end
    return left
end

local function flipCandidates(tracks, fromSide, toSide)
    local boundary = {}
    local any = {}

    for ti, trackData in ipairs(tracks) do
        local sides = trackData.sides

        for i, side in ipairs(sides) do
            if side == fromSide then
                any[#any + 1] = { ti = ti, i = i }

                local previous = sides[i - 1]
                local nextSide = sides[i + 1]

                if previous == toSide or nextSide == toSide then
                    boundary[#boundary + 1] = { ti = ti, i = i }
                end
            end
        end
    end

    if #boundary > 0 then return boundary end
    return any
end

local function balanceSides(tracks)
    local total = totalImpulses(tracks)
    local targetLeft = math.floor(total / 2)

    if total % 2 == 1 and math.random(0, 1) == 1 then
        targetLeft = targetLeft + 1
    end

    local left = countLeft(tracks)

    while left > targetLeft do
        local pool = flipCandidates(tracks, -1, 1)
        if #pool == 0 then return false end

        local pick = pool[math.random(1, #pool)]
        tracks[pick.ti].sides[pick.i] = 1
        left = left - 1
    end

    while left < targetLeft do
        local pool = flipCandidates(tracks, 1, -1)
        if #pool == 0 then return false end

        local pick = pool[math.random(1, #pool)]
        tracks[pick.ti].sides[pick.i] = -1
        left = left + 1
    end

    return true
end

local function sequencesEqual(a, b)
    if #a ~= #b then return false end

    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end

    return true
end

local function makePatternsUnique(tracks)
    for _ = 1, 100 do
        local changed = false

        for i = 1, #tracks do
            for j = i + 1, #tracks do
                if sequencesEqual(tracks[i].sides, tracks[j].sides) then
                    local swapped = false

                    -- Swap values across tracks to break the tie while
                    -- preserving the global left/right totals.
                    for a = 1, #tracks[i].sides do
                        for k = 1, #tracks do
                            if k ~= i then
                                for b = 1, #tracks[k].sides do
                                    if tracks[i].sides[a]
                                        ~= tracks[k].sides[b]
                                    then
                                        tracks[i].sides[a],
                                            tracks[k].sides[b] =
                                            tracks[k].sides[b],
                                            tracks[i].sides[a]
                                        swapped = true
                                        break
                                    end
                                end
                                if swapped then break end
                            end
                        end
                        if swapped then break end
                    end

                    if swapped then changed = true end
                    if changed then break end
                end
            end
            if changed then break end
        end

        if not changed then return true end
    end

    return false
end

local function sideBeforeTime(trackData, absoluteTime)
    local side = nil

    for i, impulse in ipairs(trackData.impulses) do
        if impulse.absoluteTime < absoluteTime then
            side = trackData.sides[i]
        else
            break
        end
    end

    return side
end

local function writeItemEnvelope(
    entry,
    itemImpulses,
    startingSide,
    width
)
    local env = reaper.GetTakeEnvelopeByName(entry.take, "Pan")
    if not env then return false end

    reaper.DeleteEnvelopePointRange(env, -1, 1e9)

    local first = itemImpulses[1]

    if first and first.time <= transitionLeadSeconds then
        startingSide = first.side
    end

    reaper.InsertEnvelopePoint(
        env,
        0,
        startingSide * width,
        0,
        0,
        false,
        true
    )

    local currentSide = startingSide
    local lastPointTime = 0

    for _, impulse in ipairs(itemImpulses) do
        local side = impulse.side
        local t = math.max(0, math.min(impulse.time, entry.length))

        if side ~= currentSide then
            local leadTime = math.max(0, t - transitionLeadSeconds)

            if leadTime > lastPointTime then
                reaper.InsertEnvelopePoint(
                    env,
                    leadTime,
                    currentSide * width,
                    0,
                    0,
                    false,
                    true
                )
                lastPointTime = leadTime
            end

            if t > lastPointTime then
                reaper.InsertEnvelopePoint(
                    env,
                    t,
                    side * width,
                    0,
                    0,
                    false,
                    true
                )
                lastPointTime = t
            end

            currentSide = side
        end
    end

    reaper.Envelope_SortPoints(env)
    return true
end

local function applyEnvelopes(tracks, settings)
    for _, trackData in ipairs(tracks) do
        for _, entry in ipairs(trackData.items) do
            local itemImpulses = {}

            for index, impulse in ipairs(trackData.impulses) do
                if impulse.entry == entry then
                    itemImpulses[#itemImpulses + 1] = {
                        time = impulse.time,
                        side = trackData.sides[index],
                    }
                end
            end

            if #itemImpulses > 0 then
                local startingSide =
                    sideBeforeTime(trackData, entry.position)

                if not startingSide then
                    startingSide = itemImpulses[1].side
                end

                writeItemEnvelope(
                    entry,
                    itemImpulses,
                    startingSide,
                    settings.width
                )
            end
        end
    end
end

local function main()
    local settings = requestSettings()
    if not settings then return end

    local items, skipped = collectItems()
    if not items then return end

    local tracks = groupByTrack(items)

    local ok, err = buildTrackImpulses(tracks, settings)
    if not ok then
        stop(err)
        return
    end

    local activeTracks = {}
    for _, trackData in ipairs(tracks) do
        if #trackData.impulses > 0 then
            activeTracks[#activeTracks + 1] = trackData
        end
    end

    if #activeTracks == 0 then
        stop("No impulses were detected in the selected items.")
        return
    end

    -- Fresh pattern each run; no seed field.
    math.randomseed(math.floor(reaper.time_precise() * 1000000))

    for _, trackData in ipairs(activeTracks) do
        trackData.sides = generateSides(
            #trackData.impulses,
            settings.minHold,
            settings.maxHold
        )
    end

    if not balanceSides(activeTracks) then
        stop("Could not balance left and right impulses.")
        return
    end

    if not makePatternsUnique(activeTracks) then
        stop("Could not make each track's pattern unique.")
        return
    end

    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)

    applyEnvelopes(activeTracks, settings)

    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Skitter Pan Envelopes", -1)

    if skipped > 0 then
        reaper.MB(
            "Skipped " .. skipped
            .. " selected item(s) without a take Pan envelope.",
            "Skitter Pan",
            0
        )
    end
end

main()
